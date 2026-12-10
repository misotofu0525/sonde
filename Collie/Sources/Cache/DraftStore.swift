import Foundation

/// Unsent composer text and attachments. This is user data, not cache: it lives in Application Support and
/// is never touched by cache clearing or the system purging Caches.
@MainActor
final class DraftStore {
    struct StoredAttachment: Codable, Equatable, Sendable {
        let id: UUID
        var filename: String
        var byteCount: Int
        /// Set once the upload has finished.
        var remotePath: String?
    }

    struct Draft: Codable, Equatable, Sendable {
        var text = ""
        var attachments: [StoredAttachment] = []
        var updatedAt = Date()

        var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
    }

    private struct Stored: Codable {
        let key: SessionCacheKey
        let draft: Draft
    }

    private static let maxAge: TimeInterval = 30 * 24 * 3600

    private let root: URL
    private var drafts: [SessionCacheKey: Draft] = [:]
    private var saveTask: Task<Void, Never>?

    init(root: URL) {
        self.root = root
        load()
        removeOrphanedFiles()
    }

    func draft(for key: SessionCacheKey) -> Draft { drafts[key] ?? Draft() }

    var count: Int { drafts.count }

    func setText(_ text: String, for key: SessionCacheKey) {
        mutate(key) { $0.text = text }
    }

    func setAttachments(_ attachments: [StoredAttachment], for key: SessionCacheKey) {
        mutate(key) { $0.attachments = attachments }
    }

    /// Where the staged copy of an attachment lives until it has been sent.
    func fileURL(for attachment: UUID, filename: String) -> URL {
        outbox.appendingPathComponent(attachment.uuidString, isDirectory: true).appendingPathComponent(filename)
    }

    func removeFile(for attachment: UUID) {
        try? FileManager.default.removeItem(at: outbox.appendingPathComponent(attachment.uuidString, isDirectory: true))
    }

    func removeMachine(_ machineID: UUID) {
        for (key, draft) in drafts where key.machineID == machineID {
            draft.attachments.forEach { removeFile(for: $0.id) }
            drafts[key] = nil
        }
        flush()
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        let payload = drafts.map { Stored(key: $0.key, draft: $0.value) }
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func mutate(_ key: SessionCacheKey, _ change: (inout Draft) -> Void) {
        var draft = drafts[key] ?? Draft()
        let before = draft
        change(&draft)
        guard draft != before else { return }
        draft.updatedAt = Date()
        drafts[key] = draft.isEmpty ? nil : draft
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return }
        let cutoff = Date().addingTimeInterval(-Self.maxAge)
        drafts = Dictionary(
            stored.filter { $0.draft.updatedAt > cutoff }.map { ($0.key, $0.draft) },
            uniquingKeysWith: { $0.updatedAt > $1.updatedAt ? $0 : $1 }
        )
    }

    private func removeOrphanedFiles() {
        let referenced = Set(drafts.values.flatMap(\.attachments).map(\.id.uuidString))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: outbox.path)) ?? []
        for name in names where !referenced.contains(name) {
            try? FileManager.default.removeItem(at: outbox.appendingPathComponent(name))
        }
    }

    private var indexURL: URL { root.appendingPathComponent("drafts.json") }
    private var outbox: URL { root.appendingPathComponent("Outbox", isDirectory: true) }
}
