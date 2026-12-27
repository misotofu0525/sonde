import Foundation
import Security

/// Sonde was called Collie up to build 21. An update that keeps the old bundle id finds hosts, keys and settings under
/// the old names, so they are copied to the new ones once. The originals stay: an older build can still be reinstalled.
enum CollieMigration {
    private static let doneKey = "sonde.migratedFromCollie"

    static func runIfNeeded() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        run(
            defaults: .standard, support: support,
            services: ["ssh-ed25519", "ssh-password"].map { ("com.misotofu.collie.\($0)", "com.misotofu.sonde.\($0)") }
        )
    }

    /// Marked as done only when everything was copied. A second run would bring back hosts deleted since.
    @discardableResult
    static func run(defaults: UserDefaults, support: URL, services: [(old: String, new: String)]) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return true }
        // No short circuit: one failing part must not keep the others from being copied.
        let results = [copyFiles(in: support)] + services.map { copyKeychain(from: $0.old, to: $0.new) }
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("collie.") {
            let newKey = "sonde." + key.dropFirst("collie.".count)
            if defaults.object(forKey: newKey) == nil { defaults.set(value, forKey: newKey) }
        }
        let isComplete = results.allSatisfy { $0 }
        if isComplete { defaults.set(true, forKey: doneKey) }
        return isComplete
    }

    private static func copyFiles(in support: URL) -> Bool {
        let files = FileManager.default
        let old = support.appendingPathComponent("Collie", isDirectory: true)
        let new = support.appendingPathComponent("Sonde", isDirectory: true)
        guard files.fileExists(atPath: old.path) else { return true }
        do {
            try files.createDirectory(at: new, withIntermediateDirectories: true)
            for name in try files.contentsOfDirectory(atPath: old.path) {
                let target = new.appendingPathComponent(name)
                guard !files.fileExists(atPath: target.path) else { continue }
                try files.copyItem(at: old.appendingPathComponent(name), to: target)
            }
            return true
        } catch {
            return false
        }
    }

    private static func copyKeychain(from old: String, to new: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: old,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return true }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return false }
        return items.map { item in
            guard let account = item[kSecAttrAccount as String], let data = item[kSecValueData as String] else { return false }
            let added = SecItemAdd([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: new,
                kSecAttrAccount as String: account,
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ] as CFDictionary, nil)
            return added == errSecSuccess || added == errSecDuplicateItem
        }.allSatisfy { $0 }
    }
}
