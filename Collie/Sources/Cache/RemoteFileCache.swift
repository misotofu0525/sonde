import CryptoKit
import Foundation

struct RemoteFileInfo: Codable, Equatable, Sendable {
    let resolvedPath: String
    let size: Int64
    let modifiedAt: Date?
}

struct CachedRemoteFile: Sendable {
    enum Source: Equatable, Sendable {
        /// Downloaded just now.
        case remote
        /// Size and modification time still match the remote file.
        case cache
        /// Host unreachable; last known copy.
        case offline(Date)
    }

    let localURL: URL
    let info: RemoteFileInfo
    let source: Source
}

/// Where remote files come from. `SSHConnectionManager` in the app, a fake in tests.
protocol RemoteFileProvider: Sendable {
    func stat(_ path: String) async throws -> RemoteFileInfo
    func download(_ info: RemoteFileInfo, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws
}

/// Remote files, validated against size + modification time because agents overwrite screenshots in place.
actor RemoteFileCache {
    private struct Meta: Codable {
        let info: RemoteFileInfo
        let filename: String
        let fetchedAt: Date
    }

    private let root: URL
    private let byteLimit: Int64

    init(root: URL, byteLimit: Int64 = 300 * 1024 * 1024) {
        self.root = root
        self.byteLimit = byteLimit
    }

    func fetch(
        _ path: String,
        machineID: UUID,
        from provider: some RemoteFileProvider,
        maxBytes: Int64,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> CachedRemoteFile {
        let directory = directory(for: path, machineID: machineID)
        let cached = readMeta(in: directory)

        let info: RemoteFileInfo
        do {
            info = try await provider.stat(path)
        } catch {
            if error is CancellationError || Self.isMissingFile(error) { throw error }
            if let cached, let url = existingFile(cached, in: directory) {
                return CachedRemoteFile(localURL: url, info: cached.info, source: .offline(cached.fetchedAt))
            }
            throw error
        }

        if let cached, cached.info.size == info.size, cached.info.modifiedAt == info.modifiedAt, info.modifiedAt != nil,
           let url = existingFile(cached, in: directory) {
            touch(directory)
            return CachedRemoteFile(localURL: url, info: info, source: .cache)
        }
        guard info.size <= maxBytes else { throw CollieSSHError.fileTooLarge(Int(info.size)) }

        let filename = Self.localName(for: info.resolvedPath)
        let temporary = root.appendingPathComponent("incoming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await provider.download(info, to: temporary, progress: progress)

        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(filename)
        try FileManager.default.moveItem(at: temporary, to: destination)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: destination.path)
        let meta = Meta(info: info, filename: filename, fetchedAt: Date())
        try JSONEncoder().encode(meta).write(to: metaURL(in: directory), options: [.atomic, .completeFileProtection])
        prune(keeping: directory)
        return CachedRemoteFile(localURL: destination, info: info, source: .remote)
    }

    /// Local copy without touching the network, for list thumbnails.
    func cachedFile(_ path: String, machineID: UUID) -> URL? {
        let directory = directory(for: path, machineID: machineID)
        return readMeta(in: directory).flatMap { existingFile($0, in: directory) }
    }

    func removeMachine(_ machineID: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(machineID.uuidString, isDirectory: true))
    }

    func removeAll() { try? FileManager.default.removeItem(at: root) }

    func totalBytes() -> Int64 { entries().reduce(0) { $0 + $1.size } }

    // MARK: - Private

    private static func isMissingFile(_ error: any Error) -> Bool {
        if case CollieSSHError.remoteFileMissing = error { return true }
        return false
    }

    private static func localName(for path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? "file"
        return String(name.suffix(120))
    }

    private func directory(for path: String, machineID: UUID) -> URL {
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(machineID.uuidString, isDirectory: true)
            .appendingPathComponent(hash, isDirectory: true)
    }

    private func metaURL(in directory: URL) -> URL { directory.appendingPathComponent(".meta.json") }

    private func readMeta(in directory: URL) -> Meta? {
        guard let data = try? Data(contentsOf: metaURL(in: directory)) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    private func existingFile(_ meta: Meta, in directory: URL) -> URL? {
        let url = directory.appendingPathComponent(meta.filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func touch(_ directory: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: metaURL(in: directory).path)
    }

    private func entries() -> [(directory: URL, size: Int64, lastUsed: Date)] {
        let manager = FileManager.default
        let machines = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return machines.flatMap { machine in
            ((try? manager.contentsOfDirectory(at: machine, includingPropertiesForKeys: nil)) ?? []).map { directory in
                let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                let used = (try? metaURL(in: directory).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                return (directory, size, used ?? .distantPast)
            }
        }
    }

    private func prune(keeping current: URL) {
        let all = entries()
        var total = all.reduce(Int64(0)) { $0 + $1.size }
        guard total > byteLimit else { return }
        for entry in all.sorted(by: { $0.lastUsed < $1.lastUsed })
        where entry.directory.lastPathComponent != current.lastPathComponent {
            try? FileManager.default.removeItem(at: entry.directory)
            total -= entry.size
            if total <= byteLimit * 8 / 10 { break }
        }
    }
}
