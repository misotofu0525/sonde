import CryptoKit
import Foundation
import os

struct SondeEdgeEndpoint: Equatable, Sendable {
    let host: String
    let port: Int
    let rttMs: Int

    var isLAN: Bool {
        host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasPrefix("172.") || host == "127.0.0.1"
    }
}

struct SondeEdgeSnapshotPush: Sendable {
    let protocolVersion: Int
    let capabilities: [String]
    let providers: [EdgeProviderInfo]
    let homeDir: String?
    let herdrAvailable: Bool
    let herdrBin: String?
    let snapshot: HerdrSessionSnapshot?
    let previews: [String: String]

    var supportsSessionsV2: Bool {
        protocolVersion >= 2 || capabilities.contains("sessions_v2")
    }
}

struct SondeEdgePanePush: Sendable {
    let paneId: String
    let checksum: String?
    let baseChecksum: String?
    let lines: Int
    let revision: UInt64
    let mode: String // "full", "delta", "unchanged"
    let text: String?
    let prefixBytes: Int
    let appendText: String?
}

/// UTF-8 byte-accurate prefix-delta reconstructor matching `sonded/internal/herdr/hub.go`.
enum SondeEdgeDeltaReconstructor {
    static func apply(
        previousText: String?,
        previousChecksum: String?,
        update: SondeEdgePanePush
    ) -> String? {
        switch update.mode {
        case "full":
            return update.text
        case "delta":
            guard let prev = previousText,
                  let prevSum = previousChecksum,
                  let baseSum = update.baseChecksum,
                  prevSum == baseSum,
                  let append = update.appendText else {
                return nil
            }
            let prevUTF8 = Data(prev.utf8)
            guard update.prefixBytes >= 0 && update.prefixBytes <= prevUTF8.count else {
                return nil
            }
            let prefixData = prevUTF8.prefix(update.prefixBytes)
            guard let prefixStr = String(data: prefixData, encoding: .utf8) else {
                return nil
            }
            return prefixStr + append
        default:
            return nil
        }
    }
}

enum SondeEdgeError: Error, LocalizedError {
    case unreachable
    case unauthorized(String)
    case httpStatus(Int, String)
    case disconnected
    case rpcFailed(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unreachable:
            "无法连接 Sonde Edge Agent"
        case .unauthorized(let detail):
            "Sonde Edge 鉴权失败（请确认公钥已写入 ~/.ssh/authorized_keys）：\(detail)"
        case .httpStatus(let code, let body):
            body.isEmpty ? "Edge 请求失败（HTTP \(code)）" : body
        case .disconnected:
            "Edge 长连接已断开"
        case .rpcFailed(let msg):
            msg
        case .invalidResponse:
            "Edge 返回了无效的数据格式"
        }
    }
}

/// Persistent TLS 1.3 + HTTP/2 + WebSocket client for a single host's `sonded` Edge Agent.
/// Supports Happy Eyeballs multi-endpoint racing (WireGuard/LAN IP vs Tailscale IP),
/// zero-extra-RTT Ed25519 auth, pushed snapshots & pane deltas, native PTY streams, and fast HTTP/2 file transfers.
final class SondeEdgeClient: @unchecked Sendable {
    let machineID: UUID
    let endpoint: SondeEdgeEndpoint
    private let privateKey: Curve25519.Signing.PrivateKey
    private let trustDelegate: SondeEdgeTrustDelegate
    private let session: URLSession

