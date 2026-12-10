import Foundation

/// The app's storage tiers in one place.
///
/// | Tier | Holds | Lifetime |
/// | --- | --- | --- |
/// | Memory | blocks, reading position, expanded cards | process |
/// | Disk (Caches, file-protected, capped) | session text, remote files | until evicted, cleared, or the machine is deleted |
/// | Remote | conditional reads: nothing is transferred when the checksum matches | - |
/// | Drafts (Application Support) | unsent text and attachments | until sent or 30 days old |
@MainActor
final class CollieCaches {
    static let shared = CollieCaches(
        cacheRoot: directory(.cachesDirectory),
        dataRoot: directory(.applicationSupportDirectory)
    )

    let sessions: SessionContentCache
    let files: RemoteFileCache
    let drafts: DraftStore

    init(cacheRoot: URL, dataRoot: URL, defaults: UserDefaults = .standard) {
        sessions = SessionContentCache(
            disk: ProtectedDiskStore(root: cacheRoot.appendingPathComponent("Sessions", isDirectory: true), byteLimit: 40 * 1024 * 1024),
            summariesDirectory: cacheRoot,
            defaults: defaults
        )
        files = RemoteFileCache(root: cacheRoot.appendingPathComponent("Files", isDirectory: true))
        drafts = DraftStore(root: dataRoot.appendingPathComponent("Drafts", isDirectory: true))
    }

    struct Usage: Equatable {
        var sessionBytes = 0
        var fileBytes: Int64 = 0
        var draftCount = 0
    }

    func usage() async -> Usage {
        Usage(sessionBytes: await sessions.diskBytes(), fileBytes: await files.totalBytes(), draftCount: drafts.count)
    }

    /// Clears everything that can be fetched again. Drafts stay.
    func clear() async {
        await sessions.removeAll()
        await files.removeAll()
    }

    func removeMachine(_ machineID: UUID) async {
        await sessions.removeMachine(machineID)
        await files.removeMachine(machineID)
        drafts.removeMachine(machineID)
    }

    func flush() async {
        drafts.flush()
        await sessions.flush()
    }

    private static func directory(_ search: FileManager.SearchPathDirectory) -> URL {
        (FileManager.default.urls(for: search, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Collie", isDirectory: true)
    }
}
