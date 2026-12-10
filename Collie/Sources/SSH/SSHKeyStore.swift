import CryptoKit
import Foundation
import Security

struct StoredSSHKey: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var label: String
    let createdAt: Date
    let publicKeyAuthorizedLine: String
    let sha256Fingerprint: String

    var authorizedKeysInstallCommand: String {
        "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo \(ShellEscaping.quote(publicKeyAuthorizedLine)) >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }
}

enum SSHKeyStoreError: Error, LocalizedError {
    case keychainFailure(OSStatus)
    case keyNotFound

    var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            "Keychain 错误（OSStatus \(status)）"
        case .keyNotFound:
            "未在 Keychain 中找到对应的 SSH 私钥"
        }
    }
}

@MainActor
@Observable
final class SSHKeyStore {
    private static let metadataDefaultsKey = "collie.sshKeys.metadata.v1"
    private static let keychainService = "com.misotofu.collie.ssh-ed25519"
    private static let passwordService = "com.misotofu.collie.ssh-password"

    private(set) var keys: [StoredSSHKey] = []

    init() {
        loadMetadata()
    }

    func generateKey(label: String = "Sonde iPhone") throws -> StoredSSHKey {
        let privateKey = Curve25519.Signing.PrivateKey()
        let keyID = UUID()

        try saveRawPrivateKey(privateKey.rawRepresentation, for: keyID)

        let wirePub = Self.openSSHEd25519WirePublicKey(privateKey.publicKey.rawRepresentation)
        let comment = label
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let authorizedLine = "ssh-ed25519 \(wirePub.base64EncodedString()) \(comment.isEmpty ? "sonde" : comment)"
        let digest = SHA256.hash(data: wirePub)
        let fingerprint = "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")

        let item = StoredSSHKey(
            id: keyID,
            label: label,
            createdAt: Date(),
            publicKeyAuthorizedLine: authorizedLine,
            sha256Fingerprint: fingerprint
        )
        keys.insert(item, at: 0)
        persistMetadata()
        return item
    }

    func ensureDefaultKey() throws -> StoredSSHKey {
        if let first = keys.first {
            return first
        }
        return try generateKey(label: "Sonde iPhone")
    }

    func loadPrivateKey(id: UUID) throws -> Curve25519.Signing.PrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status == errSecItemNotFound {
                throw SSHKeyStoreError.keyNotFound
            }
            throw SSHKeyStoreError.keychainFailure(status)
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
    }

    func deleteKey(id: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: id.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
        keys.removeAll { $0.id == id }
        persistMetadata()
    }

    func savePassword(_ password: String, for machineID: UUID) throws {
        let data = Data(password.utf8)
        let account = machineID.uuidString
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.passwordService,
            kSecAttrAccount as String: account,
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw SSHKeyStoreError.keychainFailure(updateStatus)
        }

        var addQuery = matchQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SSHKeyStoreError.keychainFailure(addStatus)
        }
    }

    func loadPassword(for machineID: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.passwordService,
            kSecAttrAccount as String: machineID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deletePassword(for machineID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.passwordService,
            kSecAttrAccount as String: machineID.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// RFC 8709 OpenSSH Ed25519 public key wire encoding:
    /// uint32(11) || "ssh-ed25519" || uint32(32) || rawPublicKeyBytes
    nonisolated static func openSSHEd25519WirePublicKey(_ rawPublicKey: Data) -> Data {
        var out = Data()
        let algo = Data("ssh-ed25519".utf8)
        out.appendBigEndianUInt32(UInt32(algo.count))
        out.append(algo)
        out.appendBigEndianUInt32(UInt32(rawPublicKey.count))
        out.append(rawPublicKey)
        return out
    }

    private func saveRawPrivateKey(_ raw: Data, for id: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: id.uuidString,
            kSecValueData as String: raw,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SSHKeyStoreError.keychainFailure(status)
        }
    }

    private func loadMetadata() {
        guard let data = UserDefaults.standard.data(forKey: Self.metadataDefaultsKey),
              let decoded = try? JSONDecoder().decode([StoredSSHKey].self, from: data) else {
            return
        }
        keys = decoded
    }

    private func persistMetadata() {
        if let encoded = try? JSONEncoder().encode(keys) {
            UserDefaults.standard.set(encoded, forKey: Self.metadataDefaultsKey)
        }
    }
}

private extension Data {
    mutating func appendBigEndianUInt32(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}