    private struct State {
        var wsTask: URLSessionWebSocketTask?
        var receiveTask: Task<Void, Never>?
        var isConnected = false
        var protocolVersion: Int = 1
        var capabilities: Set<String> = []
        var providers: [EdgeProviderInfo] = []
        var reqSeq: UInt64 = 0
        var pendingRPCs: [String: CheckedContinuation<Data, Error>] = [:]
        var paneCallbacks: [String: @Sendable (SondeEdgePanePush) -> Void] = [:]
        var v2EventCallbacks: [String: @Sendable (EdgeSessionEvent) -> Void] = [:]
        var ptyOutputCallbacks: [String: @Sendable ([UInt8]) -> Void] = [:]
        var ptyExitCallbacks: [String: @Sendable (String?) -> Void] = [:]
        var onSnapshot: (@Sendable (SondeEdgeSnapshotPush) -> Void)?
        var onV2SessionChanged: (@Sendable (EdgeSessionSummary) -> Void)?
        var onDisconnect: (@Sendable () -> Void)?
        var lastPongAt: Date = Date()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        machineID: UUID,
        endpoint: SondeEdgeEndpoint,
        privateKey: Curve25519.Signing.PrivateKey
    ) {
        self.machineID = machineID
        self.endpoint = endpoint
        self.privateKey = privateKey
        let delegate = SondeEdgeTrustDelegate(machineID: machineID)
        self.trustDelegate = delegate

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 300
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    var isConnected: Bool {
        state.withLock { $0.isConnected }
    }

    var protocolVersion: Int {
        state.withLock { $0.protocolVersion }
    }

    var supportsSessionsV2: Bool {
        state.withLock { $0.protocolVersion >= 2 || $0.capabilities.contains("sessions_v2") }
    }

    var providers: [EdgeProviderInfo] {
        state.withLock { $0.providers }
    }

    var baseHTTPSURLString: String {
        let host = endpoint.host.contains(":") && !endpoint.host.hasPrefix("[") ? "[\(endpoint.host)]" : endpoint.host
        return "https://\(host):\(endpoint.port)"
    }

    var baseWSSURLString: String {
        let host = endpoint.host.contains(":") && !endpoint.host.hasPrefix("[") ? "[\(endpoint.host)]" : endpoint.host
        return "wss://\(host):\(endpoint.port)"
    }

    func setCallbacks(
        onSnapshot: @escaping @Sendable (SondeEdgeSnapshotPush) -> Void,
        onV2SessionChanged: (@Sendable (EdgeSessionSummary) -> Void)? = nil,
        onDisconnect: @escaping @Sendable () -> Void
    ) {
        state.withLock { s in
            s.onSnapshot = onSnapshot
            s.onV2SessionChanged = onV2SessionChanged
            s.onDisconnect = onDisconnect
        }
    }

    // MARK: - Happy Eyeballs Multi-Endpoint Racing

    /// Races `/v1/health` concurrently across all candidate hosts (LAN / WireGuard IP vs Tailscale IP).
    /// Returns the first healthy endpoint with its measured round-trip time.
    static func raceEndpoints(
        machineID: UUID,
        hosts: [String],
        port: Int,
        timeoutSeconds: Double = 1.4
    ) async throws -> SondeEdgeEndpoint {
        let cleanHosts = hosts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanHosts.isEmpty, port > 0 else {
            throw SondeEdgeError.unreachable
        }

        return try await withThrowingTaskGroup(of: SondeEdgeEndpoint?.self) { group in
            for host in cleanHosts {
                group.addTask {
                    let delegate = SondeEdgeTrustDelegate(machineID: machineID)
                    let cfg = URLSessionConfiguration.ephemeral
                    cfg.timeoutIntervalForRequest = timeoutSeconds
                    cfg.timeoutIntervalForResource = timeoutSeconds
                    cfg.waitsForConnectivity = false
                    let sess = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
                    defer { sess.invalidateAndCancel() }

                    let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
                    guard let url = URL(string: "https://\(formattedHost):\(port)/v1/health") else { return nil }
                    var req = URLRequest(url: url)
                    req.httpMethod = "GET"
                    req.timeoutInterval = timeoutSeconds

                    let t0 = ContinuousClock.now
                    do {
                        let (_, resp) = try await sess.data(for: req)
                        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
                        let elapsed = t0.duration(to: .now)
                        let ms = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
                        return SondeEdgeEndpoint(host: host, port: port, rttMs: ms)
                    } catch {
                        if let mismatch = delegate.consumeMismatchError() {
                            throw mismatch
                        }
                        #if DEBUG
                        print("[SondeEdge] health \(host):\(port) failed: \(error)")
                        #endif
                        return nil
                    }
                }
            }

            while let result = try await group.next() {
                if let winner = result {
                    group.cancelAll()
                    return winner
                }
            }
            throw SondeEdgeError.unreachable
        }
    }

    // MARK: - Authenticated Requests

    func signedRequest(method: String, path: String, queryItems: [URLQueryItem] = [], timeout: TimeInterval = 10) throws -> URLRequest {
        var comps = URLComponents(string: baseHTTPSURLString + path)
        if !queryItems.isEmpty {
            comps?.queryItems = queryItems
        }
        guard let url = comps?.url else { throw SondeEdgeError.invalidResponse }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        let authHeader = try SondeEdgeAuth.authorizationHeader(privateKey: privateKey, method: method, path: path)
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        return req
    }

    func signedWebSocketRequest(path: String, queryItems: [URLQueryItem] = []) throws -> URLRequest {
        var comps = URLComponents(string: baseWSSURLString + path)
        if !queryItems.isEmpty {
            comps?.queryItems = queryItems
        }
        guard let url = comps?.url else { throw SondeEdgeError.invalidResponse }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        let authHeader = try SondeEdgeAuth.authorizationHeader(privateKey: privateKey, method: "GET", path: path)
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        return req
    }

    func makeTunnelWebSocket(remotePort: Int) throws -> URLSessionWebSocketTask {
        let req = try signedWebSocketRequest(
            path: "/v1/tcp-tunnel",
            queryItems: [URLQueryItem(name: "port", value: String(remotePort))]
        )
        let task = session.webSocketTask(with: req)
        task.maximumMessageSize = 8 * 1024 * 1024
        task.resume()
        return task
    }

    // MARK: - Persistent WebSocket Lifecycle

    /// Opens `/v1/ws` and waits for the initial `hello` frame (containing `home_dir`, `snapshot`, and `previews`).
    func connect() async throws -> SondeEdgeSnapshotPush {
        let req = try signedWebSocketRequest(path: "/v1/ws")
        let task = session.webSocketTask(with: req)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()

        // First message MUST be `hello` — gives us immediate auth verification + snapshot + previews in 1 RTT!
        let firstMsg: URLSessionWebSocketTask.Message
        do {
            firstMsg = try await withTimeout(seconds: 4.5) {
                try await task.receive()
            }
        } catch {
            task.cancel(with: .goingAway, reason: nil)
            if let mismatch = trustDelegate.consumeMismatchError() {
                throw mismatch
            }
            if let httpResp = task.response as? HTTPURLResponse, httpResp.statusCode == 401 {
                throw SondeEdgeError.unauthorized("HTTP 401")
            }
            throw error
        }

        let helloData: Data
        switch firstMsg {
        case .string(let s): helloData = Data(s.utf8)
        case .data(let d): helloData = d
        @unknown default:
            task.cancel(with: .goingAway, reason: nil)
            throw SondeEdgeError.invalidResponse
        }

        let helloPush = try Self.decodeSnapshotEnvelope(from: helloData)

        let receiveTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runReceiveLoop(task: task)
        }

        state.withLock { s in
            s.wsTask = task
            s.receiveTask = receiveTask
            s.isConnected = true
            s.protocolVersion = helloPush.protocolVersion
            s.capabilities = Set(helloPush.capabilities)
            s.providers = helloPush.providers
            s.lastPongAt = Date()
        }

        return helloPush
    }

