@preconcurrency import Citadel
import Foundation
import NIO

/// Pipelined SFTP transfers using a true sliding window (12 chunks in flight)
/// so high-RTT Tailscale links stay saturated without batch-barrier stalls.
enum SFTPTransfer {
    private static let chunk = 32 * 1024
    private static let window = 12

    /// Citadel routes every request through its event loop, so concurrent calls on one handle are safe.
    private struct Handle: @unchecked Sendable {
        let file: SFTPFile
    }

    static func upload(
        _ localURL: URL,
        to remotePath: String,
        over sftp: SFTPClient,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let reader = try FileHandle(forReadingFrom: localURL)
        defer { try? reader.close() }
        let total = Int64(try reader.seekToEnd())
        try reader.seek(toOffset: 0)

        do {
            try await sftp.withFile(filePath: remotePath, flags: [.write, .create, .truncate]) { file in
                let handle = Handle(file: file)
                if total == 0 {
                    progress(1)
                    return
                }
                var nextOffset: Int64 = 0
                var completedBytes: Int64 = 0

                func nextChunk() throws -> (UInt64, Data)? {
                    guard nextOffset < total,
                          let data = try reader.read(upToCount: chunk),
                          !data.isEmpty else { return nil }
                    let pos = UInt64(nextOffset)
                    nextOffset += Int64(data.count)
                    return (pos, data)
                }

                try await withThrowingTaskGroup(of: Int.self) { group in
                    for _ in 0..<window {
                        guard let (pos, data) = try nextChunk() else { break }
                        group.addTask {
                            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
                            buffer.writeBytes(data)
                            try await handle.file.write(buffer, at: pos)
                            return data.count
                        }
                    }

                    while let written = try await group.next() {
                        try Task.checkCancellation()
                        completedBytes += Int64(written)
                        progress(min(1, Double(completedBytes) / Double(total)))

                        if let (pos, data) = try nextChunk() {
                            group.addTask {
                                var buffer = ByteBufferAllocator().buffer(capacity: data.count)
                                buffer.writeBytes(data)
                                try await handle.file.write(buffer, at: pos)
                                return data.count
                            }
                        }
                    }
                }
            }
        } catch {
            // Never leave a truncated file an agent could pick up.
            try? await sftp.remove(at: remotePath)
            throw error
        }
        progress(1)
    }

    static func download(
        _ remotePath: String,
        size: Int64,
        to localURL: URL,
        over sftp: SFTPClient,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: localURL)
        defer { try? writer.close() }
        if size > 0 {
            try writer.truncate(atOffset: UInt64(size))
        }

        try await sftp.withFile(filePath: remotePath, flags: .read) { file in
            let handle = Handle(file: file)
            if size <= 0 {
                progress(1)
                return
            }
            var nextOffset: Int64 = 0
            var completedBytes: Int64 = 0

            func nextSlice() -> (Int64, Int)? {
                guard nextOffset < size else { return nil }
                let start = nextOffset
                let length = Int(min(Int64(chunk), size - start))
                nextOffset += Int64(length)
                return (start, length)
            }

            try await withThrowingTaskGroup(of: (Int64, Int, Data).self) { group in
                for _ in 0..<window {
                    guard let (start, length) = nextSlice() else { break }
                    group.addTask {
                        let data = try await read(handle, at: start, length: length)
                        return (start, length, data)
                    }
                }

                while let (start, expectedLength, data) = try await group.next() {
                    try Task.checkCancellation()
                    if data.count < expectedLength {
                        throw CollieSSHError.remoteFileChanged
                    }
                    try writer.seek(toOffset: UInt64(start))
                    try writer.write(contentsOf: data)
                    completedBytes += Int64(data.count)
                    progress(min(1, Double(completedBytes) / Double(size)))

                    if let (nextStart, nextLength) = nextSlice() {
                        group.addTask {
                            let data = try await read(handle, at: nextStart, length: nextLength)
                            return (nextStart, nextLength, data)
                        }
                    }
                }
            }
        }
    }

    /// Servers may answer with fewer bytes than asked for.
    private static func read(_ handle: Handle, at start: Int64, length: Int) async throws -> Data {
        var data = Data(capacity: length)
        while data.count < length {
            let buffer: ByteBuffer
            do {
                buffer = try await handle.file.read(
                    from: UInt64(start) + UInt64(data.count),
                    length: UInt32(length - data.count)
                )
            } catch let status as SFTPMessage.Status where status.errorCode == .eof {
                break
            }
            guard buffer.readableBytes > 0 else { break }
            data.append(contentsOf: buffer.readableBytesView)
        }
        return data
    }
}

