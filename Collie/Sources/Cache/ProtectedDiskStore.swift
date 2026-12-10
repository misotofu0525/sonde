import CryptoKit
import Foundation

/// Encrypted-at-rest, size-capped, per-machine disk tier. Holds data that can always be fetched again.
actor ProtectedDiskStore {
    struct Key: Hashable, Sendable {
        /// Machine scope, so deleting a machine is one directory removal.
        let scope: UUID
        let name: String

        fileprivate var fileName: String {
            SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    private let root: URL
    private let byteLimit: Int
    private var knownBytes: Int?

    init(root: URL, byteLimit: Int) {
        self.root = root
        self.byteLimit = byteLimit
    }

    func data(for key: Key) -> Data? {
        let url = url(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        // Modification date doubles as last access for LRU.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func store(_ data: Data, for key: Key) {
        guard data.count <= byteLimit else { return }
        let url = url(for: key)
        let previous = size(of: url)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return
        }
        knownBytes = knownBytes.map { $0 + data.count - previous } ?? totalBytes()
        if (knownBytes ?? 0) > byteLimit { prune() }
    }

    func remove(_ key: Key) {
        try? FileManager.default.removeItem(at: url(for: key))
        knownBytes = nil
    }

    func removeScope(_ scope: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(scope.uuidString, isDirectory: true))
        knownBytes = nil
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: root)
        knownBytes = nil
    }

    func totalBytes() -> Int {
        files().reduce(0) { $0 + $1.size }
    }

    /// Evicts least recently used entries down to 80% of the limit.
    private func prune() {
        var total = 0
        let entries = files().sorted { $0.lastUsed > $1.lastUsed }
        for entry in entries {
            if total + entry.size > byteLimit * 8 / 10 {
                try? FileManager.default.removeItem(at: entry.url)
            } else {
                total += entry.size
            }
        }
        knownBytes = total
    }

    private func files() -> [(url: URL, size: Int, lastUsed: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        return walker.compactMap { item in
            guard let url = item as? URL,
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    private func size(of url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    private func url(for key: Key) -> URL {
        root.appendingPathComponent(key.scope.uuidString, isDirectory: true).appendingPathComponent(key.fileName)
    }
}