    func close() {
        let (wsTask, receiveTask, pending, ptyExits) = state.withLock { s -> (
            URLSessionWebSocketTask?,
            Task<Void, Never>?,
            [CheckedContinuation<Data, Error>],
            [@Sendable (String?) -> Void]
        ) in
            s.isConnected = false
            let t = s.wsTask
            let r = s.receiveTask
            s.wsTask = nil
            s.receiveTask = nil
            let p = Array(s.pendingRPCs.values)
            s.pendingRPCs.removeAll()
            s.paneCallbacks.removeAll()
            s.v2EventCallbacks.removeAll()
            s.ptyOutputCallbacks.removeAll()
            let exits = Array(s.ptyExitCallbacks.values)
            s.ptyExitCallbacks.removeAll()
            s.onV2SessionChanged = nil
            s.onDisconnect = nil
            return (t, r, p, exits)
        }
        receiveTask?.cancel()
        wsTask?.cancel(with: .normalClosure, reason: nil)
        for cont in pending {
            cont.resume(throwing: SondeEdgeError.disconnected)
        }
        for exitCb in ptyExits {
            exitCb("连接已关闭")
        }
        session.invalidateAndCancel()
    }

    /// Fast application-level WS ping to verify a potentially iOS-suspended socket in <= 600ms.
    func ping(timeoutSeconds: Double = 0.7) async -> Bool {
        guard isConnected else { return false }
        do {
            _ = try await sendRPCAndWait(payload: ["type": "ping"], timeoutSeconds: timeoutSeconds)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Pane Subscriptions & Control

    func subscribePane(
        paneId: String,
        lines: Int,
        knownChecksum: String?,
        onUpdate: @escaping @Sendable (SondeEdgePanePush) -> Void
    ) async throws -> SondeEdgePanePush {
        state.withLock { s in
            s.paneCallbacks[paneId] = onUpdate
        }
        var payload: [String: Any] = [
            "type": "subscribe_pane",
            "pane_id": paneId,
            "lines": lines,
        ]
        if let knownChecksum, !knownChecksum.isEmpty {
            payload["known_checksum"] = knownChecksum
        }
        let raw = try await sendRPCAndWait(payload: payload, timeoutSeconds: lines > 700 ? 10 : 6)
        return try Self.decodePaneMessage(from: raw)
    }

    func unsubscribePane(paneId: String) {
        state.withLock { s in
            _ = s.paneCallbacks.removeValue(forKey: paneId)
        }
        sendFireAndForget(["type": "unsubscribe_pane", "pane_id": paneId])
    }

    func sendText(paneId: String, agentTarget: String?, text: String, submit: Bool) async throws {
        var payload: [String: Any] = [
            "type": "send_text",
            "pane_id": paneId,
            "text": text,
            "submit": submit,
        ]
        if let agentTarget {
            payload["agent_target"] = agentTarget
        }
        let timeout: Double = text.utf8.count > 1024 ? 12 : 8
        _ = try await sendRPCAndWait(payload: payload, timeoutSeconds: timeout)
    }

    func sendKeys(paneId: String, keys: [String]) async throws {
        _ = try await sendRPCAndWait(
            payload: [
                "type": "send_keys",
                "pane_id": paneId,
                "keys": keys,
            ],
            timeoutSeconds: 6
        )
    }

    func requestSnapshotRefresh() async throws -> SondeEdgeSnapshotPush {
        let raw = try await sendRPCAndWait(payload: ["type": "refresh_snapshot"], timeoutSeconds: 5)
        return try Self.decodeSnapshotEnvelope(from: raw)
    }

    // MARK: - Native Structured Sessions (v2)

    func listV2Sessions(
        provider: String? = nil,
        cwd: String? = nil,
        limit: Int = 50
    ) async throws -> (providers: [EdgeProviderInfo], sessions: [EdgeSessionSummary]) {
        var payload: [String: Any] = [
            "type": "v2_list_sessions",
            "limit": limit,
        ]
        if let provider, !provider.isEmpty { payload["provider"] = provider }
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }

        let raw = try await sendRPCAndWait(payload: payload, timeoutSeconds: 15)
        struct Envelope: Decodable {
            struct Body: Decodable {
                let providers: [EdgeProviderInfo]?
                let sessions: [EdgeSessionSummary]?
            }
            let result: Body?
            let error: String?
        }
        let decoded = try EdgeWireJSON.makeDecoder().decode(Envelope.self, from: raw)
        if let err = decoded.error { throw SondeEdgeError.rpcFailed(err) }
        let providers = decoded.result?.providers ?? []
        if !providers.isEmpty {
            state.withLock { $0.providers = providers }
        }
        return (providers, decoded.result?.sessions ?? [])
    }

    func createV2Session(
        provider: String,
        cwd: String,
        model: String? = nil,
        mode: String? = nil,
        skipPermissions: Bool = false
    ) async throws -> EdgeSessionDetail {
        var payload: [String: Any] = [
            "type": "v2_create_session",
            "provider": provider,
            "cwd": cwd,
        ]
        if let model, !model.isEmpty { payload["model"] = model }
        if let mode, !mode.isEmpty { payload["mode"] = mode }
        if skipPermissions { payload["skip_permissions"] = true }

        let raw = try await sendRPCAndWait(payload: payload, timeoutSeconds: 25)
        struct Envelope: Decodable {
            struct Body: Decodable {
                let session: EdgeSessionDetail
            }
            let result: Body?
            let error: String?
        }
        let decoded = try EdgeWireJSON.makeDecoder().decode(Envelope.self, from: raw)
        if let err = decoded.error { throw SondeEdgeError.rpcFailed(err) }
        guard let detail = decoded.result?.session else { throw SondeEdgeError.invalidResponse }
        return detail
    }

    func subscribeV2Session(
        sessionId: String,
        cwd: String?,
        sinceSeq: UInt64,
        onEvent: @escaping @Sendable (EdgeSessionEvent) -> Void
    ) async throws -> EdgeSubscribeResult {
        // Register live callback BEFORE RPC so events pushed right after subscribe are never dropped.
        state.withLock { s in
            s.v2EventCallbacks[sessionId] = onEvent
        }
        var payload: [String: Any] = [
            "type": "v2_subscribe_session",
            "session_id": sessionId,
            "since_seq": sinceSeq,
        ]
        if let cwd, !cwd.isEmpty {
            payload["cwd"] = cwd
        }
        do {
            let raw = try await sendRPCAndWait(payload: payload, timeoutSeconds: 25)
            struct Envelope: Decodable {
                let result: EdgeSubscribeResult?
                let error: String?
            }
            let decoded = try EdgeWireJSON.makeDecoder().decode(Envelope.self, from: raw)
            if let err = decoded.error { throw SondeEdgeError.rpcFailed(err) }
            guard let res = decoded.result else { throw SondeEdgeError.invalidResponse }
            return res
        } catch {
            state.withLock { _ = $0.v2EventCallbacks.removeValue(forKey: sessionId) }
            throw error
        }
    }

    func unsubscribeV2Session(sessionId: String) {
        state.withLock { _ = $0.v2EventCallbacks.removeValue(forKey: sessionId) }
        sendFireAndForget(["type": "v2_unsubscribe_session", "session_id": sessionId])
    }

    func sendV2Prompt(
        sessionId: String,
        cwd: String?,
        text: String,
        attachments: [EdgePromptAttachment] = []
    ) async throws {
        var payload: [String: Any] = [
            "type": "v2_send_prompt",
            "session_id": sessionId,
            "text": text,
        ]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        if !attachments.isEmpty {
            payload["attachments"] = attachments.map(\.wireDict)
        }
        _ = try await sendRPCAndWait(payload: payload, timeoutSeconds: 15)
    }

    func cancelV2Turn(sessionId: String) async throws {
        _ = try await sendRPCAndWait(
            payload: ["type": "v2_cancel_turn", "session_id": sessionId],
            timeoutSeconds: 8
        )
    }

    func respondV2Approval(sessionId: String, approvalId: String, optionId: String) async throws {
        _ = try await sendRPCAndWait(
            payload: [
                "type": "v2_respond_approval",
                "session_id": sessionId,
                "approval_id": approvalId,
                "option_id": optionId,
            ],
            timeoutSeconds: 10
        )
    }

    func setV2Config(
        sessionId: String,
        cwd: String?,
        configId: String,
        value: String
    ) async throws -> [EdgeConfigOption] {
        var payload: [String: Any] = [
            "type": "v2_set_config",
            "session_id": sessionId,
            "config_id": configId,
            "value": value,
        ]
        if let cwd, !cwd.isEmpty { payload["cwd"] = cwd }
        let raw = try await sendRPCAndWait(payload: payload, timeoutSeconds: 12)
        struct Envelope: Decodable {
            struct Body: Decodable {
                let config_options: [EdgeConfigOption]?
            }
            let result: Body?
            let error: String?
        }
        let decoded = try EdgeWireJSON.makeDecoder().decode(Envelope.self, from: raw)
        if let err = decoded.error { throw SondeEdgeError.rpcFailed(err) }
        return decoded.result?.config_options ?? []
    }

    func execCommand(_ command: String, timeoutSeconds: Double = 8) async throws -> String {
        let data = try await sendRPCAndWait(
            payload: [
                "type": "rpc",
                "method": "exec",
                "params": [
                    "command": command,
                    "timeout_seconds": timeoutSeconds,
                ],
            ],
            timeoutSeconds: timeoutSeconds + 2
        )
        struct ExecResp: Decodable {
            struct Body: Decodable { let stdout: String }
            let result: Body?
            let error: String?
        }
        let decoded = try JSONDecoder().decode(ExecResp.self, from: data)
        if let err = decoded.error { throw SondeEdgeError.rpcFailed(err) }
        return decoded.result?.stdout ?? ""
    }

    func herdrRPC(method: String, params: [String: Any] = [:], timeoutSeconds: Double = 35) async throws -> Data {
        let data = try await sendRPCAndWait(
            payload: [
                "type": "rpc",
                "method": "herdr",
                "params": [
                    "method": method,
                    "params": params,
                ],
            ],
            timeoutSeconds: timeoutSeconds
        )
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SondeEdgeError.invalidResponse
        }
        if let err = obj["error"] as? String {
            throw SondeEdgeError.rpcFailed(err)
        }
        guard let result = obj["result"] else {
            return Data("{}".utf8)
        }
        return try JSONSerialization.data(withJSONObject: result)
    }