struct SSHRemoteFileProvider: RemoteFileProvider {
    let homeDirectory: String?
    private let runStat: @Sendable (@escaping @Sendable (SendableSFTPClient) async throws -> RemoteFileInfo) async throws -> RemoteFileInfo
    private let runDownload: @Sendable (@escaping @Sendable (SendableSFTPClient) async throws -> Void) async throws -> Void

    init(
        runWithRetry: @escaping @Sendable (@escaping @Sendable (SendableSFTPClient) async throws -> RemoteFileInfo) async throws -> RemoteFileInfo,
        runDownloadWithRetry: @escaping @Sendable (@escaping @Sendable (SendableSFTPClient) async throws -> Void) async throws -> Void,
        homeDirectory: String?
    ) {
        self.runStat = runWithRetry
        self.runDownload = runDownloadWithRetry
        self.homeDirectory = homeDirectory
    }

    func stat(_ path: String) async throws -> RemoteFileInfo {
        let homeDirectory = self.homeDirectory
        return try await runStat { sftp in
            var resolved = path
            if path.hasPrefix("~/") {
                let home: String
                if let homeDirectory, !homeDirectory.isEmpty {
                    home = homeDirectory
                } else {
                    home = try await sftp.raw.getRealPath(atPath: ".")
                }
                resolved = home + "/" + path.dropFirst(2)
            }
            do {
                let attributes = try await sftp.raw.getAttributes(at: resolved)
                if let permissions = attributes.permissions, permissions & 0o170000 == 0o040000 {
                    throw CollieSSHError.commandFailed("这是一个目录，无法预览。")
                }
                return RemoteFileInfo(
                    resolvedPath: resolved,
                    size: Int64(attributes.size ?? 0),
                    modifiedAt: attributes.accessModificationTime?.modificationTime
                )
            } catch let status as SFTPMessage.Status where status.errorCode == .noSuchFile {
                throw CollieSSHError.remoteFileMissing(resolved)
            }
        }
    }

    func download(_ info: RemoteFileInfo, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await runDownload { sftp in
            try await SFTPTransfer.download(info.resolvedPath, size: info.size, to: url, over: sftp.raw, progress: progress)
        }
    }
}

struct AdaptiveRemoteFileProvider: RemoteFileProvider {
    let edge: EdgeRemoteFileProvider?
    let ssh: SSHRemoteFileProvider

    func stat(_ path: String) async throws -> RemoteFileInfo {
        if let edge {
            return try await edge.stat(path)
        }
        return try await ssh.stat(path)
    }

    func download(_ info: RemoteFileInfo, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        if let edge {
            try await edge.download(info, to: url, progress: progress)
            return
        }
        try await ssh.download(info, to: url, progress: progress)
    }
}

extension SSHConnectionManager {
    func remoteFileProvider(for machine: MachineProfile) -> AdaptiveRemoteFileProvider {
        let edgeProvider = activeEdgeClient(for: machine.id).map(EdgeRemoteFileProvider.init)
        let sshProvider = SSHRemoteFileProvider(
            runWithRetry: { [weak self] op in
                guard let self else { throw CancellationError() }
                return try await self.withPooledSFTP(machine: machine, operation: op)
            },
            runDownloadWithRetry: { [weak self] op in
                guard let self else { throw CancellationError() }
                try await self.withPooledSFTP(machine: machine, operation: op)
            },
            homeDirectory: runtime(for: machine.id).remoteHomeDir
        )
        return AdaptiveRemoteFileProvider(edge: edgeProvider, ssh: sshProvider)
    }

    /// Uploads a staged file under a collision-free name and returns its remote path.
    /// Uses Edge HTTP/2 streaming upload when connected, else pipelined SFTP.
    func uploadFile(
        _ localURL: URL,
        filename: String,
        to machine: MachineProfile,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let directory = machine.remoteUploadDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "/tmp/collie-uploads"
            : machine.remoteUploadDir
        let name = AttachmentNaming.remoteName(for: filename)
        if let edge = activeEdgeClient(for: machine.id) {
            return try await edge.uploadFile(localURL: localURL, directory: directory, filename: name, progress: progress)
        }
        let remotePath = directory.hasSuffix("/") ? directory + name : directory + "/" + name
        try await ensureRemoteUploadDirectory(directory, on: machine)
        try await withPooledSFTP(machine: machine) { sftp in
            try await SFTPTransfer.upload(localURL, to: remotePath, over: sftp.raw, progress: progress)
        }
        return remotePath
    }
}
