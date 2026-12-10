import Foundation
import QuickLookThumbnailing
import UIKit

struct OutgoingAttachment: Identifiable, Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case queued
        case uploading(Double)
        case ready(String)
        case failed(String)
    }

    let id: UUID
    let filename: String
    let byteCount: Int
    let localURL: URL
    var phase: Phase

    var kind: FileKind { FileKind(filename: filename) }

    var remotePath: String? {
        if case .ready(let path) = phase { return path }
        return nil
    }

    var isInFlight: Bool {
        switch phase {
        case .queued, .uploading: true
        case .ready, .failed: false
        }
    }
}

/// Staged attachments of one session. Files are copied into the draft outbox first, so a failed upload, a
/// dropped connection or a killed app never loses what the user picked.
@MainActor
@Observable
final class AttachmentQueue {
    typealias Upload = @MainActor (URL, String, @escaping @Sendable (Double) -> Void) async throws -> String

    nonisolated static let maxBytes = 200 * 1024 * 1024
    private static let maxConcurrent = 2

    private(set) var items: [OutgoingAttachment] = []
    private(set) var thumbnails: [UUID: UIImage] = [:]

    @ObservationIgnored private let key: SessionCacheKey
    @ObservationIgnored private let drafts: DraftStore
    @ObservationIgnored private let upload: Upload
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    init(key: SessionCacheKey, drafts: DraftStore, upload: @escaping Upload) {
        self.key = key
        self.drafts = drafts
        self.upload = upload
        items = drafts.draft(for: key).attachments.compactMap { stored in
            let url = drafts.fileURL(for: stored.id, filename: stored.filename)
            guard stored.remotePath != nil || FileManager.default.fileExists(atPath: url.path) else { return nil }
            return OutgoingAttachment(
                id: stored.id, filename: stored.filename, byteCount: stored.byteCount, localURL: url,
                phase: stored.remotePath.map { .ready($0) } ?? .queued
            )
        }
    }

    /// Sent but not yet confirmed: out of the composer, still in the draft.
    private(set) var hiddenIDs: Set<UUID> = []
    var visibleItems: [OutgoingAttachment] { items.filter { !hiddenIDs.contains($0.id) } }

    func setHidden(_ ids: [UUID], _ hidden: Bool) {
        if hidden { hiddenIDs.formUnion(ids) } else { hiddenIDs.subtract(ids) }
    }

    var isUploading: Bool { items.contains(where: \.isInFlight) }
    var hasFailures: Bool { items.contains { if case .failed = $0.phase { true } else { false } } }

    /// Restarts uploads restored from a previous launch.
    func resume() {
        items.forEach { loadThumbnail(for: $0) }
        startNext()
    }

    enum StageError: LocalizedError, Equatable {
        case tooLarge(String)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .tooLarge(let name): "\(name) 超过 \(AttachmentNaming.sizeText(Int64(AttachmentQueue.maxBytes)))，未添加。"
            case .unreadable(let name): "无法读取 \(name)。"
            }
        }
    }

    func stage(contentsOf url: URL, filename: String? = nil) async throws {
        let name = AttachmentNaming.sanitized(filename ?? url.lastPathComponent)
        let id = UUID()
        let destination = drafts.fileURL(for: id, filename: name)
        let limit = Self.maxBytes
        let size = try await Task.detached(priority: .userInitiated) { () throws -> Int in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values?.isDirectory == true { throw StageError.unreadable(name) }
            if let size = values?.fileSize, size > limit { throw StageError.tooLarge(name) }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
                throw StageError.unreadable(name)
            }
            return (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }.value
        append(OutgoingAttachment(id: id, filename: name, byteCount: size, localURL: destination, phase: .queued))
    }

    func stage(data: Data, filename: String) async throws {
        let name = AttachmentNaming.sanitized(filename)
        guard data.count <= Self.maxBytes else { throw StageError.tooLarge(name) }
        let id = UUID()
        let destination = drafts.fileURL(for: id, filename: name)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }.value
        append(OutgoingAttachment(id: id, filename: name, byteCount: data.count, localURL: destination, phase: .queued))
    }

    func retry(_ id: UUID) {
        setPhase(.queued, for: id)
        startNext()
    }

    func remove(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        items.removeAll { $0.id == id }
        thumbnails[id] = nil
        hiddenIDs.remove(id)
        drafts.removeFile(for: id)
        save()
        startNext()
    }

    /// Call once the prompt referencing these files has been accepted by the host.
    func clearSent(_ ids: [UUID]) {
        ids.forEach { remove($0) }
    }

    // MARK: - Private

    private func append(_ item: OutgoingAttachment) {
        items.append(item)
        save()
        loadThumbnail(for: item)
        startNext()
    }

    private func startNext() {
        let running = tasks.count
        guard running < Self.maxConcurrent else { return }
        for item in items where item.phase == .queued && tasks[item.id] == nil {
            start(item)
            if tasks.count >= Self.maxConcurrent { break }
        }
    }

    private func start(_ item: OutgoingAttachment) {
        let id = item.id
        setPhase(.uploading(0), for: id)
        let onProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.report(fraction, for: id) }
        }
        tasks[id] = Task { [weak self, upload] in
            do {
                let path = try await upload(item.localURL, item.filename, onProgress)
                self?.finish(id, phase: .ready(path))
            } catch is CancellationError {
                self?.tasks[id] = nil
            } catch {
                if SSHErrorFormatter.isCancellation(error) {
                    self?.tasks[id] = nil
                } else {
                    self?.finish(id, phase: .failed(SSHErrorFormatter.userMessage(for: error)))
                }
            }
        }
    }

    private func report(_ fraction: Double, for id: UUID) {
        guard let item = items.first(where: { $0.id == id }), case .uploading(let current) = item.phase else { return }
        // Progress callbacks hop threads and may arrive out of order; whole percents are enough for a ring.
        guard fraction >= current + 0.01 || fraction >= 1 else { return }
        setPhase(.uploading(min(1, fraction)), for: id)
    }

    private func finish(_ id: UUID, phase: OutgoingAttachment.Phase) {
        tasks[id] = nil
        setPhase(phase, for: id)
        save()
        startNext()
    }

    private func setPhase(_ phase: OutgoingAttachment.Phase, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].phase = phase
    }

    private func save() {
        drafts.setAttachments(items.map {
            .init(id: $0.id, filename: $0.filename, byteCount: $0.byteCount, remotePath: $0.remotePath)
        }, for: key)
    }

    private func loadThumbnail(for item: OutgoingAttachment) {
        guard thumbnails[item.id] == nil else { return }
        let id = item.id
        Task { [weak self] in
            if let image = await FileThumbnail.make(for: item.localURL, side: 44) {
                self?.thumbnails[id] = image
            }
        }
    }
}

enum FileThumbnail {
    /// System thumbnails cover images, video, PDF and Office documents alike.
    @MainActor
    static func make(for url: URL, side: CGFloat) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: UITraitCollection.current.displayScale > 0 ? UITraitCollection.current.displayScale : 3,
            representationTypes: .thumbnail
        )
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }
}