    func ensureDirectory(path: String, create: Bool) async throws -> String {
        let data = try await sendRPCAndWait(
            payload: [
                "type": "rpc",
                "method": "ensure_dir",
                "params": [
                    "path": path,
                    "create": create,
                ],
            ],
            timeoutSeconds: 6
        )
        struct DirResp: Decodable {
            struct Body: Decodable { let path: String }
            let result: Body?
            let error: String?
        }
        let decoded = try JSONDecoder().decode(DirResp.self, from: data)
        if let err = decoded.error {
            if err.contains("DIRECTORY_NOT_FOUND") {
                throw CollieSSHError.commandFailed("远端目录不存在：\(path)")
            }
            throw SondeEdgeError.rpcFailed(err)
        }
        return decoded.result?.path ?? path
    }

    // MARK: - Native PTY Streaming over WebSocket

    func openPTY(
        ptyId: String,
        agentTarget: String?,
        command: String?,
        cwd: String?,
        cols: Int,
        rows: Int,
        onOutput: @escaping @Sendable ([UInt8]) -> Void,
        onExit: @escaping @Sendable (String?) -> Void
    ) async throws {
        state.withLock { s in
            s.ptyOutputCallbacks[ptyId] = onOutput
            s.ptyExitCallbacks[ptyId] = onExit
        }
        var payload: [String: Any] = [
            "type": "pty_open",
            "pty_id": ptyId,
            "cols": cols,
            "rows": rows,
        ]
        if let agentTarget { payload["agent_target"] = agentTarget }
        if let command { payload["command"] = command }
        if let cwd { payload["cwd"] = cwd }

        do {
            _ = try await sendRPCAndWait(payload: payload, timeoutSeconds: 8)
        } catch {
            state.withLock { s in
                _ = s.ptyOutputCallbacks.removeValue(forKey: ptyId)
                _ = s.ptyExitCallbacks.removeValue(forKey: ptyId)
            }
            throw error
        }
    }

