import CryptoKit
import Foundation
import NIO
@preconcurrency import NIOSSH

/// Trust-On-First-Use (TOFU) host key validator stored in UserDefaults.
/// Records the first seen SSH host key per `host:port` and rejects unexpected changes
/// until the user explicitly resets the host key in Machine Settings.
final class TOFUHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let hostIdentifier: String
    private let store: KnownHostsStore

    init(host: String, port: Int, store: KnownHostsStore = .shared) {
        self.hostIdentifier = "\(host.lowercased()):\(port)"
        self.store = store
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        var buffer = ByteBufferAllocator().buffer(capacity: 128)
        hostKey.write(to: &buffer)
        let rawBytes = Data(buffer.readableBytesView)
        let digest = SHA256.hash(data: rawBytes)
        let fingerprint = "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")

        switch store.verifyOrRecord(fingerprint: fingerprint, for: hostIdentifier) {
        case .accepted:
            validationCompletePromise.succeed(())
        case .mismatch(let expected, let actual):
            validationCompletePromise.fail(KnownHostMismatchError(host: hostIdentifier, expected: expected, actual: actual))
        }
    }
}

struct KnownHostMismatchError: Error, LocalizedError, Sendable {
    let host: String
    let expected: String
    let actual: String

    var errorDescription: String? {
        "主机密钥变更（\(host)）。已记录：\(expected)，当前收到：\(actual)。如主机已重装，请在机器设置中重置已知主机指纹。"
    }
}

final class KnownHostsStore: @unchecked Sendable {
    static let shared = KnownHostsStore()

    private static let defaultsKey = "collie.knownHosts.fingerprints.v1"
    private let lock = NSLock()

    enum VerificationResult {
        case accepted
        case mismatch(expected: String, actual: String)
    }

    func verifyOrRecord(fingerprint: String, for hostIdentifier: String) -> VerificationResult {
        lock.lock()
        defer { lock.unlock() }

        var table = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        if let existing = table[hostIdentifier] {
            if existing == fingerprint {
                return .accepted
            }
            return .mismatch(expected: existing, actual: fingerprint)
        }
        table[hostIdentifier] = fingerprint
        UserDefaults.standard.set(table, forKey: Self.defaultsKey)
        return .accepted
    }

    func fingerprint(for host: String, port: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(host.lowercased()):\(port)"
        let table = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        return table[key]
    }

    func reset(host: String, port: Int) {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(host.lowercased()):\(port)"
        var table = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        table.removeValue(forKey: key)
        UserDefaults.standard.set(table, forKey: Self.defaultsKey)
    }

    func edgeIdentifier(for machineID: UUID) -> String {
        "edge-tls:\(machineID.uuidString.lowercased())"
    }

    func edgeFingerprint(for machineID: UUID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let table = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        return table[edgeIdentifier(for: machineID)]
    }

    func resetEdgeFingerprint(for machineID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var table = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        table.removeValue(forKey: edgeIdentifier(for: machineID))
        UserDefaults.standard.set(table, forKey: Self.defaultsKey)
    }
}
