import CryptoKit
import Foundation
import Security

/// Stateless Ed25519 request signing matching `sonded/internal/auth/auth.go` (zero extra auth RTT).
enum SondeEdgeAuth {
    /// Canonical message signed by Sonde iOS: `"SONDE-V1\n<unix_ts>\n<METHOD>\n<PATH>"`.
    static func signingMessage(timestamp: Int64, method: String, path: String) -> Data {
        Data("SONDE-V1\n\(timestamp)\n\(method.uppercased())\n\(path)".utf8)
    }

    static func authorizationHeader(
        privateKey: Curve25519.Signing.PrivateKey,
        method: String,
        path: String,
        now: Date = Date()
    ) throws -> String {
        let ts = Int64(now.timeIntervalSince1970)
        let msg = signingMessage(timestamp: ts, method: method, path: path)
        let sig = try privateKey.signature(for: msg)
        let pubEnc = base64URLNoPad(privateKey.publicKey.rawRepresentation)
        let sigEnc = base64URLNoPad(sig)
        return "SondeEd25519 \(ts).\(pubEnc).\(sigEnc)"
    }

    static func base64URLNoPad(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// TOFU TLS leaf certificate fingerprint pinning for `sonded` self-signed certs.
/// Pins by `machineID` so switching between WireGuard/LAN IP and Tailscale IP for the same machine
/// shares the exact same certificate identity.
final class SondeEdgeTrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let machineID: UUID
    private let store: KnownHostsStore
    private let lock = NSLock()
    private var lastMismatchError: KnownHostMismatchError?

    init(machineID: UUID, store: KnownHostsStore = .shared) {
        self.machineID = machineID
        self.store = store
    }

    func consumeMismatchError() -> KnownHostMismatchError? {
        lock.lock()
        defer { lock.unlock() }
        let err = lastMismatchError
        lastMismatchError = nil
        return err
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        // Extract leaf DER certificate and verify/record SHA-256 fingerprint via TOFU.
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let der = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: der)
        let fingerprint = "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let identifier = store.edgeIdentifier(for: machineID)

        switch store.verifyOrRecord(fingerprint: fingerprint, for: identifier) {
        case .accepted:
            completionHandler(.useCredential, URLCredential(trust: trust))
        case .mismatch(let expected, let actual):
            lock.lock()
            lastMismatchError = KnownHostMismatchError(
                host: "\(challenge.protectionSpace.host):\(challenge.protectionSpace.port) (Edge TLS)",
                expected: expected,
                actual: actual
            )
            lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
