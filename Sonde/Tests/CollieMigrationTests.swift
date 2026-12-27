import Foundation
import Security
import Testing
@testable import Sonde

@Suite("Collie to Sonde migration")
struct CollieMigrationTests {
    private func keychain(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private func read(_ service: String, _ account: String) -> Data? {
        var result: AnyObject?
        var query = keychain(service, account)
        query[kSecReturnData as String] = true
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    @Test("Hosts, settings and keys are copied once, and nothing newer is overwritten")
    func migrates() throws {
        let tag = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: tag))
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(tag)
        let old = "test.collie.\(tag)", new = "test.sonde.\(tag)"
        defer {
            defaults.removePersistentDomain(forName: tag)
            try? FileManager.default.removeItem(at: support)
            for service in [old, new] { for account in ["a", "b"] { SecItemDelete(keychain(service, account) as CFDictionary) } }
        }
        let drafts = support.appendingPathComponent("Collie/Drafts")
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
        try Data("hosts".utf8).write(to: support.appendingPathComponent("Collie/machines.json"))
        try Data("draft".utf8).write(to: drafts.appendingPathComponent("drafts.json"))
        defaults.set(["h": "fp"], forKey: "collie.knownHosts.fingerprints.v1")
        defaults.set(true, forKey: "collie.persistSessions")
        defaults.set(false, forKey: "sonde.persistSessions")
        for account in ["a", "b"] {
            var item = keychain(old, account)
            item[kSecValueData as String] = Data("secret-\(account)".utf8)
            #expect(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
        }

        #expect(CollieMigration.run(defaults: defaults, support: support, services: [(old, new)]))
        let hosts = support.appendingPathComponent("Sonde/machines.json")
        #expect(try Data(contentsOf: hosts) == Data("hosts".utf8))
        #expect(FileManager.default.fileExists(atPath: support.appendingPathComponent("Sonde/Drafts/drafts.json").path))
        #expect(defaults.dictionary(forKey: "sonde.knownHosts.fingerprints.v1") as? [String: String] == ["h": "fp"])
        #expect(defaults.bool(forKey: "sonde.persistSessions") == false)
        #expect(read(new, "a") == Data("secret-a".utf8))
        #expect(read(new, "b") == Data("secret-b".utf8))
        #expect(read(old, "a") != nil)

        try FileManager.default.removeItem(at: hosts)
        SecItemDelete(keychain(new, "a") as CFDictionary)
        CollieMigration.run(defaults: defaults, support: support, services: [(old, new)])
        #expect(!FileManager.default.fileExists(atPath: hosts.path))
        #expect(read(new, "a") == nil)
    }
}