    func sendPTYInput(ptyId: String, bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        let b64 = Data(bytes).base64EncodedString()
        sendFireAndForget([
            "type": "pty_input",
            "pty_id": ptyId,
            "data_b64": b64,
        ])
    }

    func resizePTY(ptyId: String, cols: Int, rows: Int) {
        sendFireAndForget([
            "type": "pty_resize",
            "pty_id": ptyId,
            "cols": cols,
            "rows": rows,
        ])
    }

    func closePTY(ptyId: String) {
        state.withLock { s in
            _ = s.ptyOutputCallbacks.removeValue(forKey: ptyId)
            _ = s.ptyExitCallbacks.removeValue(forKey: ptyId)
        }
        sendFireAndForget(["type": "pty_close", "pty_id": ptyId])
    }

    // MARK: - HTTP/2 File & Directory APIs

    func statFile(path: String) async throws -> RemoteFileInfo {
        let req = try signedRequest(
            method: "GET",
            path: "/v1/stat",
            queryItems: [URLQueryItem(name: "path", value: path)],
            timeout: 8
        )
        let (data, resp) = try await performHTTP(req)
        if resp.statusCode == 404 {
            throw CollieSSHError.remoteFileMissing(path)
        }
        guard resp.statusCode == 200 else {
            throw SondeEdgeError.httpStatus(resp.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        struct StatDTO: Decodable {
            let resolved_path: String
            let size: Int64
            let is_dir: Bool
            let mtime: Int64
        }
        let dto = try JSONDecoder().decode(StatDTO.self, from: data)
        if dto.is_dir {
            throw CollieSSHError.commandFailed("这是一个目录，无法预览。")
        }
        return RemoteFileInfo(
            resolvedPath: dto.resolved_path,
            size: dto.size,
            modifiedAt: Date(timeIntervalSince1970: TimeInterval(dto.mtime))
        )
    }

    func downloadFile(
        path: String,
        expectedSize: Int64,
        to destinationURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let req = try signedRequest(
            method: "GET",
            path: "/v1/file",
            queryItems: [URLQueryItem(name: "path", value: path)],
            timeout: 120
        )
        let (bytesStream, urlResp) = try await session.bytes(for: req)
        guard let http = urlResp as? HTTPURLResponse else {
            throw SondeEdgeError.invalidResponse
        }
        if http.statusCode == 404 {
            throw CollieSSHError.remoteFileMissing(path)
        }
        guard http.statusCode == 200 else {
            throw SondeEdgeError.httpStatus(http.statusCode, "")
        }

        let total = max(expectedSize, http.expectedContentLength)
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var written: Int64 = 0
        for try await byte in bytesStream {
            buffer.append(byte)
            if buffer.count >= 32 * 1024 {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if total > 0 {
                    progress(min(1, Double(written) / Double(total)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            written += Int64(buffer.count)
        }
        progress(1)
    }

    func uploadFile(
        localURL: URL,
        directory: String,
        filename: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        let req = try signedRequest(
            method: "POST",
            path: "/v1/upload",
            queryItems: [
                URLQueryItem(name: "dir", value: directory),
                URLQueryItem(name: "name", value: filename),
            ],
            timeout: 180
        )
        progress(0.1)
        let (data, urlResp) = try await session.upload(for: req, fromFile: localURL)
        guard let http = urlResp as? HTTPURLResponse else {
            throw SondeEdgeError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw SondeEdgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        struct UploadResp: Decodable { let path: String }
        let decoded = try JSONDecoder().decode(UploadResp.self, from: data)
        progress(1.0)
        return decoded.path
    }

    func listDirectory(path: String, dirsOnly: Bool = false) async throws -> (resolvedPath: String, entries: [RemoteDirectoryEntry]) {
        var items = [URLQueryItem(name: "path", value: path)]
        if dirsOnly {
            items.append(URLQueryItem(name: "dirs_only", value: "1"))
        }
        let req = try signedRequest(method: "GET", path: "/v1/dir", queryItems: items, timeout: 8)
        let (data, resp) = try await performHTTP(req)
        guard resp.statusCode == 200 else {
            throw SondeEdgeError.httpStatus(resp.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        struct DirDTO: Decodable {
            struct Entry: Decodable {
                let name: String
                let full_path: String
                let is_dir: Bool
                let size: Int64
                let modified_at: Int64?
            }
            let resolved_path: String
            let entries: [Entry]
        }
        let dto = try JSONDecoder().decode(DirDTO.self, from: data)
        let mapped = dto.entries.map {
            RemoteDirectoryEntry(
                name: $0.name,
                fullPath: $0.full_path,
                isDirectory: $0.is_dir,
                size: $0.size,
                modifiedAt: $0.modified_at.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            )
        }
        return (dto.resolved_path, mapped)
    }

    // MARK: - Internal Framing & Receive Loop

    private func performHTTP(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw SondeEdgeError.invalidResponse
            }
            if http.statusCode == 401 {
                throw SondeEdgeError.unauthorized(String(data: data, encoding: .utf8) ?? "")
            }
            return (data, http)
        } catch {
            if let mismatch = trustDelegate.consumeMismatchError() {
                throw mismatch
            }
            throw error
        }
    }

    private func sendFireAndForget(_ dict: [String: Any]) {
        guard let ws = state.withLock({ $0.wsTask }),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        Task {
            try? await ws.send(.string(text))
        }
    }

    private func sendRPCAndWait(payload: [String: Any], timeoutSeconds: Double) async throws -> Data {
        let (reqID, ws): (String, URLSessionWebSocketTask) = try state.withLock { s in
            guard s.isConnected, let task = s.wsTask else {
                throw SondeEdgeError.disconnected
            }
            s.reqSeq &+= 1
            return ("r\(s.reqSeq)", task)
        }

        var full = payload
        full["req_id"] = reqID
        let data = try JSONSerialization.data(withJSONObject: full)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SondeEdgeError.invalidResponse
        }

        return try await withTimeout(seconds: timeoutSeconds) {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    let registered: Bool = self.state.withLock { s in
                        guard s.isConnected else { return false }
                        s.pendingRPCs[reqID] = cont
                        return true
                    }
                    guard registered else {
                        cont.resume(throwing: SondeEdgeError.disconnected)
                        return
                    }
                    Task {
                        do {
                            try await ws.send(.string(text))
                        } catch {
                            let pending = self.state.withLock { s in
                                s.pendingRPCs.removeValue(forKey: reqID)
                            }
                            pending?.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                let pending = self.state.withLock { s in
                    s.pendingRPCs.removeValue(forKey: reqID)
                }
                pending?.resume(throwing: CancellationError())
            }
        }
    }

    private func runReceiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let msg = try await task.receive()
                let data: Data
                switch msg {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                handleInboundFrame(data)
            } catch {
                break
            }
        }

        let (onDisconnect, pending, ptyExits) = state.withLock { s -> (
            (@Sendable () -> Void)?,
            [CheckedContinuation<Data, Error>],
            [@Sendable (String?) -> Void]
        ) in
            guard s.wsTask === task else { return (nil, [], []) }
            s.isConnected = false
            s.wsTask = nil
            let cb = s.onDisconnect
            s.onDisconnect = nil
            let p = Array(s.pendingRPCs.values)
            s.pendingRPCs.removeAll()
            let exits = Array(s.ptyExitCallbacks.values)
            s.ptyExitCallbacks.removeAll()
            s.ptyOutputCallbacks.removeAll()
            s.v2EventCallbacks.removeAll()
            s.onV2SessionChanged = nil
            return (cb, p, exits)
        }
        for cont in pending {
            cont.resume(throwing: SondeEdgeError.disconnected)
        }
        for exitCb in ptyExits {
            exitCb("Edge 连接已断开")
        }
        onDisconnect?()
    }

    private func handleInboundFrame(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        // Resolve matching RPC continuation first if `req_id` is present.
        if let reqID = obj["req_id"] as? String, !reqID.isEmpty {
            let cont = state.withLock { s in
                s.pendingRPCs.removeValue(forKey: reqID)
            }
            if let cont {
                if type == "rpc_response", let err = obj["error"] as? String {
                    cont.resume(throwing: SondeEdgeError.rpcFailed(err))
                } else {
                    cont.resume(returning: data)
                }
                // For snapshot pushes triggered by `refresh_snapshot`, also fall through to update runtime state.
                if type != "snapshot" {
                    return
                }
            }
        }

        switch type {
        case "pong":
            state.withLock { $0.lastPongAt = Date() }

        case "snapshot", "hello":
            if let push = try? Self.decodeSnapshotEnvelope(from: data),
               let cb = state.withLock({ $0.onSnapshot }) {
                cb(push)
            }

        case "pane_content", "pane_unchanged":
            if let push = try? Self.decodePaneMessage(from: data),
               let cb = state.withLock({ $0.paneCallbacks[push.paneId] }) {
                cb(push)
            }

        case "v2_event":
            struct WireV2Event: Decodable {
                let session_id: String?
                let event: EdgeSessionEvent
            }
            if let decoded = try? EdgeWireJSON.makeDecoder().decode(WireV2Event.self, from: data) {
                let sid = decoded.session_id ?? decoded.event.sessionId
                if let cb = state.withLock({ $0.v2EventCallbacks[sid] }) {
                    cb(decoded.event)
                }
            }

        case "v2_sessions_changed":
            struct WireV2Change: Decodable {
                let session: EdgeSessionSummary
            }
            if let decoded = try? EdgeWireJSON.makeDecoder().decode(WireV2Change.self, from: data),
               let cb = state.withLock({ $0.onV2SessionChanged }) {
                cb(decoded.session)
            }

        case "pty_output":
            if let ptyId = obj["pty_id"] as? String,
               let b64 = obj["data_b64"] as? String,
               let raw = Data(base64Encoded: b64),
               let cb = state.withLock({ $0.ptyOutputCallbacks[ptyId] }) {
                cb(Array(raw))
            }

        case "pty_exit":
            if let ptyId = obj["pty_id"] as? String {
                let reason = obj["reason"] as? String
                let cb = state.withLock { s -> (@Sendable (String?) -> Void)? in
                    s.ptyOutputCallbacks.removeValue(forKey: ptyId)
                    return s.ptyExitCallbacks.removeValue(forKey: ptyId)
                }
                cb?(reason?.isEmpty == false ? reason : nil)
            }

        default:
            break
        }
    }

    private static func decodeSnapshotEnvelope(from data: Data) throws -> SondeEdgeSnapshotPush {
        struct WireSnap: Decodable {
            let `protocol`: Int?
            let capabilities: [String]?
            let providers: [EdgeProviderInfo]?
            let home_dir: String?
            let herdr_available: Bool?
            let herdr_bin: String?
            let snapshot: HerdrSessionSnapshot?
            let previews: [String: String]?
        }
        let wire = try EdgeWireJSON.makeDecoder().decode(WireSnap.self, from: data)
        return SondeEdgeSnapshotPush(
            protocolVersion: wire.`protocol` ?? 1,
            capabilities: wire.capabilities ?? [],
            providers: wire.providers ?? [],
            homeDir: wire.home_dir,
            herdrAvailable: wire.herdr_available ?? (wire.snapshot != nil),
            herdrBin: wire.herdr_bin,
            snapshot: wire.snapshot,
            previews: wire.previews ?? [:]
        )
    }

    private static func decodePaneMessage(from data: Data) throws -> SondeEdgePanePush {
        struct WirePaneMsg: Decodable {
            struct Update: Decodable {
                let pane_id: String
                let checksum: String?
                let base_checksum: String?
                let lines: Int?
                let revision: UInt64?
                let mode: String
                let text: String?
                let prefix_bytes: Int?
                let append_text: String?
            }
            let type: String
            let pane_id: String?
            let checksum: String?
            let update: Update?
            let error: String?
        }
        let msg = try JSONDecoder().decode(WirePaneMsg.self, from: data)
        if let err = msg.error {
            throw SondeEdgeError.rpcFailed(err)
        }
        if msg.type == "pane_unchanged" {
            return SondeEdgePanePush(
                paneId: msg.pane_id ?? "",
                checksum: msg.checksum,
                baseChecksum: nil,
                lines: 0,
                revision: 0,
                mode: "unchanged",
                text: nil,
                prefixBytes: 0,
                appendText: nil
            )
        }
        guard let u = msg.update else {
            throw SondeEdgeError.invalidResponse
        }
        return SondeEdgePanePush(
            paneId: u.pane_id,
            checksum: u.checksum,
            baseChecksum: u.base_checksum,
            lines: u.lines ?? 320,
            revision: u.revision ?? 0,
            mode: u.mode,
            text: u.text,
            prefixBytes: u.prefix_bytes ?? 0,
            appendText: u.append_text
        )
    }

    private func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw CollieSSHError.timedOut
            }
            guard let first = try await group.next() else {
                throw CollieSSHError.timedOut
            }
            group.cancelAll()
            return first
        }
    }
}

/// `RemoteFileProvider` backed by `SondeEdgeClient` HTTP/2 `/v1/stat` and `/v1/file`.
struct EdgeRemoteFileProvider: RemoteFileProvider {
    let client: SondeEdgeClient

    func stat(_ path: String) async throws -> RemoteFileInfo {
        try await client.statFile(path: path)
    }

    func download(_ info: RemoteFileInfo, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await client.downloadFile(path: info.resolvedPath, expectedSize: info.size, to: url, progress: progress)
    }
}
