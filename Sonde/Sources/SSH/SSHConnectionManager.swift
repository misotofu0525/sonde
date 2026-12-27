@preconcurrency import Citadel
import CryptoKit
import Foundation
import Network
import NIO
@preconcurrency import NIOSSH
import os

/// Citadel's `SSHClient` dispatches all operations onto its NIO EventLoop safely,
/// but predates Swift 6 `Sendable` conformance.
final class SendableSSHClient: @unchecked Sendable {
    let raw: SSHClient

    init(_ raw: SSHClient) {
        self.raw = raw
    }

    var isConnected: Bool { raw.isConnected }
}

final class SendableSFTPClient: @unchecked Sendable {
    let raw: SFTPClient
    let parentClientID: ObjectIdentifier

    init(_ raw: SFTPClient, parentClientID: ObjectIdentifier) {
        self.raw = raw
        self.parentClientID = parentClientID
    }

    var isActive: Bool { raw.isActive }
}

struct AgentStatusTransition: Sendable, Hashable {
    let machineID: UUID
    let machineName: String
    let paneID: String
    let agentName: String
    let workspaceLabel: String
    let from: HerdrAgentStatus
    let to: HerdrAgentStatus
    let message: String?
}

struct RemoteDirectoryEntry: Identifiable, Hashable, Sendable {
    let name: String
    let fullPath: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: Date?

    var id: String { fullPath }
}

enum MachineConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected(herdrAvailable: Bool)
    case failed(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var statusLabel: String {
        switch self {
        case .disconnected: "未连接"
        case .connecting: "连接中…"
        case .connected(true): "Herdr 在线"
        case .connected(false): "SSH 在线"
        case .failed: "连接失败"
        }
    }
}

enum ActiveTransport: Equatable, Sendable {
    case none
    case edge(host: String, rttMs: Int, isLAN: Bool)
    case ssh

    var shortBadge: String? {
        switch self {
        case .none: nil
        case .edge(_, let rttMs, let isLAN):
            isLAN ? "EDGE LAN · \(rttMs)ms" : "EDGE · \(rttMs)ms"
        case .ssh:
            "SSH"
        }
    }

    var isEdge: Bool {
        if case .edge = self { return true }
        return false
    }
}

struct MachineRuntimeState: Sendable {
    var connectionState: MachineConnectionState = .disconnected
    var activeTransport: ActiveTransport = .none
    var snapshot: HerdrSessionSnapshot?
    var lastUpdated: Date?
    var remoteHomeDir: String?
    var resolvedHerdrPath: String?
    var isStaleCache: Bool = false
    var edgeProtocolVersion: Int = 1
    var edgeCapabilities: [String] = []
    var edgeProviders: [EdgeProviderInfo] = []
    var v2Sessions: [EdgeSessionSummary] = []

    var supportsSessionsV2: Bool {
        edgeProtocolVersion >= 2 || edgeCapabilities.contains("sessions_v2")
    }

    var availableNativeProviders: [EdgeProviderInfo] {
        edgeProviders.filter(\.available)
    }

    var hasNativeSessions: Bool {
        supportsSessionsV2 && !availableNativeProviders.isEmpty
    }

    func supportsNativeProvider(_ providerID: String) -> Bool {
        supportsSessionsV2 && availableNativeProviders.contains(where: { $0.id.caseInsensitiveCompare(providerID) == .orderedSame })
    }
}

private struct CachedMachineSnapshot: Codable {
    let snapshot: HerdrSessionSnapshot
    let remoteHomeDir: String?
    let cachedAt: Date
}

enum SondeSSHError: Error, LocalizedError {
    case missingPassword
    case emptyOutput
    case timedOut
    case fileTooLarge(Int)
    case remoteFileMissing(String)
    case remoteFileChanged
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingPassword:
            "未找到该机器的 SSH 密码，请在机器配置中重新填写。"
        case .emptyOutput:
            "远端未返回有效数据。"
        case .timedOut:
            "连接超时，已准备重连。"
        case .fileTooLarge(let bytes):
            "文件较大（\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))），未自动下载。"
        case .remoteFileMissing(let path):
            "远端没有这个文件：\(path)"
        case .remoteFileChanged:
            "文件在传输过程中被修改，请重试。"
        case .commandFailed(let detail):
            detail
        }
    }
}

enum SSHErrorFormatter {
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let desc = String(describing: error).lowercased()
        return desc.contains("cancellationerror")
    }

    /// True when the failure is likely caused by a dead/half-open socket or transient link drop
    /// (safe to drop the cached SSHClient and reconnect once).
    static func isRetriableTransportError(_ error: Error) -> Bool {
        if isCancellation(error) { return false }
        if error is KnownHostMismatchError { return false }
        if let sondeErr = error as? SondeSSHError {
            switch sondeErr {
            case .timedOut: return true
            case .missingPassword, .emptyOutput, .fileTooLarge, .remoteFileMissing, .remoteFileChanged, .commandFailed:
                return false
            }
        }
        if let channelErr = error as? ChannelError {
            switch channelErr {
            case .eof, .ioOnClosedChannel, .alreadyClosed, .outputClosed, .inputClosed, .connectTimeout, .writeHostUnreachable:
                return true
            default:
                return false
            }
        }
        if let ioErr = error as? IOError {
            switch ioErr.errnoCode {
            case EPIPE, ECONNRESET, ETIMEDOUT, ENETDOWN, ENETUNREACH, EHOSTUNREACH, ECONNABORTED, ENOTCONN:
                return true
            default:
                return false
            }
        }
        let desc = "\(type(of: error)) \(error.localizedDescription) \(String(describing: error))".lowercased()
        if desc.contains("authentication") || desc.contains("authfail") || desc.contains("permission denied")
            || desc.contains("hostkey") || desc.contains("host key") || desc.contains("knownhost") {
            return false
        }
        let transportHints = [
            "broken pipe", "connection reset", "eof", "closed", "disconnected",
            "timed out", "timeout", "channelerror", "not connected", "software caused connection abort",
            "channelcreationfailed", "connectionfailed"
        ]
        return transportHints.contains(where: { desc.contains($0) })
    }

    /// Converts low-level Citadel / SwiftNIO / POSIX errors into concise, actionable Chinese messages.
    static func userMessage(for error: Error) -> String {
        if isCancellation(error) { return "操作已取消" }
        if let mismatch = error as? KnownHostMismatchError {
            return mismatch.errorDescription ?? "主机 SSH 指纹已变更，请在节点配置中核对"
        }
        if let sondeErr = error as? SondeSSHError, let msg = sondeErr.errorDescription {
            return msg
        }
        if let fwd = error as? LocalPortForwardError, let msg = fwd.errorDescription {
            return msg
        }
        if let sftp = error as? SFTPMessage.Status {
            switch sftp.errorCode {
            case .noSuchFile: return "远端文件不存在"
            case .permissionDenied: return "无权限访问该远端路径"
            case .connectionLost, .noConnection: return "SFTP 连接已断开，请重试"
            default: break
            }
        }
        if let channelErr = error as? ChannelError {
            switch channelErr {
            case .connectTimeout:
                return "连接超时，请确认 Tailscale 已开启且主机在线"
            case .eof, .ioOnClosedChannel, .alreadyClosed, .outputClosed, .inputClosed:
                return "SSH 连接已中断，请稍候或手动重连"
            case .writeHostUnreachable:
                return "无法路由到目标主机，请检查网络与 Tailscale"
            default:
                break
            }
        }
        if let ioErr = error as? IOError {
            switch ioErr.errnoCode {
            case ECONNREFUSED:
                return "目标端口拒绝连接，请确认 sshd 已启动且端口正确"
            case EHOSTUNREACH, ENETUNREACH, ENETDOWN:
                return "无法访问目标主机，请检查网络或 Tailscale 状态"
            case ETIMEDOUT:
                return "连接超时，请确认主机已唤醒且网络通畅"
            case ECONNRESET, EPIPE, ECONNABORTED, ENOTCONN:
                return "连接意外中断，请重试"
            default:
                break
            }
        }

        let raw = "\(String(describing: error)) \(error.localizedDescription)".lowercased()
        if raw.contains("authentication") || raw.contains("userauth") || raw.contains("permission denied") || raw.contains("allauthenticationoptionsfailed") {
            return "SSH 认证失败，请检查公钥或密码配置"
        }
        if raw.contains("connection refused") || raw.contains("econnrefused") {
            return "目标端口拒绝连接，请确认 sshd 服务与端口"
        }
        if raw.contains("timed out") || raw.contains("timeout") {
            return "连接超时，请检查 Tailscale 或主机在线状态"
        }
        if raw.contains("nodename nor servname") || raw.contains("unknown host") || raw.contains("dns") {
            return "无法解析主机地址，请检查域名或 Tailscale MagicDNS"
        }
        if raw.contains("connection reset") || raw.contains("broken pipe") || raw.contains("eof") || raw.contains("closed") {
            return "远端连接已断开，请重试"
        }
        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if localized.isEmpty || localized.contains("The operation couldn’t be completed") || localized.contains("The operation couldn't be completed") {
            return "远程连接异常，请稍后重试"
        }
        return localized
    }
}

@MainActor
@Observable
final class SSHConnectionManager {
    private static let cacheFileName = "snapshots_cache.json"
    private nonisolated static let homeMarker = "__SONDE_HOME__="
    private nonisolated static let herdrMarker = "__SONDE_HERDR__="
    private nonisolated static let batchPaneStartPrefix = "__SONDE_PANE_START__:"
    private nonisolated static let batchPaneEndMarker = "__SONDE_PANE_END__"

    private let machineStore: MachineStore
    private let keyStore: SSHKeyStore

    private(set) var runtimeByMachine: [UUID: MachineRuntimeState] = [:] {
        didSet {
            rebuildAgentCaches()
        }
    }
    private(set) var refreshingMachineIDs: Set<UUID> = []
    private(set) var userInitiatedRefreshingIDs: Set<UUID> = []
    var isRefreshingAll: Bool { !refreshingMachineIDs.isEmpty }

    /// True only when at least one machine in `machines` is actively syncing due to user action
    /// (or initial connect when none of the scoped machines are online yet), excluding background
    /// retries of already-offline machines so the top bar stays calm.
    func isVisiblyRefreshing(for machines: [MachineProfile]) -> Bool {
        let ids = Set(machines.map(\.id))
        let activeInScope = refreshingMachineIDs.intersection(ids)
        guard !activeInScope.isEmpty else { return false }

        let anyOnline = machines.contains { runtime(for: $0.id).connectionState.isConnected }
        if !anyOnline {
            // Cold connect: show subtle sync until at least one machine in this Space responds.
            return true
        }
        // Once at least one node is live, only reflect user-initiated refreshes of non-known-offline nodes.
        let manualInScope = userInitiatedRefreshingIDs.intersection(ids)
        return manualInScope.contains { id in
            (consecutiveFailuresByMachine[id] ?? 0) == 0
        }
    }
    private(set) var cachedAggregatedAgents: [AggregatedAgentItem] = []
    private(set) var cachedStableOrderedAgents: [AggregatedAgentItem] = []
    private(set) var cachedBlockedAgentCount: Int = 0
    @ObservationIgnored private var cachedMachineSignature: [UUID] = []

    @ObservationIgnored var onAgentStatusTransitions: (([AgentStatusTransition]) -> Void)?

    private var clients: [UUID: SendableSSHClient] = [:]
    private var edgeClients: [UUID: SondeEdgeClient] = [:]
    @ObservationIgnored private var edgeConnectingTasks: [UUID: Task<SondeEdgeClient?, Never>] = [:]
    @ObservationIgnored private var edgeUnavailableUntil: [UUID: Date] = [:]
    @ObservationIgnored private var edgeTunnels: [String: EdgeLocalPortTunnel] = [:]
    @ObservationIgnored private var sftpClients: [UUID: SendableSFTPClient] = [:]
    @ObservationIgnored private var sftpOpeningTasks: [UUID: Task<SendableSFTPClient, Error>] = [:]
    @ObservationIgnored private var ensuredUploadDirs: Set<String> = []
    @ObservationIgnored private var connectingTasks: [UUID: Task<SendableSSHClient, Error>] = [:]
    private var tunnels: [String: LocalPortForwardTunnel] = [:]
    @ObservationIgnored private var prefetchTasksByMachine: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var pathChangeTask: Task<Void, Never>?
    @ObservationIgnored private var lastNetworkFingerprint: String?
    @ObservationIgnored private var lastBackgroundAt: Date?
    @ObservationIgnored private var foregroundRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var consecutiveFailuresByMachine: [UUID: Int] = [:]
    @ObservationIgnored private var nextAutoRefreshEligibleAt: [UUID: Date] = [:]
    @ObservationIgnored private var snapshotSaveTask: Task<Void, Never>?

    init(machineStore: MachineStore, keyStore: SSHKeyStore) {
        self.machineStore = machineStore
        self.keyStore = keyStore
        loadCachedSnapshots()
        rebuildAgentCaches()
        startNetworkPathMonitor()
    }

    deinit {
        pathMonitor?.cancel()
    }

    private func startNetworkPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let primaryType: String
            if path.usesInterfaceType(.wiredEthernet) {
                primaryType = "wired"
            } else if path.usesInterfaceType(.wifi) {
                primaryType = "wifi"
            } else if path.usesInterfaceType(.cellular) {
                primaryType = "cellular"
            } else {
                primaryType = "other"
            }
            let fingerprint = "\(path.status)|\(primaryType)"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.lastNetworkFingerprint
                self.lastNetworkFingerprint = fingerprint
                guard let previous, previous != fingerprint else { return }
                self.pathChangeTask?.cancel()
                self.pathChangeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(550))
                    guard !Task.isCancelled, let self else { return }
                    if path.status != .satisfied {
                        await self.invalidateAllClients()
                        return
                    }
                    // Primary interface switched (e.g. Wi-Fi <-> Cellular): fast-probe live sockets first
                    // instead of blindly killing healthy Tailscale connections on transient route jitter.
                    await self.probeLiveClientsOrInvalidate()
                    if !self.machineStore.machines.isEmpty {
                        await self.refreshAllMachines(probeFirst: true)
                    }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.misotofu.sonde.netpath", qos: .utility))
        pathMonitor = monitor
    }

    /// Probes existing connected Edge and SSH clients with tight timeouts and drops only the stale ones.
    /// Runs concurrently so Edge clients confirm liveness in <=650ms and SSH clients in <=900ms.
    private func probeLiveClientsOrInvalidate() async {
        let sshSnapshot = clients
        let edgeSnapshot = edgeClients
        guard !sshSnapshot.isEmpty || !edgeSnapshot.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for (machineID, edge) in edgeSnapshot {
                let id = ObjectIdentifier(edge)
                group.addTask {
                    let alive = await edge.ping(timeoutSeconds: 0.65)
                    if !alive {
                        await self.invalidateEdgeClient(machineID: machineID, ifMatching: id)
                    }
                }
            }
            for (machineID, ssh) in sshSnapshot {
                let id = ObjectIdentifier(ssh)
                group.addTask {
                    do {
                        _ = try await Self.executeWithTimeout(client: ssh, command: "true", timeoutSeconds: 0.9, maxResponseSize: 256)
                    } catch {
                        await self.invalidateClient(machineID: machineID, ifMatching: id)
                    }
                }
            }
        }
    }

    func runtime(for machineID: UUID) -> MachineRuntimeState {
        runtimeByMachine[machineID] ?? MachineRuntimeState()
    }

    private func rebuildAgentCaches() {
        let machines = machineStore.machines
        cachedMachineSignature = machines.map(\.id)

        var stable: [AggregatedAgentItem] = []
        var blocked = 0
        for machine in machines {
            guard let rt = runtimeByMachine[machine.id] else { continue }

            // 1. Native `sonded` v2 sessions: surface ONLY live/active sessions in `01 FEED`;
            // unopened on-disk history sessions stay cleanly under `02 NODES -> MachineDetailView`.
            let activeV2 = rt.v2Sessions.filter { $0.active || $0.status != .idle }
            for sess in activeV2 {
                let projected = sess.asProjectedAgent()
                if projected.agentStatus == .blocked { blocked += 1 }
                stable.append(
                    AggregatedAgentItem(
                        machine: machine,
                        workspaceLabel: sess.projectName ?? "NATIVE",
                        tabLabel: sess.providerShortLabel,
                        agent: projected,
                        pane: nil,
                        edgeSession: sess
                    )
                )
            }

            // 2. Optional Herdr snapshot sessions.
            guard let snapshot = rt.snapshot else { continue }
            let workspaceMap = Dictionary(uniqueKeysWithValues: snapshot.workspaces.map { ($0.workspaceId, $0.label) })
            let tabMap = Dictionary(uniqueKeysWithValues: snapshot.tabs.map { ($0.tabId, $0.label) })
            let paneMap = Dictionary(uniqueKeysWithValues: snapshot.panes.map { ($0.paneId, $0) })
            let wsOrder = Dictionary(uniqueKeysWithValues: snapshot.workspaces.enumerated().map { ($0.element.workspaceId, $0.offset) })
            let sortedAgents = snapshot.agents.sorted { lhs, rhs in
                let lw = wsOrder[lhs.workspaceId] ?? Int.max
                let rw = wsOrder[rhs.workspaceId] ?? Int.max
                if lw != rw { return lw < rw }
                return lhs.paneId.localizedStandardCompare(rhs.paneId) == .orderedAscending
            }
            for agent in sortedAgents {
                if agent.agentStatus == .blocked { blocked += 1 }
                stable.append(
                    AggregatedAgentItem(
                        machine: machine,
                        workspaceLabel: workspaceMap[agent.workspaceId] ?? agent.workspaceId,
                        tabLabel: tabMap[agent.tabId] ?? agent.tabId,
                        agent: agent,
                        pane: paneMap[agent.paneId]
                    )
                )
            }
        }

        let aggregated = stable.sorted { lhs, rhs in
            if lhs.agent.agentStatus.sortPriority != rhs.agent.agentStatus.sortPriority {
                return lhs.agent.agentStatus.sortPriority < rhs.agent.agentStatus.sortPriority
            }
            if lhs.machine.name != rhs.machine.name {
                return lhs.machine.name.localizedCaseInsensitiveCompare(rhs.machine.name) == .orderedAscending
            }
            return lhs.agent.displayName.localizedCaseInsensitiveCompare(rhs.agent.displayName) == .orderedAscending
        }

        cachedStableOrderedAgents = stable
        cachedAggregatedAgents = aggregated
        cachedBlockedAgentCount = blocked
    }

    private func ensureAgentCachesFresh() {
        let currentIDs = machineStore.machines.map(\.id)
        if currentIDs != cachedMachineSignature {
            rebuildAgentCaches()
        }
    }

    /// Unified list of agents across all machines (including cached snapshots for instant cold launch),
    /// sorted with `blocked` first.
    var aggregatedAgents: [AggregatedAgentItem] {
        ensureAgentCachesFresh()
        return cachedAggregatedAgents
    }

    /// Deterministically ordered list of agents (machine order → workspace → paneId) so cards in the
    /// Multitasking Deck and bottom swipe switcher never jump slots as `working ↔ done` fluctuates.
    var stableOrderedAgents: [AggregatedAgentItem] {
        ensureAgentCachesFresh()
        return cachedStableOrderedAgents
    }

    var blockedAgentCount: Int {
        ensureAgentCachesFresh()
        return cachedBlockedAgentCount
    }

    // MARK: - Lifecycle & Fast Refresh

    /// Waits for any in-flight foreground stale-socket verification so session controllers never grab
    /// a half-open dead socket right after app resume and hang for 8s.
    func awaitForegroundRecovery() async {
        await foregroundRecoveryTask?.value
    }

    func activeEdgeClient(for machineID: UUID) -> SondeEdgeClient? {
        guard let edge = edgeClients[machineID], edge.isConnected else { return nil }
        return edge
    }

    func handleSceneBackground() {
        lastBackgroundAt = Date()
        cancelPrefetch()
    }

    func handleSceneActive() async {
        guard !machineStore.machines.isEmpty else { return }
        let awaySeconds = lastBackgroundAt.map { Date().timeIntervalSince($0) } ?? 0
        lastBackgroundAt = nil

        // Gate session controllers behind fast socket verification so nothing hits a dead socket on resume.
        let recovery = Task { [weak self] in
            guard let self else { return }
            if awaySeconds > 4 {
                await self.probeLiveClientsOrInvalidate()
            }
        }
        foregroundRecoveryTask = recovery
        await recovery.value
        if foregroundRecoveryTask == recovery {
            foregroundRecoveryTask = nil
        }

        await refreshAllMachines(probeFirst: true, triggerPrefetch: true, userInitiated: true)
    }

    func refreshAllMachines(
        probeFirst: Bool = false,
        triggerPrefetch: Bool = true,
        userInitiated: Bool = true
    ) async {
        let now = Date()
        if userInitiated {
            edgeUnavailableUntil.removeAll()
            nextAutoRefreshEligibleAt.removeAll()
        }

        let targets = machineStore.machines.filter { machine in
            if refreshingMachineIDs.contains(machine.id) { return false }
            if !userInitiated {
                // Edge-connected machines receive live pushed snapshots via WebSocket — skip polling them!
                if let edge = edgeClients[machine.id], edge.isConnected { return false }
                if let eligibleAt = nextAutoRefreshEligibleAt[machine.id], now < eligibleAt { return false }
            }
            return true
        }
        guard !targets.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for machine in targets {
                group.addTask {
                    await self.refreshMachine(
                        machine,
                        allowRetryOnStaleSocket: probeFirst,
                        triggerMachinePrefetch: triggerPrefetch,
                        forceEdgeProbe: userInitiated,
                        userInitiated: userInitiated
                    )
                }
            }
        }
    }

    // MARK: - Sonde Edge Transport (TLS 1.3 + WebSocket Push + Happy Eyeballs)

    /// Attempts to connect or reuse a persistent `SondeEdgeClient` for `machine` (racing `lanHost` vs `host`).
    /// Returns `nil` quietly when Edge is disabled, machine uses password auth, or `sonded` is not running on the host.
    func ensureEdgeClient(for machine: MachineProfile, forceProbe: Bool = false) async -> SondeEdgeClient? {
        guard machine.isEdgeEnabled else { return nil }
        if let existing = edgeClients[machine.id], existing.isConnected {
            return existing
        }
        guard case .generatedKey(let keyID) = machine.authMethod,
              let privateKey = try? keyStore.loadPrivateKey(id: keyID) else {
            return nil
        }
        if !forceProbe, let blockedUntil = edgeUnavailableUntil[machine.id], Date() < blockedUntil {
            return nil
        }
        if let inFlight = edgeConnectingTasks[machine.id] {
            return await inFlight.value
        }

        let machineID = machine.id
        let candidates = machine.candidateHosts
        let port = machine.edgePort

        let task = Task<SondeEdgeClient?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let endpoint = try await SondeEdgeClient.raceEndpoints(
                    machineID: machineID,
                    hosts: candidates,
                    port: port,
                    timeoutSeconds: 2.8
                )
                let edge = SondeEdgeClient(machineID: machineID, endpoint: endpoint, privateKey: privateKey)
                let hello = try await edge.connect()
                await MainActor.run {
                    self.installConnectedEdgeClient(edge, for: machine, initialPush: hello)
                }
                return edge
            } catch let mismatch as KnownHostMismatchError {
                await MainActor.run {
                    var state = self.runtime(for: machineID)
                    state.connectionState = .failed(SSHErrorFormatter.userMessage(for: mismatch))
                    self.runtimeByMachine[machineID] = state
                }
                return nil
            } catch {
                await MainActor.run {
                    self.edgeUnavailableUntil[machineID] = Date().addingTimeInterval(90)
                }
                return nil
            }
        }
        edgeConnectingTasks[machineID] = task
        let result = await task.value
        if edgeConnectingTasks[machineID] == task {
            edgeConnectingTasks.removeValue(forKey: machineID)
        }
        return result
    }

    private func installConnectedEdgeClient(
        _ edge: SondeEdgeClient,
        for machine: MachineProfile,
        initialPush: SondeEdgeSnapshotPush
    ) {
        let machineID = machine.id
        if let old = edgeClients.removeValue(forKey: machineID), old !== edge {
            old.close()
        }
        edgeUnavailableUntil.removeValue(forKey: machineID)
        consecutiveFailuresByMachine[machineID] = 0
        nextAutoRefreshEligibleAt.removeValue(forKey: machineID)
        edgeClients[machineID] = edge

        let edgeID = ObjectIdentifier(edge)
        edge.setCallbacks(
            onSnapshot: { [weak self] push in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.edgeClients[machineID].map(ObjectIdentifier.init) == edgeID,
                          let currentMachine = self.machineStore.machines.first(where: { $0.id == machineID }) else { return }
                    self.applyEdgeSnapshotPush(push, for: currentMachine, endpoint: edge.endpoint)
                }
            },
            onV2SessionChanged: { [weak self] updated in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.edgeClients[machineID].map(ObjectIdentifier.init) == edgeID else { return }
                    self.upsertV2Session(updated, for: machineID)
                }
            },
            onDisconnect: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard self.edgeClients[machineID].map(ObjectIdentifier.init) == edgeID else { return }
                    self.edgeClients.removeValue(forKey: machineID)
                    await self.closeEdgeTunnels(for: machineID)
                    var rt = self.runtime(for: machineID)
                    if rt.activeTransport.isEdge {
                        rt.activeTransport = .none
                        if rt.connectionState.isConnected {
                            rt.connectionState = .disconnected
                            rt.isStaleCache = rt.snapshot != nil
                        }
                        self.runtimeByMachine[machineID] = rt
                    }
                }
            }
        )

        applyEdgeSnapshotPush(initialPush, for: machine, endpoint: edge.endpoint)
        if initialPush.supportsSessionsV2 {
            Task { [weak self] in
                await self?.refreshV2Sessions(for: machine)
            }
        }
    }

    private func applyEdgeSnapshotPush(
        _ push: SondeEdgeSnapshotPush,
        for machine: MachineProfile,
        endpoint: SondeEdgeEndpoint
    ) {
        var state = runtime(for: machine.id)
        let previousSnapshot = state.snapshot
        let wasLiveBefore = !state.isStaleCache && previousSnapshot != nil

        if push.protocolVersion > 1 {
            state.edgeProtocolVersion = push.protocolVersion
        }
        if !push.capabilities.isEmpty {
            state.edgeCapabilities = push.capabilities
        }
        if !push.providers.isEmpty {
            state.edgeProviders = push.providers
        }
        if let home = push.homeDir, !home.isEmpty {
            state.remoteHomeDir = home
        }
        if let bin = push.herdrBin, !bin.isEmpty {
            state.resolvedHerdrPath = bin
        }
        state.activeTransport = .edge(host: endpoint.host, rttMs: endpoint.rttMs, isLAN: endpoint.isLAN)
        if push.herdrAvailable, let snap = push.snapshot {
            state.snapshot = snap
            state.connectionState = .connected(herdrAvailable: true)
            state.isStaleCache = false
        } else {
            state.snapshot = nil
            state.connectionState = .connected(herdrAvailable: false)
            state.isStaleCache = false
        }
        state.lastUpdated = Date()
        runtimeByMachine[machine.id] = state
        scheduleSaveCachedSnapshots()

        if wasLiveBefore, let previousSnapshot, let newSnapshot = push.snapshot {
            emitStatusTransitions(machine: machine, previous: previousSnapshot, current: newSnapshot)
        }

        // Hydrate Home SpaceDeck card summaries straight from Edge pushed previews (zero SSH exec!).
        if !push.previews.isEmpty, let snap = push.snapshot {
            let previews = push.previews
            let agentsByPane = Dictionary(snap.agents.map { ($0.paneId, $0) }, uniquingKeysWith: { a, _ in a })
            let machineID = machine.id
            Task.detached(priority: .utility) {
                let now = Date()
                var summaries: [(SessionCacheKey, SessionPreviewSummary)] = []
                for (paneId, text) in previews {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let agent = agentsByPane[paneId]
                    let summary = SessionPreviewSummary.extract(
                        from: ReaderFormatter.format(text),
                        capturedAt: now,
                        stateSeq: agent?.stateChangeSeq,
                        sessionIdentity: agent?.sessionIdentity
                    )
                    summaries.append((SessionCacheKey(machineID: machineID, paneID: paneId), summary))
                }
                await MainActor.run {
                    let cache = SondeCaches.shared.sessions
                    for (key, summary) in summaries where cache.activeKey != key {
                        cache.storeSummary(summary, for: key)
                    }
                }
            }
        }
    }

    // MARK: - Native `sonded` v2 Sessions API

    func refreshV2Sessions(for machine: MachineProfile, limit: Int = 40) async {
        guard let edge = activeEdgeClient(for: machine.id), edge.supportsSessionsV2 else { return }
        do {
            let (providers, sessions) = try await edge.listV2Sessions(limit: limit)
            var rt = runtime(for: machine.id)
            if !providers.isEmpty {
                rt.edgeProviders = providers
            }
            rt.v2Sessions = sessions
            rt.lastUpdated = Date()
            runtimeByMachine[machine.id] = rt
        } catch {
            #if DEBUG
            print("[SondeEdge] listV2Sessions failed on \(machine.name): \(error)")
            #endif
        }
    }

    func upsertV2Session(_ updated: EdgeSessionSummary, for machineID: UUID) {
        var rt = runtime(for: machineID)
        if let idx = rt.v2Sessions.firstIndex(where: { $0.id == updated.id }) {
            rt.v2Sessions[idx] = updated
        } else {
            rt.v2Sessions.insert(updated, at: 0)
        }
        rt.lastUpdated = Date()
        runtimeByMachine[machineID] = rt
    }

    func createV2Session(
        provider: String,
        cwd: String,
        model: String? = nil,
        mode: String? = nil,
        skipPermissions: Bool = false,
        initialPrompt: String? = nil,
        on machine: MachineProfile
    ) async throws -> EdgeSessionDetail {
        let edge: SondeEdgeClient
        if let active = activeEdgeClient(for: machine.id) {
            edge = active
        } else if let connected = await ensureEdgeClient(for: machine, forceProbe: true) {
            edge = connected
        } else {
            throw SondeEdgeError.unreachable
        }
        guard edge.supportsSessionsV2 else {
            throw SondeEdgeError.rpcFailed("主机 sonded 尚未升级到 v2（不支持原生会话）")
        }
        let detail = try await edge.createV2Session(
            provider: provider,
            cwd: cwd,
            model: model,
            mode: mode,
            skipPermissions: skipPermissions
        )
        upsertV2Session(detail.summary, for: machine.id)
        if let prompt = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            try await edge.sendV2Prompt(sessionId: detail.summary.id, cwd: detail.summary.cwd ?? cwd, text: prompt)
        }
        return detail
    }

    func respondV2Approval(
        sessionId: String,
        approvalId: String,
        optionId: String,
        on machine: MachineProfile
    ) async throws {
        guard let edge = activeEdgeClient(for: machine.id) else {
            throw SondeEdgeError.disconnected
        }
        try await edge.respondV2Approval(sessionId: sessionId, approvalId: approvalId, optionId: optionId)
    }

    private func closeEdgeTunnels(for machineID: UUID) async {
        let prefix = "\(machineID.uuidString):"
        let keys = edgeTunnels.keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            if let t = edgeTunnels.removeValue(forKey: key) {
                await t.close()
            }
        }
    }

    func invalidateEdgeClient(machineID: UUID, ifMatching expectedID: ObjectIdentifier? = nil) async {
        if let expectedID {
            guard let current = edgeClients[machineID], ObjectIdentifier(current) == expectedID else { return }
        }
        edgeConnectingTasks.removeValue(forKey: machineID)?.cancel()
        if let edge = edgeClients.removeValue(forKey: machineID) {
            edge.close()
        }
        await closeEdgeTunnels(for: machineID)
        var rt = runtime(for: machineID)
        if rt.activeTransport.isEdge {
            rt.activeTransport = .none
            if rt.connectionState.isConnected {
                rt.connectionState = .disconnected
                rt.isStaleCache = rt.snapshot != nil
            }
            runtimeByMachine[machineID] = rt
        }
    }

    // MARK: - Per-Machine Independent Prefetch & Batch Summary Peek

    /// Independent per-machine prefetch pipeline: online machines warm summaries and recent panes
    /// immediately as soon as their snapshot returns, never blocked by offline hosts timing out.
    private func schedulePrefetch(for machine: MachineProfile) {
        let caches = SondeCaches.shared
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let machineAgents = aggregatedAgents.filter { $0.machine.id == machine.id && !$0.isNativeV2 }
        guard !machineAgents.isEmpty else { return }
        guard runtime(for: machine.id).connectionState == .connected(herdrAvailable: true) else { return }

        prefetchTasksByMachine[machine.id]?.cancel()
        let picks = Self.prefetchCandidates(agents: machineAgents, recents: caches.sessions.recentKeys, limit: 3)
        let pickedIDs = Set(picks.map(\.id))
        let summaryPeeks = Array(machineAgents.filter { !pickedIDs.contains($0.id) }.prefix(8))

        prefetchTasksByMachine[machine.id] = Task { [weak self] in
            await caches.sessions.warmSummaries(
                for: machineAgents.map { ($0.cacheKey, $0.agent.sessionIdentity) }
            )
            guard !lowPower, !Task.isCancelled, let self else { return }

            // 1. Batch-peek visible screens for all remaining cards on this machine in ONE SSH exec.
            if caches.sessions.activeKey?.machineID != machine.id, !summaryPeeks.isEmpty {
                await self.batchPeekSummaries(summaryPeeks, on: machine, into: caches.sessions)
            }

            // 2. Full prefetch for top blocked / recently visited panes (skip if user is active on this machine).
            for item in picks {
                guard !Task.isCancelled else { return }
                if caches.sessions.activeKey?.machineID == machine.id { continue }
                await self.prefetch(item, into: caches.sessions)
            }
        }
    }

    /// Reads visible screens for multiple panes on the same host in a single SSH exec round-trip.
    private func batchPeekSummaries(
        _ items: [AggregatedAgentItem],
        on machine: MachineProfile,
        into cache: SessionContentCache
    ) async {
        var needed: [AggregatedAgentItem] = []
        for item in items {
            let key = item.cacheKey
            if cache.activeKey == key { continue }
            let identity = item.agent.sessionIdentity
            let existing = cache.summaries[key]
            let sameIdentity = existing?.sessionIdentity == nil || identity == nil || existing?.sessionIdentity == identity
            if let existing, sameIdentity {
                if let seq = item.agent.stateChangeSeq, existing.stateSeq == seq,
                   existing.topicPrompt != nil,
                   item.agent.agentStatus == .idle || item.agent.agentStatus == .done {
                    continue
                }
                if item.agent.stateChangeSeq == nil && existing.topicPrompt != nil && Date().timeIntervalSince(existing.capturedAt) < 20 {
                    continue
                }
            }
            needed.append(item)
        }
        guard !needed.isEmpty, !Task.isCancelled else { return }

        let herdr = effectiveHerdrPrefix(for: machine)
        let cmd = Self.batchVisibleReadCommand(herdr: herdr, paneIds: needed.map(\.agent.paneId))
        guard let buf = try? await withSSHRetry(machine: machine, operation: { ssh in
            try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 6.5, maxResponseSize: 1024 * 1024)
        }) else {
            return
        }
        guard !Task.isCancelled else { return }

        let rawByPane = Self.parseBatchVisibleOutput(String(buffer: buf))
        let itemsToParse: [(AggregatedAgentItem, String)] = needed.compactMap { item in
            guard let text = rawByPane[item.agent.paneId],
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (item, text)
        }
        guard !itemsToParse.isEmpty else { return }

        let extracted: [(SessionCacheKey, SessionPreviewSummary)] = await Task.detached(priority: .utility) {
            let now = Date()
            return itemsToParse.map { item, text in
                let summary = SessionPreviewSummary.extract(
                    from: ReaderFormatter.format(text),
                    capturedAt: now,
                    stateSeq: item.agent.stateChangeSeq,
                    sessionIdentity: item.agent.sessionIdentity
                )
                return (item.cacheKey, summary)
            }
        }.value

        guard !Task.isCancelled else { return }
        for (key, summary) in extracted where cache.activeKey != key {
            cache.storeSummary(summary, for: key)
        }
    }

    nonisolated static func batchVisibleReadCommand(herdr: String, paneIds: [String]) -> String {
        paneIds.map { paneId in
            let q = ShellEscaping.quote(paneId)
            return "printf '\(batchPaneStartPrefix)%s\\n' \(q); (\(herdr) pane read \(q) --source visible --format text) 2>/dev/null || true; printf '\\n\(batchPaneEndMarker)\\n'"
        }.joined(separator: "; ")
    }

    nonisolated static func parseBatchVisibleOutput(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var currentPane: String?
        var buffer: [String] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix(batchPaneStartPrefix) {
                currentPane = String(line.dropFirst(batchPaneStartPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                buffer.removeAll(keepingCapacity: true)
            } else if line == batchPaneEndMarker {
                if let pane = currentPane {
                    result[pane] = buffer.joined(separator: "\n")
                }
                currentPane = nil
                buffer.removeAll(keepingCapacity: true)
            } else if currentPane != nil {
                buffer.append(line)
            }
        }
        return result
    }

    nonisolated static func prefetchCandidates(
        agents: [AggregatedAgentItem], recents: [SessionCacheKey], limit: Int = 3
    ) -> [AggregatedAgentItem] {
        let byKey = Dictionary(agents.map { (SessionCacheKey(machineID: $0.machine.id, paneID: $0.agent.paneId), $0) }, uniquingKeysWith: { a, _ in a })
        let blocked = agents.filter { $0.agent.agentStatus == .blocked }
        var seen = Set<String>()
        return Array((blocked + recents.compactMap { byKey[$0] }).filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    private func prefetch(_ item: AggregatedAgentItem, into cache: SessionContentCache) async {
        let key = SessionCacheKey(machineID: item.machine.id, paneID: item.agent.paneId)
        let identity = item.agent.sessionIdentity
        guard cache.activeKey != key else { return }
        let existing = await cache.load(key, identity: identity)
        let window = max(320, existing?.record.lineWindow ?? 0)
        // Nothing has happened in this pane since we last read it.
        if let record = existing?.record, let seq = item.agent.stateChangeSeq, record.stateSeq == seq,
           item.agent.agentStatus == .idle || item.agent.agentStatus == .done { return }
        guard !Task.isCancelled,
              case .content(let text, let checksum)? = try? await readPaneOutput(
                paneId: item.agent.paneId, on: item.machine, lines: window, ifChangedFrom: existing?.record.checksum
              ) else { return }
        let previous = existing?.record.rawText ?? ""
        let previousBlocks = existing?.blocks
        let isWorking = item.agent.agentStatus == .working
        let stateSeq = item.agent.stateChangeSeq
        let (merged, stable, summary) = await Task.detached(priority: .utility) {
            let merged = TranscriptStitcher.merge(previous: previous, next: text, isWorking: isWorking, maxLines: max(700, window))
            let formatted = ReaderFormatter.format(merged)
            let stable = previousBlocks.map { ReaderStreamReconciler.reconcile(previous: $0, next: formatted).blocks } ?? formatted
            let summary = SessionPreviewSummary.extract(from: stable, capturedAt: Date(), stateSeq: stateSeq, sessionIdentity: identity)
            return (merged, stable, summary)
        }.value
        guard !Task.isCancelled, cache.activeKey != key else { return }
        cache.store(
            CachedSessionRecord(
                identity: identity, rawText: merged, checksum: checksum, lineWindow: window,
                stateSeq: stateSeq, capturedAt: Date()
            ),
            blocks: stable,
            precomputedSummary: summary,
            for: key
        )
    }

    func cancelPrefetch() {
        for (_, task) in prefetchTasksByMachine {
            task.cancel()
        }
        prefetchTasksByMachine.removeAll()
    }

    private func closeTunnels(for machineID: UUID) async {
        let prefix = "\(machineID.uuidString):"
        let matchingKeys = tunnels.keys.filter { $0.hasPrefix(prefix) }
        for key in matchingKeys {
            if let tunnel = tunnels.removeValue(forKey: key) {
                await tunnel.close()
            }
        }
    }

    private func closeSFTP(for machineID: UUID) async {
        sftpOpeningTasks.removeValue(forKey: machineID)?.cancel()
        if let sftp = sftpClients.removeValue(forKey: machineID) {
            try? await sftp.raw.close()
        }
    }

    /// Drops the live SSH socket, pooled SFTP client, and orphaned tunnels for a machine without wiping cached snapshots.
    /// When `expectedClientID` is supplied, skips invalidation if another task already replaced the socket with a newer healthy one.
    func invalidateClient(machineID: UUID, ifMatching expectedClientID: ObjectIdentifier? = nil) async {
        if let expectedClientID {
            guard let current = clients[machineID], ObjectIdentifier(current) == expectedClientID else {
                return
            }
        }
        connectingTasks.removeValue(forKey: machineID)?.cancel()
        await closeSFTP(for: machineID)
        if let boxed = clients.removeValue(forKey: machineID) {
            let prefix = "\(ObjectIdentifier(boxed)):"
            ensuredUploadDirs = ensuredUploadDirs.filter { !$0.hasPrefix(prefix) }
            try? await boxed.raw.close()
        }
        await closeTunnels(for: machineID)
    }

    func invalidateAllClients() async {
        let ids = Set(clients.keys)
            .union(connectingTasks.keys)
            .union(sftpClients.keys)
            .union(edgeClients.keys)
            .union(edgeConnectingTasks.keys)
        for id in ids {
            await invalidateEdgeClient(machineID: id)
            await invalidateClient(machineID: id)
        }
    }

    func disconnect(machineID: UUID, removeRuntime: Bool = false) async {
        prefetchTasksByMachine.removeValue(forKey: machineID)?.cancel()
        await invalidateEdgeClient(machineID: machineID)
        await invalidateClient(machineID: machineID)
        edgeUnavailableUntil.removeValue(forKey: machineID)
        consecutiveFailuresByMachine.removeValue(forKey: machineID)
        nextAutoRefreshEligibleAt.removeValue(forKey: machineID)
        if removeRuntime {
            runtimeByMachine.removeValue(forKey: machineID)
            saveCachedSnapshots()
        } else {
            var state = runtime(for: machineID)
            state.connectionState = .disconnected
            state.activeTransport = .none
            runtimeByMachine[machineID] = state
        }
    }

    func client(for machine: MachineProfile) async throws -> SendableSSHClient {
        if let existing = clients[machine.id], existing.isConnected {
            return existing
        }
        if let inFlight = connectingTasks[machine.id] {
            return try await inFlight.value
        }

        if let stale = clients.removeValue(forKey: machine.id) {
            await closeSFTP(for: machine.id)
            try? await stale.raw.close()
            await closeTunnels(for: machine.id)
        }

        let credential = try resolveCredential(for: machine)
        let host = machine.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = machine.port
        let machineID = machine.id

        let connectTask = Task<SendableSSHClient, Error> {
            var settings = SSHClientSettings(
                host: host,
                port: port,
                authenticationMethod: { credential.makeAuthMethod() },
                hostKeyValidator: .custom(TOFUHostKeyValidator(host: host, port: port))
            )
            settings.connectTimeout = .seconds(8)
            let rawClient = try await SSHClient.connect(to: settings)
            return SendableSSHClient(rawClient)
        }
        connectingTasks[machineID] = connectTask

        do {
            let boxed = try await connectTask.value
            // Guard against cancellation/invalidation race: if this connectTask was superseded or
            // cancelled while NIO was finishing its handshake, close the orphaned socket instead of
            // writing it back into the live pool.
            guard connectingTasks[machineID] == connectTask, !Task.isCancelled else {
                if connectingTasks[machineID] == connectTask {
                    connectingTasks.removeValue(forKey: machineID)
                }
                try? await boxed.raw.close()
                throw CancellationError()
            }
            connectingTasks.removeValue(forKey: machineID)

            if let replaced = clients.removeValue(forKey: machineID),
               ObjectIdentifier(replaced) != ObjectIdentifier(boxed) {
                await closeSFTP(for: machineID)
                try? await replaced.raw.close()
            }
            let clientObjectID = ObjectIdentifier(boxed)
            boxed.raw.onDisconnect { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.clients[machineID].map(ObjectIdentifier.init) == clientObjectID {
                        self.clients.removeValue(forKey: machineID)
                        await self.closeSFTP(for: machineID)
                        await self.closeTunnels(for: machineID)
                        var rt = self.runtime(for: machineID)
                        if rt.connectionState.isConnected {
                            rt.connectionState = .disconnected
                            rt.isStaleCache = rt.snapshot != nil
                            self.runtimeByMachine[machineID] = rt
                        }
                    }
                }
            }
            clients[machineID] = boxed
            return boxed
        } catch {
            if connectingTasks[machineID] == connectTask {
                connectingTasks.removeValue(forKey: machineID)
            }
            throw error
        }
    }

    /// Executes an SSH operation with automatic one-shot transparent recovery when an existing pooled socket
    /// turns out to be half-open/stale (e.g. after iOS background suspension or Tailscale network handoff).
    func withSSHRetry<T: Sendable>(
        machine: MachineProfile,
        operation: (SendableSSHClient) async throws -> T
    ) async throws -> T {
        let hadExistingClient = clients[machine.id]?.isConnected == true
        let ssh = try await client(for: machine)
        let clientID = ObjectIdentifier(ssh)
        do {
            return try await operation(ssh)
        } catch {
            if SSHErrorFormatter.isCancellation(error) {
                throw error
            }
            guard hadExistingClient && SSHErrorFormatter.isRetriableTransportError(error) else {
                throw error
            }
            await invalidateClient(machineID: machine.id, ifMatching: clientID)
            let fresh = try await client(for: machine)
            return try await operation(fresh)
        }
    }

    /// Reuses one long-lived `SFTPClient` per machine over the pooled SSH connection so repeated stat/download/upload/list
    /// calls skip redundant SFTP subsystem handshakes.
    func withPooledSFTP<T: Sendable>(
        machine: MachineProfile,
        operation: @Sendable (SendableSFTPClient) async throws -> T
    ) async throws -> T {
        let hadExisting = clients[machine.id]?.isConnected == true
        let ssh = try await client(for: machine)
        let clientID = ObjectIdentifier(ssh)
        do {
            let sftp = try await pooledSFTPClient(for: machine.id, over: ssh)
            return try await operation(sftp)
        } catch {
            if SSHErrorFormatter.isCancellation(error) {
                throw error
            }
            await closeSFTP(for: machine.id)
            guard hadExisting && SSHErrorFormatter.isRetriableTransportError(error) else {
                throw error
            }
            await invalidateClient(machineID: machine.id, ifMatching: clientID)
            let freshSSH = try await client(for: machine)
            let freshSFTP = try await pooledSFTPClient(for: machine.id, over: freshSSH)
            return try await operation(freshSFTP)
        }
    }

    private func pooledSFTPClient(for machineID: UUID, over ssh: SendableSSHClient) async throws -> SendableSFTPClient {
        let parentID = ObjectIdentifier(ssh)
        if let existing = sftpClients[machineID], existing.isActive, existing.parentClientID == parentID {
            return existing
        }
        if let opening = sftpOpeningTasks[machineID] {
            let opened = try await opening.value
            if opened.isActive, opened.parentClientID == parentID {
                return opened
            }
        }
        if let stale = sftpClients.removeValue(forKey: machineID) {
            try? await stale.raw.close()
        }
        let openTask = Task<SendableSFTPClient, Error> {
            let raw = try await ssh.raw.openSFTP()
            return SendableSFTPClient(raw, parentClientID: parentID)
        }
        sftpOpeningTasks[machineID] = openTask
        do {
            let sftp = try await openTask.value
            if sftpOpeningTasks[machineID] == openTask {
                sftpOpeningTasks.removeValue(forKey: machineID)
            }
            guard clients[machineID].map(ObjectIdentifier.init) == parentID, !Task.isCancelled else {
                try? await sftp.raw.close()
                throw CancellationError()
            }
            sftpClients[machineID] = sftp
            return sftp
        } catch {
            if sftpOpeningTasks[machineID] == openTask {
                sftpOpeningTasks.removeValue(forKey: machineID)
            }
            throw error
        }
    }

    func ensureRemoteUploadDirectory(_ directory: String, on machine: MachineProfile) async throws {
        let ssh = try await client(for: machine)
        let cacheKey = "\(ObjectIdentifier(ssh)):\(directory)"
        if ensuredUploadDirs.contains(cacheKey) { return }
        _ = try? await Self.executeWithTimeout(
            client: ssh,
            command: "mkdir -p \(ShellEscaping.quote(directory))",
            timeoutSeconds: 5,
            maxResponseSize: 4096
        )
        ensuredUploadDirs.insert(cacheKey)
    }

    /// Returns the cached resolved absolute `herdr` binary path when known, avoiding repeated `command -v` shells.
    func effectiveHerdrPrefix(for machine: MachineProfile) -> String {
        let custom = machine.herdrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return ShellEscaping.quote(custom)
        }
        if let cached = runtime(for: machine.id).resolvedHerdrPath, !cached.isEmpty {
            return ShellEscaping.quote(cached)
        }
        return machine.herdrCommandPrefix
    }

    func probeOrReconnect(machine: MachineProfile) async {
        edgeUnavailableUntil.removeValue(forKey: machine.id)
        nextAutoRefreshEligibleAt.removeValue(forKey: machine.id)
        await refreshMachine(machine, allowRetryOnStaleSocket: true, forceEdgeProbe: true)
    }

    /// Refreshes a single machine: tries Sonde Edge (TLS 1.3 + WebSocket push + Happy Eyeballs) first,
    /// and seamlessly falls back to combined `$HOME` + `herdr api snapshot` over SSH when Edge is unavailable.
    func refreshMachine(
        _ machine: MachineProfile,
        allowRetryOnStaleSocket: Bool = true,
        triggerMachinePrefetch: Bool = true,
        forceEdgeProbe: Bool = false,
        userInitiated: Bool = true
    ) async {
        guard !refreshingMachineIDs.contains(machine.id) else { return }
        refreshingMachineIDs.insert(machine.id)
        if userInitiated {
            userInitiatedRefreshingIDs.insert(machine.id)
        }
        defer {
            refreshingMachineIDs.remove(machine.id)
            userInitiatedRefreshingIDs.remove(machine.id)
        }

        var state = runtime(for: machine.id)
        let previousSnapshot = state.snapshot
        let wasLiveBefore = !state.isStaleCache && previousSnapshot != nil
        if !state.connectionState.isConnected {
            state.connectionState = .connecting
            runtimeByMachine[machine.id] = state
        }

        // 1. Prefer Sonde Edge Agent (0-poll push, TLS 1.3 resumption, LAN/WireGuard vs Tailscale racing).
        if let existingEdge = edgeClients[machine.id], existingEdge.isConnected {
            if let push = try? await existingEdge.requestSnapshotRefresh() {
                applyEdgeSnapshotPush(push, for: machine, endpoint: existingEdge.endpoint)
                if existingEdge.supportsSessionsV2 {
                    await refreshV2Sessions(for: machine)
                }
                return
            } else {
                await invalidateEdgeClient(machineID: machine.id)
            }
        }
        if let edge = await ensureEdgeClient(for: machine, forceProbe: forceEdgeProbe), edge.isConnected {
            // `installConnectedEdgeClient` already applied the initial `hello` snapshot + previews.
            return
        }

        // If Edge failed due to TLS TOFU mismatch, surface that immediately rather than silently falling back.
        if case .failed(let msg) = runtime(for: machine.id).connectionState, msg.contains("指纹") {
            return
        }

        // 2. Fallback to peer-to-peer SSH (`Citadel`).
        let existingClient = clients[machine.id]
        let existingClientID = existingClient.map(ObjectIdentifier.init)
        let hadExistingClient = existingClient?.isConnected == true

        do {
            let (homeDir, resolvedHerdr, snapshot) = try await fetchCombinedSnapshot(for: machine)
            consecutiveFailuresByMachine[machine.id] = 0
            nextAutoRefreshEligibleAt.removeValue(forKey: machine.id)
            if let homeDir, !homeDir.isEmpty {
                state.remoteHomeDir = homeDir
            }
            if let resolvedHerdr, !resolvedHerdr.isEmpty {
                state.resolvedHerdrPath = resolvedHerdr
            }
            state.activeTransport = .ssh
            if let snapshot {
                state.snapshot = snapshot
                state.connectionState = .connected(herdrAvailable: true)
                state.isStaleCache = false
            } else {
                state.snapshot = nil
                state.connectionState = .connected(herdrAvailable: false)
                state.isStaleCache = false
            }
            state.lastUpdated = Date()
            runtimeByMachine[machine.id] = state
            scheduleSaveCachedSnapshots()

            if wasLiveBefore, let previousSnapshot, let newSnapshot = snapshot {
                emitStatusTransitions(machine: machine, previous: previousSnapshot, current: newSnapshot)
            }
            if triggerMachinePrefetch, snapshot != nil {
                schedulePrefetch(for: machine)
            }
        } catch {
            if SSHErrorFormatter.isCancellation(error) {
                if case .connecting = state.connectionState {
                    state.connectionState = .disconnected
                    runtimeByMachine[machine.id] = state
                }
                return
            }
            if allowRetryOnStaleSocket && hadExistingClient && SSHErrorFormatter.isRetriableTransportError(error) {
                await invalidateClient(machineID: machine.id, ifMatching: existingClientID)
                refreshingMachineIDs.remove(machine.id)
                await refreshMachine(
                    machine,
                    allowRetryOnStaleSocket: false,
                    triggerMachinePrefetch: triggerMachinePrefetch,
                    forceEdgeProbe: false
                )
                return
            }
            let failures = (consecutiveFailuresByMachine[machine.id] ?? 0) + 1
            consecutiveFailuresByMachine[machine.id] = failures
            let backoffSec: TimeInterval = switch failures {
            case 1: 15
            case 2: 30
            default: 60
            }
            nextAutoRefreshEligibleAt[machine.id] = Date().addingTimeInterval(backoffSec)

            if state.snapshot != nil {
                state.isStaleCache = true
            }
            state.activeTransport = .none
            state.connectionState = .failed(SSHErrorFormatter.userMessage(for: error))
            runtimeByMachine[machine.id] = state
        }
    }

    private func emitStatusTransitions(
        machine: MachineProfile,
        previous: HerdrSessionSnapshot,
        current: HerdrSessionSnapshot
    ) {
        guard let handler = onAgentStatusTransitions else { return }
        let prevMap = Dictionary(previous.agents.map { ($0.paneId, $0.agentStatus) }, uniquingKeysWith: { a, _ in a })
        let wsMap = Dictionary(uniqueKeysWithValues: current.workspaces.map { ($0.workspaceId, $0.label) })
        var transitions: [AgentStatusTransition] = []
        for agent in current.agents {
            let old = prevMap[agent.paneId] ?? .unknown
            let now = agent.agentStatus
            guard old != now else { continue }
            if now == .blocked || (old == .working && now == .done) {
                transitions.append(
                    AgentStatusTransition(
                        machineID: machine.id,
                        machineName: machine.name,
                        paneID: agent.paneId,
                        agentName: agent.displayName,
                        workspaceLabel: wsMap[agent.workspaceId] ?? agent.workspaceId,
                        from: old,
                        to: now,
                        message: agent.message
                    )
                )
            }
        }
        if !transitions.isEmpty {
            handler(transitions)
        }
    }

    nonisolated static func combinedSnapshotCommand(for machine: MachineProfile) -> String {
        "printf '\(Self.homeMarker)%s\\n' \"$HOME\"; \(machine.herdrResolveAssignment); printf '\(Self.herdrMarker)%s\\n' \"$HERDR\"; [ -n \"$HERDR\" ] && (\"$HERDR\" api snapshot) 2>/dev/null || true"
    }

    private func fetchCombinedSnapshot(for machine: MachineProfile) async throws -> (homeDir: String?, resolvedHerdr: String?, snapshot: HerdrSessionSnapshot?) {
        let ssh = try await client(for: machine)
        let cmd = Self.combinedSnapshotCommand(for: machine)
        let output = try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 8, maxResponseSize: 4 * 1024 * 1024)
        let text = String(buffer: output)
        return Self.parseCombinedSnapshotWithHerdr(text)
    }

    nonisolated static func parseCombinedSnapshotOutput(_ raw: String) -> (homeDir: String?, snapshot: HerdrSessionSnapshot?) {
        let parsed = parseCombinedSnapshotWithHerdr(raw)
        return (parsed.homeDir, parsed.snapshot)
    }

    nonisolated static func parseCombinedSnapshotWithHerdr(_ raw: String) -> (homeDir: String?, resolvedHerdr: String?, snapshot: HerdrSessionSnapshot?) {
        var homeDir: String?
        var resolvedHerdr: String?
        var remaining = raw[...]

        func takePrefixedLine(_ prefix: String) -> String? {
            guard remaining.hasPrefix(prefix) else { return nil }
            if let newlineIdx = remaining.firstIndex(of: "\n") {
                let firstLine = remaining[..<newlineIdx]
                remaining = remaining[remaining.index(after: newlineIdx)...]
                return String(firstLine.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let val = String(remaining.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                remaining = ""
                return val
            }
        }

        homeDir = takePrefixedLine(homeMarker)
        if let herdrLine = takePrefixedLine(herdrMarker), !herdrLine.isEmpty, herdrLine.hasPrefix("/") {
            resolvedHerdr = herdrLine
        }

        let trimmed = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let snapshot = try? HerdrSessionSnapshot.decode(from: data) else {
            return (homeDir, resolvedHerdr, nil)
        }
        return (homeDir, resolvedHerdr, snapshot)
    }

    // MARK: - Herdr Control Commands

    enum PaneRead: Sendable, Equatable {
        /// Remote text matches the checksum the caller already holds; nothing was transferred.
        case unchanged
        case content(String, checksum: String?)
    }

    /// Conditional read. The host first hashes only the visible screen and answers with a short marker when it
    /// has not changed. That also matters on the host: a deep read of an idle fullscreen agent makes herdr scroll
    /// through the app's own history (about 1 s per 320 lines), which must not happen on every idle poll.
    func readPaneOutput(
        paneId: String, on machine: MachineProfile, lines: Int = 260, ifChangedFrom checksum: String? = nil
    ) async throws -> PaneRead {
        let command = Self.conditionalReadCommand(
            herdr: effectiveHerdrPrefix(for: machine), paneId: paneId, lines: lines, checksum: checksum
        )
        let timeout = lines > 700 ? 12.0 : 8.0
        let buf = try await withSSHRetry(machine: machine) { ssh in
            try await Self.executeWithTimeout(client: ssh, command: command, timeoutSeconds: timeout, maxResponseSize: 2 * 1024 * 1024)
        }
        return Self.parseConditionalRead(String(buffer: buf))
    }

    /// Reads only the currently visible screen without scrolling fullscreen app history.
    func readPaneVisibleText(paneId: String, on machine: MachineProfile) async throws -> String {
        let cmd = "\(effectiveHerdrPrefix(for: machine)) pane read \(ShellEscaping.quote(paneId)) --source visible --format text"
        let buf = try await withSSHRetry(machine: machine) { ssh in
            try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 4.5, maxResponseSize: 256 * 1024)
        }
        return String(buffer: buf)
    }

    /// Runs an arbitrary short read-only/utility shell command on a machine (e.g. git status/diff).
    func runRemoteCommand(
        _ command: String,
        on machine: MachineProfile,
        timeoutSeconds: Double = 8,
        maxResponseSize: Int = 2 * 1024 * 1024
    ) async throws -> String {
        if let edge = activeEdgeClient(for: machine.id) {
            return try await edge.execCommand(command, timeoutSeconds: timeoutSeconds)
        }
        let buf = try await withSSHRetry(machine: machine) { ssh in
            try await Self.executeWithTimeout(
                client: ssh,
                command: command,
                timeoutSeconds: timeoutSeconds,
                maxResponseSize: maxResponseSize
            )
        }
        return String(buffer: buf)
    }

    /// Lists entries in a remote directory using Edge HTTP/2 when connected, falling back to pooled SFTP.
    func listSFTPDirectory(at path: String, on machine: MachineProfile) async throws -> (resolvedPath: String, entries: [RemoteDirectoryEntry]) {
        if let edge = activeEdgeClient(for: machine.id) {
            return try await edge.listDirectory(path: path, dirsOnly: false)
        }
        let cachedHome = runtime(for: machine.id).remoteHomeDir
        return try await withPooledSFTP(machine: machine) { sftp in
            var target = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if target.isEmpty || target == "~" {
                if let cachedHome {
                    target = cachedHome
                } else {
                    target = try await sftp.raw.getRealPath(atPath: ".")
                }
            } else if target.hasPrefix("~/") {
                let home: String
                if let cachedHome {
                    home = cachedHome
                } else {
                    home = try await sftp.raw.getRealPath(atPath: ".")
                }
                target = home + "/" + target.dropFirst(2)
            }
            let resolved = (try? await sftp.raw.getRealPath(atPath: target)) ?? target
            let listings = try await sftp.raw.listDirectory(atPath: resolved)
            var entries: [RemoteDirectoryEntry] = []
            for batch in listings {
                for comp in batch.components {
                    let name = comp.filename
                    if name == "." || name == ".." { continue }
                    let perms = comp.attributes.permissions ?? 0
                    let isDir = (perms & 0o170000) == 0o040000
                    let full = resolved == "/" ? "/\(name)" : "\(resolved)/\(name)"
                    entries.append(
                        RemoteDirectoryEntry(
                            name: name,
                            fullPath: full,
                            isDirectory: isDir,
                            size: Int64(comp.attributes.size ?? 0),
                            modifiedAt: comp.attributes.accessModificationTime?.modificationTime
                        )
                    )
                }
            }
            entries.sort { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return (resolved, entries)
        }
    }

    private nonisolated static let sameMarker = "SONDE_SAME:"
    private nonisolated static let sumMarker = "SONDE_SUM:"

    /// POSIX sh only (`cksum` is CRC + byte count on macOS and Linux). The trailing dot protects final newlines
    /// from command substitution; a failing herdr keeps its exit status. If the screen changes between probe and
    /// read, the stored probe is the older one, so the next poll reads again.
    nonisolated static func conditionalReadCommand(herdr: String, paneId: String, lines: Int, checksum: String?) -> String {
        let pane = ShellEscaping.quote(paneId)
        let probe = "\(herdr) pane read \(pane) --source visible --format text"
        let read = "\(herdr) pane read \(pane) --source recent-unwrapped --lines \(lines) --format text"
        // Claude's start screen snows above its "/snow to turn off" hint. Hashing the flakes would make every poll a deep read.
        let hint = ShellEscaping.quote(ClaudeScreen.snowHint)
        return "v=$({ \(probe); } && printf .) || exit $?; "
            + "case \"$v\" in *\(hint)*) v=$(printf %s \"${v%%\(hint)*}\" | LC_ALL=C tr -cd '[:alnum:]')${v##*\(hint)};; esac; "
            + "s=$(printf %s \"$v\" | cksum | tr -s ' ' | tr ' ' ':'); "
            + "if [ \"$s\" = \(ShellEscaping.quote(checksum ?? "-")) ]; then printf '\(sameMarker)%s' \"$s\"; "
            + "else o=$({ \(read); } && printf .) || exit $?; printf '\(sumMarker)%s\\n' \"$s\"; printf %s \"${o%.}\"; fi"
    }

    nonisolated static func parseConditionalRead(_ output: String) -> PaneRead {
        if output.hasPrefix(sameMarker) { return .unchanged }
        guard output.hasPrefix(sumMarker), let newline = output.firstIndex(of: "\n") else {
            return .content(output, checksum: nil)
        }
        let sum = output[output.index(output.startIndex, offsetBy: sumMarker.count)..<newline]
        return .content(String(output[output.index(after: newline)...]), checksum: String(sum))
    }

    /// Normalizes line endings and strips stray bracketed-paste escape markers from user text so
    /// pasted content can never break out of a bracketed-paste frame prematurely.
    nonisolated static func normalizedSubmissionText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{001B}[200~", with: "")
            .replacingOccurrences(of: "\u{001B}[201~", with: "")
    }

    /// Builds the remote shell command for submitting text to a Herdr pane or agent.
    ///
    /// - For recognized Herdr agents with `submit == true` (excluding single-line `/slash` commands
    ///   that open interactive autocomplete popups), prefers `herdr agent prompt -- <pane> <text>`,
    ///   which honors the pane's live bracketed-paste mode and sends text + encoded Enter as one
    ///   ordered submission.
    /// - Automatically falls back (only on `agent_not_found`, `agent_not_ready`, `agent_blocked`,
    ///   `unknown_method`, or CLI exit code 2 on older Herdr servers) to `pane send-text --` with
    ///   bracketed paste for multiline/long agent input and a 150ms paste-boundary pause before Enter.
    nonisolated static func sendTextCommand(
        herdr: String,
        paneId: String,
        agentTarget: String?,
        text: String,
        submit: Bool
    ) -> String {
        let normalized = normalizedSubmissionText(text)
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSingleLineSlash = trimmed.hasPrefix("/") && !normalized.contains("\n")
        let quotedPane = ShellEscaping.quote(paneId)

        let isLongOrMultiline = normalized.contains("\n") || normalized.utf8.count > 120
        let wrapBracketedPaste = (agentTarget != nil) && !isSingleLineSlash && isLongOrMultiline
        let rawPayload = wrapBracketedPaste
            ? "\u{001B}[200~\(normalized)\u{001B}[201~"
            : normalized

        var fallbackCmd = "\(herdr) pane send-text \(quotedPane) \(ShellEscaping.quote(rawPayload))"
        if submit {
            // Brief 150ms settle pause lets slash autocomplete popups or TUI paste-burst detectors
            // finish committing the input buffer before Enter arrives.
            let needsSettle = isSingleLineSlash || wrapBracketedPaste || isLongOrMultiline
            let settle = needsSettle ? "sleep 0.15 && " : ""
            fallbackCmd += " && \(settle)\(herdr) pane send-keys \(quotedPane) enter"
        }

        guard let agentTarget, submit, !isSingleLineSlash else {
            return fallbackCmd
        }

        let quotedTarget = ShellEscaping.quote(agentTarget)
        let quotedText = ShellEscaping.quote(normalized)
        return "out=$({ \(herdr) agent prompt \(quotedTarget) \(quotedText); } 2>&1); rc=$?; "
            + "if [ \"$rc\" -eq 0 ]; then exit 0; fi; "
            + "case \"$rc:$out\" in "
            + "2:*|*agent_not_found*|*agent_not_ready*|*agent_blocked*|*unknown_method*|*\"unrecognized subcommand\"*) "
            + "\(fallbackCmd) ;; "
            + "*) printf '%s\\n' \"$out\" >&2; exit \"$rc\" ;; "
            + "esac"
    }

    func sendTextToPane(
        _ text: String,
        paneId: String,
        agentTarget: String? = nil,
        on machine: MachineProfile,
        submit: Bool
    ) async throws {
        if let edge = activeEdgeClient(for: machine.id) {
            try await edge.sendText(paneId: paneId, agentTarget: agentTarget, text: text, submit: submit)
            return
        }
        let finalCmd = Self.sendTextCommand(
            herdr: effectiveHerdrPrefix(for: machine),
            paneId: paneId,
            agentTarget: agentTarget,
            text: text,
            submit: submit
        )
        let timeout: Double = text.utf8.count > 1024 ? 15 : 10
        _ = try await withSSHRetry(machine: machine) { ssh in
            try await Self.executeWithTimeout(client: ssh, command: finalCmd, timeoutSeconds: timeout, maxResponseSize: 64 * 1024)
        }
    }

    func sendKeysToPane(_ keys: [String], paneId: String, on machine: MachineProfile) async throws {
        guard !keys.isEmpty else { return }
        if let edge = activeEdgeClient(for: machine.id) {
            try await edge.sendKeys(paneId: paneId, keys: keys)
            return
        }
        let quotedKeys = keys.map(ShellEscaping.quote).joined(separator: " ")
        let cmd = "\(effectiveHerdrPrefix(for: machine)) pane send-keys \(ShellEscaping.quote(paneId)) \(quotedKeys)"
        _ = try await withSSHRetry(machine: machine) { ssh in
            try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 6, maxResponseSize: 64 * 1024)
        }
    }

    // MARK: - Remote Directory Browsing & Agent Launch

    struct AgentLaunchOutcome: Sendable {
        let target: TerminalSessionTarget
        let needsAttention: Bool
        let message: String?
    }

    func listRemoteDirectories(at path: String, on machine: MachineProfile) async throws -> RemoteDirectoryListing {
        if let edge = activeEdgeClient(for: machine.id) {
            let (resolved, entries) = try await edge.listDirectory(path: path, dirsOnly: true)
            return RemoteDirectoryListing(resolvedPath: resolved, subdirectories: entries.map(\.name))
        }
        let cmd = AgentLaunchCommandBuilder.listDirectoriesCommand(path: path)
        let buf = try await withSSHRetry(machine: machine) { ssh in
            try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 6, maxResponseSize: 256 * 1024)
        }
        return try AgentLaunchCommandBuilder.parseDirectoryListing(String(buffer: buf))
    }

    func launchAgent(
        request: AgentLaunchRequest,
        onProgress: (@MainActor (String) -> Void)? = nil
    ) async throws -> AgentLaunchOutcome {
        let herdr = effectiveHerdrPrefix(for: request.machine)

        // 1. Verify or create target directory and resolve its canonical path (with stale-socket retry).
        onProgress?("正在校验远端目录…")
        let dirCmd = AgentLaunchCommandBuilder.ensureDirectoryCommand(
            path: request.directory,
            createIfMissing: request.createDirectoryIfMissing
        )
        let dirBuf = try await withSSHRetry(machine: request.machine) { ssh in
            try await Self.executeWithTimeout(client: ssh, command: dirCmd, timeoutSeconds: 6, maxResponseSize: 32 * 1024)
        }
        let ssh = try await client(for: request.machine)
        let dirResult = AgentLaunchCommandBuilder.parseWrappedOutput(String(buffer: dirBuf))
        if dirResult.exitCode == 44 || dirResult.body.contains("DIRECTORY_NOT_FOUND") {
            throw SondeSSHError.commandFailed("远端目录不存在：\(request.directory)")
        }
        guard dirResult.exitCode == 0 else {
            let detail = dirResult.body.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SondeSSHError.commandFailed(detail.isEmpty ? "无法访问远端目录：\(request.directory)" : detail)
        }
        let resolvedDir = dirResult.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveCwd = resolvedDir.isEmpty ? request.directory : resolvedDir

        // 2. Create target workspace or tab in Herdr (--no-focus).
        let createdPane: HerdrPane
        let workspaceLabel: String
        let dirBasename = AgentLaunchNameGenerator.directoryBasename(from: effectiveCwd)

        switch request.placement {
        case .newWorkspace:
            onProgress?("正在创建 Herdr 工作区…")
            let cmd = AgentLaunchCommandBuilder.createWorkspaceCommand(
                herdr: herdr,
                cwd: effectiveCwd,
                label: dirBasename
            )
            let buf = try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 10, maxResponseSize: 256 * 1024)
            let wrapped = AgentLaunchCommandBuilder.parseWrappedOutput(String(buffer: buf))
            guard wrapped.exitCode == 0, let data = wrapped.body.data(using: .utf8) else {
                if let rpc = AgentLaunchCommandBuilder.decodeRPCError(from: wrapped.body) {
                    throw SondeSSHError.commandFailed(rpc.message)
                }
                let msg = wrapped.body.trimmingCharacters(in: .whitespacesAndNewlines)
                throw SondeSSHError.commandFailed(msg.isEmpty ? "创建工作区失败，请确认远端 Herdr server 正在运行。" : msg)
            }
            let decoded = try JSONDecoder().decode(HerdrWorkspaceCreatedResponse.self, from: data)
            if let rpc = decoded.error {
                throw SondeSSHError.commandFailed(rpc.message)
            }
            guard let body = decoded.result else {
                throw SondeSSHError.emptyOutput
            }
            createdPane = body.rootPane
            workspaceLabel = body.workspace.label

        case .newTab(let workspaceId, let existingLabel):
            onProgress?("正在工作区中创建标签页…")
            let cmd = AgentLaunchCommandBuilder.createTabCommand(
                herdr: herdr,
                workspaceId: workspaceId,
                cwd: effectiveCwd,
                label: request.kind.rawValue
            )
            let buf = try await Self.executeWithTimeout(client: ssh, command: cmd, timeoutSeconds: 10, maxResponseSize: 256 * 1024)
            let wrapped = AgentLaunchCommandBuilder.parseWrappedOutput(String(buffer: buf))
            guard wrapped.exitCode == 0, let data = wrapped.body.data(using: .utf8) else {
                if let rpc = AgentLaunchCommandBuilder.decodeRPCError(from: wrapped.body) {
                    throw SondeSSHError.commandFailed(rpc.message)
                }
                let msg = wrapped.body.trimmingCharacters(in: .whitespacesAndNewlines)
                throw SondeSSHError.commandFailed(msg.isEmpty ? "创建标签页失败，请确认远端 Herdr server 正在运行。" : msg)
            }
            let decoded = try JSONDecoder().decode(HerdrTabCreatedResponse.self, from: data)
            if let rpc = decoded.error {
                throw SondeSSHError.commandFailed(rpc.message)
            }
            guard let body = decoded.result else {
                throw SondeSSHError.emptyOutput
            }
            createdPane = body.rootPane
            workspaceLabel = existingLabel
        }

        // 3. Give the newly spawned shell PTY a brief moment to reach its prompt, then start the agent.
        onProgress?("正在启动 \(request.kind.displayCode)…")
        try await Task.sleep(for: .milliseconds(400))

        let startCmd = AgentLaunchCommandBuilder.startAgentCommand(
            herdr: herdr,
            name: request.agentName,
            kind: request.kind,
            paneId: createdPane.paneId,
            timeoutMs: 25_000,
            args: request.args
        )

        var startedAgent: HerdrAgent?
        var notReadyMessage: String?

        let maxAttempts = 4
        for attempt in 1...maxAttempts {
            let buf = try await Self.executeWithTimeout(
                client: ssh,
                command: startCmd,
                timeoutSeconds: 35,
                maxResponseSize: 256 * 1024
            )
            let wrapped = AgentLaunchCommandBuilder.parseWrappedOutput(String(buffer: buf))

            if wrapped.exitCode == 0,
               let data = wrapped.body.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(HerdrAgentStartedResponse.self, from: data),
               let agent = decoded.result?.agent {
                startedAgent = agent
                break
            }

            if let rpc = AgentLaunchCommandBuilder.decodeRPCError(from: wrapped.body) {
                let lowerCode = rpc.code.lowercased()
                // Shell still sourcing rc files right after tab/workspace creation -> retry briefly.
                let isTransientShellNotReady = attempt < maxAttempts
                    && (lowerCode.contains("prompt") || lowerCode.contains("busy") || lowerCode.contains("shell"))
                if isTransientShellNotReady {
                    onProgress?("等待终端 Shell 就绪 (\(attempt)/\(maxAttempts))…")
                    try await Task.sleep(for: .milliseconds(650))
                    continue
                }

                // Agent launched and is waiting on a startup prompt (e.g. trust folder / login):
                // open the pane immediately so the user can interact with it in Sonde.
                if lowerCode == "agent_not_ready" || lowerCode == "timeout" {
                    notReadyMessage = rpc.message
                    break
                }

                // Pre-launch rejection (missing binary, invalid flag, name taken): clean up empty pane.
                let cleanupCmd = AgentLaunchCommandBuilder.closePaneCommand(herdr: herdr, paneId: createdPane.paneId)
                _ = try? await Self.executeWithTimeout(client: ssh, command: cleanupCmd, timeoutSeconds: 4, maxResponseSize: 8 * 1024)
                throw SondeSSHError.commandFailed("\(rpc.code): \(rpc.message)")
            }

            let rawError = wrapped.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if attempt < maxAttempts && rawError.lowercased().contains("prompt") {
                try await Task.sleep(for: .milliseconds(650))
                continue
            }
            let cleanupCmd = AgentLaunchCommandBuilder.closePaneCommand(herdr: herdr, paneId: createdPane.paneId)
            _ = try? await Self.executeWithTimeout(client: ssh, command: cleanupCmd, timeoutSeconds: 4, maxResponseSize: 8 * 1024)
            throw SondeSSHError.commandFailed(rawError.isEmpty ? "启动 Agent 失败（退出码 \(wrapped.exitCode)）。" : rawError)
        }

        // 4. Optional initial prompt dispatch when agent started cleanly.
        if let prompt = request.initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prompt.isEmpty,
           notReadyMessage == nil {
            onProgress?("正在派发首条指令…")
            let targetName = startedAgent?.attachTarget ?? request.agentName
            try? await sendTextToPane(
                prompt,
                paneId: createdPane.paneId,
                agentTarget: targetName,
                on: request.machine,
                submit: true
            )
        }

        // 5. Refresh snapshot and resolve the live target to open immediately.
        onProgress?("正在同步会话状态…")
        RecentLaunchDirsStore.record(
            AgentLaunchCommandBuilder.displayPath(effectiveCwd, remoteHome: runtime(for: request.machine.id).remoteHomeDir),
            for: request.machine.id
        )
        RecentLaunchDirsStore.lastKind = request.kind
        await refreshMachine(request.machine, allowRetryOnStaleSocket: false, triggerMachinePrefetch: false)

        let refreshedSnapshot = runtime(for: request.machine.id).snapshot
        let resolvedWorkspaceLabel = refreshedSnapshot?.workspaces
            .first(where: { $0.workspaceId == createdPane.workspaceId })?.label ?? workspaceLabel

        if let liveAgent = refreshedSnapshot?.agents.first(where: { $0.paneId == createdPane.paneId }) ?? startedAgent {
            return AgentLaunchOutcome(
                target: .herdrAgent(
                    machine: request.machine,
                    agent: liveAgent,
                    workspaceLabel: resolvedWorkspaceLabel
                ),
                needsAttention: notReadyMessage != nil,
                message: notReadyMessage
            )
        }

        let livePane = refreshedSnapshot?.panes.first(where: { $0.paneId == createdPane.paneId }) ?? createdPane
        return AgentLaunchOutcome(
            target: .herdrPane(
                machine: request.machine,
                pane: livePane,
                workspaceLabel: resolvedWorkspaceLabel
            ),
            needsAttention: true,
            message: notReadyMessage
        )
    }

    // MARK: - SFTP Media Transfer

    func uploadImage(
        _ data: Data,
        filename: String,
        to machine: MachineProfile
    ) async throws -> String {
        let dir = machine.remoteUploadDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "/tmp/sonde-uploads"
            : machine.remoteUploadDir

        let sanitizedName = filename.replacingOccurrences(of: "/", with: "_")
        let remotePath = dir.hasSuffix("/") ? dir + sanitizedName : dir + "/" + sanitizedName

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sonde-img-\(UUID().uuidString)-\(sanitizedName)")
        try await Task.detached(priority: .userInitiated) {
            try data.write(to: tempURL, options: [.atomic])
        }.value
        defer { try? FileManager.default.removeItem(at: tempURL) }

        if let edge = activeEdgeClient(for: machine.id) {
            return try await edge.uploadFile(localURL: tempURL, directory: dir, filename: sanitizedName, progress: { _ in })
        }

        try await ensureRemoteUploadDirectory(dir, on: machine)
        try await withPooledSFTP(machine: machine) { sftp in
            try await SFTPTransfer.upload(tempURL, to: remotePath, over: sftp.raw, progress: { _ in })
        }
        return remotePath
    }

    // MARK: - Local Port Forwarding Tunnel

    func ensureLocalTunnel(to remotePort: Int, on machine: MachineProfile) async throws -> Int {
        let key = "\(machine.id.uuidString):\(remotePort)"
        if let edge = activeEdgeClient(for: machine.id) {
            if let existingEdgeTunnel = edgeTunnels[key], existingEdgeTunnel.isActive {
                return existingEdgeTunnel.localPort
            }
            if let stale = edgeTunnels.removeValue(forKey: key) {
                await stale.close()
            }
            let tunnel = try await EdgeLocalPortTunnel.start(over: edge, remotePort: remotePort)
            edgeTunnels[key] = tunnel
            return tunnel.localPort
        }
        if let existing = tunnels[key], existing.isActive, clients[machine.id]?.isConnected == true {
            return existing.localPort
        }
        if let stale = tunnels.removeValue(forKey: key) {
            await stale.close()
        }

        let tunnel = try await withSSHRetry(machine: machine) { ssh in
            try await LocalPortForwardTunnel.start(over: ssh.raw, remoteHost: "127.0.0.1", remotePort: remotePort)
        }
        tunnels[key] = tunnel
        return tunnel.localPort
    }

    func closeLocalTunnel(to remotePort: Int, on machine: MachineProfile) async {
        let key = "\(machine.id.uuidString):\(remotePort)"
        if let et = edgeTunnels.removeValue(forKey: key) {
            await et.close()
        }
        if let tunnel = tunnels.removeValue(forKey: key) {
            await tunnel.close()
        }
    }

    // MARK: - Snapshot Cache Persistence

    private var cacheURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Sonde", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(Self.cacheFileName)
    }

    private func loadCachedSnapshots() {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([UUID: CachedMachineSnapshot].self, from: data) else {
            return
        }
        for (id, entry) in decoded {
            runtimeByMachine[id] = MachineRuntimeState(
                connectionState: .disconnected,
                snapshot: entry.snapshot,
                lastUpdated: entry.cachedAt,
                remoteHomeDir: entry.remoteHomeDir,
                isStaleCache: true
            )
        }
    }

    private func scheduleSaveCachedSnapshots() {
        snapshotSaveTask?.cancel()
        snapshotSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.saveCachedSnapshots()
        }
    }

    private func saveCachedSnapshots() {
        var payload: [UUID: CachedMachineSnapshot] = [:]
        for (id, state) in runtimeByMachine {
            if let snapshot = state.snapshot {
                payload[id] = CachedMachineSnapshot(
                    snapshot: snapshot,
                    remoteHomeDir: state.remoteHomeDir,
                    cachedAt: state.lastUpdated ?? Date()
                )
            }
        }
        let url = cacheURL
        let snapshotPayload = payload
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshotPayload) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    // MARK: - Private Helpers

    private enum SendableCredential: Sendable {
        case ed25519(username: String, key: Curve25519.Signing.PrivateKey)
        case password(username: String, password: String)

        func makeAuthMethod() -> SSHAuthenticationMethod {
            switch self {
            case .ed25519(let username, let key):
                return .ed25519(username: username, privateKey: key)
            case .password(let username, let password):
                return .passwordBased(username: username, password: password)
            }
        }
    }

    private func resolveCredential(for machine: MachineProfile) throws -> SendableCredential {
        switch machine.authMethod {
        case .generatedKey(let keyID):
            let key = try keyStore.loadPrivateKey(id: keyID)
            return .ed25519(username: machine.username, key: key)
        case .password:
            guard let pwd = keyStore.loadPassword(for: machine.id), !pwd.isEmpty else {
                throw SondeSSHError.missingPassword
            }
            return .password(username: machine.username, password: pwd)
        }
    }

    /// Executes an SSH command with true immediate timeout and cancellation:
    /// unlike `withThrowingTaskGroup` (which waits on Citadel's non-cancellable NIO futures for 15-75s),
    /// this resumes the caller immediately on timeout/cancellation so stale sockets can be closed and replaced.
    private nonisolated static func executeWithTimeout(
        client: SendableSSHClient,
        command: String,
        timeoutSeconds: Double,
        maxResponseSize: Int
    ) async throws -> ByteBuffer {
        final class ResumeGate: @unchecked Sendable {
            private struct State {
                var continuation: CheckedContinuation<ByteBuffer, Error>?
                var earlyResult: Result<ByteBuffer, Error>?
                var finished = false
            }
            private let state = OSAllocatedUnfairLock(initialState: State())

            func finish(_ result: Result<ByteBuffer, Error>) {
                let cont: CheckedContinuation<ByteBuffer, Error>? = state.withLock { s in
                    guard !s.finished else { return nil }
                    s.finished = true
                    if let c = s.continuation {
                        s.continuation = nil
                        return c
                    }
                    s.earlyResult = result
                    return nil
                }
                cont?.resume(with: result)
            }

            func install(_ cont: CheckedContinuation<ByteBuffer, Error>) {
                let pending: Result<ByteBuffer, Error>? = state.withLock { s in
                    if let early = s.earlyResult {
                        s.earlyResult = nil
                        return early
                    }
                    s.continuation = cont
                    return nil
                }
                if let pending {
                    cont.resume(with: pending)
                }
            }
        }

        try Task.checkCancellation()
        let gate = ResumeGate()
        let execTask = Task.detached(priority: .userInitiated) {
            do {
                let buf = try await client.raw.executeCommand(command, maxResponseSize: maxResponseSize, mergeStreams: false)
                gate.finish(.success(buf))
            } catch {
                gate.finish(.failure(error))
            }
        }
        let timerTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            if !Task.isCancelled {
                gate.finish(.failure(SondeSSHError.timedOut))
            }
        }

        return try await withTaskCancellationHandler {
            defer {
                timerTask.cancel()
                execTask.cancel()
            }
            return try await withCheckedThrowingContinuation { cont in
                gate.install(cont)
            }
        } onCancel: {
            timerTask.cancel()
            execTask.cancel()
            gate.finish(.failure(CancellationError()))
        }
    }

    #if DEBUG
    func seedDemoRuntimes(
        primaryMac: MachineProfile,
        gpuNode: MachineProfile,
        cloudNode: MachineProfile,
        workLaptop: MachineProfile? = nil
    ) {
        let now = Date()

        let macSnapshot = HerdrSessionSnapshot(
            version: "0.9.5",
            protocol: 22,
            focusedWorkspaceId: "ws-sonde",
            focusedTabId: "tab-sonde-1",
            focusedPaneId: "pane-sonde-1",
            workspaces: [
                HerdrWorkspace(workspaceId: "ws-hq", label: "workspace", number: 1, activeTabId: "tab-hq", focused: false, paneCount: 1, tabCount: 1, agentStatus: .done),
                HerdrWorkspace(workspaceId: "ws-sonde", label: "sonde", number: 2, activeTabId: "tab-sonde-1", focused: true, paneCount: 3, tabCount: 3, agentStatus: .blocked),
                HerdrWorkspace(workspaceId: "ws-shader", label: "demo-shader", number: 3, activeTabId: "tab-shader", focused: false, paneCount: 1, tabCount: 1, agentStatus: .working)
            ],
            tabs: [
                HerdrTab(tabId: "tab-hq", workspaceId: "ws-hq", label: "hq", number: 1, focused: false, paneCount: 1, agentStatus: .done),
                HerdrTab(tabId: "tab-sonde-1", workspaceId: "ws-sonde", label: "1", number: 1, focused: true, paneCount: 1, agentStatus: .blocked),
                HerdrTab(tabId: "tab-sonde-2", workspaceId: "ws-sonde", label: "2", number: 2, focused: false, paneCount: 1, agentStatus: .working),
                HerdrTab(tabId: "tab-sonde-3", workspaceId: "ws-sonde", label: "3", number: 3, focused: false, paneCount: 1, agentStatus: .done),
                HerdrTab(tabId: "tab-shader", workspaceId: "ws-shader", label: "sync", number: 1, focused: false, paneCount: 1, agentStatus: .working)
            ],
            panes: [
                HerdrPane(paneId: "pane-hq-1", tabId: "tab-hq", workspaceId: "ws-hq", label: "agy", cwd: "/Users/dev/workspace", focused: false, agentStatus: .done),
                HerdrPane(paneId: "pane-sonde-1", tabId: "tab-sonde-1", workspaceId: "ws-sonde", label: "agy", cwd: "/Users/dev/workspace/sonde", focused: true, agentStatus: .blocked),
                HerdrPane(paneId: "pane-sonde-2", tabId: "tab-sonde-2", workspaceId: "ws-sonde", label: "agy", cwd: "/Users/dev/workspace/sonde", focused: false, agentStatus: .working),
                HerdrPane(paneId: "pane-sonde-3", tabId: "tab-sonde-3", workspaceId: "ws-sonde", label: "claude", cwd: "/Users/dev/workspace/sonde", focused: false, agentStatus: .done),
                HerdrPane(paneId: "pane-shader-1", tabId: "tab-shader", workspaceId: "ws-shader", label: "codex", cwd: "/Users/dev/workspace/demo-shader", focused: false, agentStatus: .working)
            ],
            agents: [
                HerdrAgent(
                    agent: "agy",
                    name: nil,
                    agentStatus: .done,
                    paneId: "pane-hq-1",
                    tabId: "tab-hq",
                    workspaceId: "ws-hq",
                    cwd: "/Users/dev/workspace",
                    focused: false,
                    message: "已派发 2 个并发任务到 sonde 与 demo-shader，等你确认多任务卡片方案。"
                ),
                HerdrAgent(
                    agent: "agy",
                    name: "agy-sonde",
                    agentStatus: .blocked,
                    paneId: "pane-sonde-1",
                    tabId: "tab-sonde-1",
                    workspaceId: "ws-sonde",
                    cwd: "/Users/dev/workspace/sonde",
                    focused: true,
                    message: "Space 隔离 + 2 列快照网格已完成，是否继续打包测试？"
                ),
                HerdrAgent(
                    agent: "agy",
                    name: "sonde",
                    agentStatus: .working,
                    paneId: "pane-sonde-2",
                    tabId: "tab-sonde-2",
                    workspaceId: "ws-sonde",
                    cwd: "/Users/dev/workspace/sonde",
                    focused: false,
                    message: "xcodebuild -scheme Sonde arm64 编译中 (42/51)…"
                ),
                HerdrAgent(
                    agent: "claude",
                    name: nil,
                    agentStatus: .done,
                    paneId: "pane-sonde-3",
                    tabId: "tab-sonde-3",
                    workspaceId: "ws-sonde",
                    cwd: "/Users/dev/workspace/sonde",
                    focused: false,
                    message: "已修复上滑回弹抖动，核心单元测试全部通过。",
                    terminalTitleStripped: "修复 Reader 表格横向滚动与上滑抖动"
                ),
                HerdrAgent(
                    agent: "codex",
                    name: nil,
                    agentStatus: .working,
                    paneId: "pane-shader-1",
                    tabId: "tab-shader",
                    workspaceId: "ws-shader",
                    cwd: "/Users/dev/workspace/demo-shader",
                    focused: false,
                    message: "EDIT FoilShader.metal (+42 −11)"
                )
            ]
        )

        let gpuSnapshot = HerdrSessionSnapshot(
            version: "0.9.5",
            protocol: 22,
            focusedWorkspaceId: "ws-engine",
            focusedTabId: "tab-engine",
            focusedPaneId: "pane-engine-1",
            workspaces: [
                HerdrWorkspace(workspaceId: "ws-engine", label: "demo-engine", number: 1, activeTabId: "tab-engine", focused: true, paneCount: 1, tabCount: 1, agentStatus: .blocked)
            ],
            tabs: [
                HerdrTab(tabId: "tab-engine", workspaceId: "ws-engine", label: "bench", number: 1, focused: true, paneCount: 1, agentStatus: .blocked)
            ],
            panes: [
                HerdrPane(paneId: "pane-engine-1", tabId: "tab-engine", workspaceId: "ws-engine", label: "claude", cwd: "/home/dev/demo-engine", focused: true, agentStatus: .blocked)
            ],
            agents: [
                HerdrAgent(
                    agent: "claude",
                    name: "engine-bench",
                    agentStatus: .blocked,
                    paneId: "pane-engine-1",
                    tabId: "tab-engine",
                    workspaceId: "ws-engine",
                    cwd: "/home/dev/demo-engine",
                    focused: true,
                    message: "等待批准：在 GPU 节点上跑 1000 轮基准测试（约 3 分钟）"
                )
            ]
        )

        runtimeByMachine[primaryMac.id] = MachineRuntimeState(
            connectionState: .connected(herdrAvailable: true),
            snapshot: macSnapshot,
            lastUpdated: now,
            remoteHomeDir: "/Users/dev",
            isStaleCache: false
        )
        runtimeByMachine[gpuNode.id] = MachineRuntimeState(
            connectionState: .connected(herdrAvailable: true),
            snapshot: gpuSnapshot,
            lastUpdated: now,
            remoteHomeDir: "/home/dev",
            isStaleCache: false
        )
        runtimeByMachine[cloudNode.id] = MachineRuntimeState(
            connectionState: .connected(herdrAvailable: false),
            snapshot: nil,
            lastUpdated: now,
            remoteHomeDir: "/root",
            isStaleCache: false
        )

        // Seed realistic topic prompts & multi-line previews for Demo Simulator inspection
        let cache = SondeCaches.shared.sessions
        cache.storeSummary(
            SessionPreviewSummary(
                topicPrompt: "个人多机总控 · 项目规划与任务派发",
                lastUserPrompt: "把 sonde 的标题识别和多任务切换先拉一个会话，另外让 demo-shader 调一下反光 shader",
                latestAssistantText: "已派发 2 个并发任务到 sonde 与 demo-shader，等你确认多任务卡片方案。",
                previewSnippets: ["▸ create session · sonde & demo-shader", "已派发 2 个并发任务到 sonde 与 demo-shader"],
                previewKind: .prose,
                capturedAt: now
            ),
            for: SessionCacheKey(machineID: primaryMac.id, paneID: "pane-hq-1")
        )
        cache.storeSummary(
            SessionPreviewSummary(
                topicPrompt: "讨论标题识别与多任务卡片切换方案",
                lastUserPrompt: "我希望能够更方便地切换不同的 agent，并加入 Space 概念",
                latestActivity: "Space 隔离 + 2 列快照网格已完成，是否继续打包测试？",
                previewSnippets: [
                    "▸ 已核对 HerdrModels.swift 与本机 snapshot",
                    "✎ SpaceDeckView.swift (+610 −0)",
                    "● 等待确认：是否直接打包测试？"
                ],
                previewKind: .attention,
                capturedAt: now
            ),
            for: SessionCacheKey(machineID: primaryMac.id, paneID: "pane-sonde-1")
        )
        cache.storeSummary(
            SessionPreviewSummary(
                topicPrompt: "编译并安装 Debug 包到测试设备",
                lastUserPrompt: "编译并安装到测试机",
                latestActivity: "RUN xcodebuild -scheme Sonde arm64… 68%",
                previewSnippets: [
                    "▸ Compiling TerminalSessionView.swift (42/51)",
                    "▸ Linking Sonde.app"
                ],
                previewKind: .command,
                capturedAt: now.addingTimeInterval(-14)
            ),
            for: SessionCacheKey(machineID: primaryMac.id, paneID: "pane-sonde-2")
        )
        cache.storeSummary(
            SessionPreviewSummary(
                topicPrompt: "3D 展台反光 Shader 调参",
                lastUserPrompt: "倾斜 30 度的时候反光过渡有点太硬了，把 Fresnel 曲线调柔一点",
                latestActivity: "EDIT FoilShader.metal (+42 −11)",
                previewSnippets: [
                    "✎ FoilShader.metal (+42 −11)",
                    "[METAL] float fresnel = pow(1.0 - max(dot(N, V), 0.0), 2.4);"
                ],
                previewKind: .command,
                capturedAt: now.addingTimeInterval(-28)
            ),
            for: SessionCacheKey(machineID: primaryMac.id, paneID: "pane-shader-1")
        )
        cache.storeSummary(
            SessionPreviewSummary(
                topicPrompt: "搜索树剪枝速度压测与参数确认",
                lastUserPrompt: "优化前期剪枝策略，在 GPU 节点上跑个基准测试",
                latestActivity: "等待批准：在 GPU 节点上跑 1000 轮基准测试",
                previewSnippets: ["✎ engine/search.ts (+88 −34)", "● 等待批准：启动 16 并发 worker 跑 1000 轮"],
                previewKind: .attention,
                capturedAt: now.addingTimeInterval(-180)
            ),
            for: SessionCacheKey(machineID: gpuNode.id, paneID: "pane-engine-1")
        )

        if let workLaptop {
            let workSnapshot = HerdrSessionSnapshot(
                version: "0.9.5",
                protocol: 22,
                focusedWorkspaceId: "ws-work-api",
                focusedTabId: "tab-work-api",
                focusedPaneId: "pane-work-api",
                workspaces: [
                    HerdrWorkspace(workspaceId: "ws-work-hq", label: "work", number: 1, activeTabId: "tab-work-hq", focused: false, paneCount: 1, tabCount: 1, agentStatus: .done),
                    HerdrWorkspace(workspaceId: "ws-work-api", label: "demo-api", number: 2, activeTabId: "tab-work-api", focused: true, paneCount: 1, tabCount: 1, agentStatus: .blocked),
                    HerdrWorkspace(workspaceId: "ws-work-web", label: "demo-web", number: 3, activeTabId: "tab-work-web", focused: false, paneCount: 1, tabCount: 1, agentStatus: .working)
                ],
                tabs: [
                    HerdrTab(tabId: "tab-work-hq", workspaceId: "ws-work-hq", label: "hq", number: 1, focused: false, paneCount: 1, agentStatus: .done),
                    HerdrTab(tabId: "tab-work-api", workspaceId: "ws-work-api", label: "1", number: 1, focused: true, paneCount: 1, agentStatus: .blocked),
                    HerdrTab(tabId: "tab-work-web", workspaceId: "ws-work-web", label: "1", number: 1, focused: false, paneCount: 1, agentStatus: .working)
                ],
                panes: [
                    HerdrPane(paneId: "pane-work-hq", tabId: "tab-work-hq", workspaceId: "ws-work-hq", label: "claude", cwd: "/Users/dev/work", focused: false, agentStatus: .done),
                    HerdrPane(paneId: "pane-work-api", tabId: "tab-work-api", workspaceId: "ws-work-api", label: "claude", cwd: "/Users/dev/work/demo-api", focused: true, agentStatus: .blocked),
                    HerdrPane(paneId: "pane-work-web", tabId: "tab-work-web", workspaceId: "ws-work-web", label: "codex", cwd: "/Users/dev/work/demo-web", focused: false, agentStatus: .working)
                ],
                agents: [
                    HerdrAgent(
                        agent: "claude",
                        name: nil,
                        agentStatus: .done,
                        paneId: "pane-work-hq",
                        tabId: "tab-work-hq",
                        workspaceId: "ws-work-hq",
                        cwd: "/Users/dev/work",
                        focused: false,
                        message: "demo-api 延迟排查等你拍板连接池参数；demo-web 单测运行中。"
                    ),
                    HerdrAgent(
                        agent: "claude",
                        name: nil,
                        agentStatus: .blocked,
                        paneId: "pane-work-api",
                        tabId: "tab-work-api",
                        workspaceId: "ws-work-api",
                        cwd: "/Users/dev/work/demo-api",
                        focused: true,
                        message: "等待确认：Redis maxPoolSize 从 16 调至 64 并提 PR？"
                    ),
                    HerdrAgent(
                        agent: "codex",
                        name: nil,
                        agentStatus: .working,
                        paneId: "pane-work-web",
                        tabId: "tab-work-web",
                        workspaceId: "ws-work-web",
                        cwd: "/Users/dev/work/demo-web",
                        focused: false,
                        message: "RUN pnpm test -- ImportModal.spec.ts (14/18)"
                    )
                ]
            )
            runtimeByMachine[workLaptop.id] = MachineRuntimeState(
                connectionState: .connected(herdrAvailable: true),
                snapshot: workSnapshot,
                lastUpdated: now,
                remoteHomeDir: "/Users/dev",
                isStaleCache: false
            )
            cache.storeSummary(
                SessionPreviewSummary(
                    topicPrompt: "工作空间 · 排障与需求拆解",
                    lastUserPrompt: "同时查一下 recommend 接口 P99 抖动，并让 codex 重构批量导入弹窗",
                    latestAssistantText: "demo-api 已定位到连接池打满，等你确认扩容；demo-web 正在跑单测。",
                    previewSnippets: ["▸ 已并行分配到 demo-api 与 demo-web"],
                    previewKind: .prose,
                    capturedAt: now.addingTimeInterval(-95)
                ),
                for: SessionCacheKey(machineID: workLaptop.id, paneID: "pane-work-hq")
            )
            cache.storeSummary(
                SessionPreviewSummary(
                    topicPrompt: "排查推荐接口高峰期 P99 延迟抖动",
                    lastUserPrompt: "查一下今天 12:15 左右 recommend 接口 P99 飙到 900ms 的根因",
                    latestActivity: "等待确认：Redis maxPoolSize 从 16 调至 64 并提 PR？",
                    previewSnippets: ["▸ 分析 slowlog 与 pool_wait_ms 曲线", "● 等待确认：修改 config/redis.yaml 并生成 PR"],
                    previewKind: .attention,
                    capturedAt: now.addingTimeInterval(-55)
                ),
                for: SessionCacheKey(machineID: workLaptop.id, paneID: "pane-work-api")
            )
            cache.storeSummary(
                SessionPreviewSummary(
                    topicPrompt: "重构商品配置页批量导入校验弹窗",
                    lastUserPrompt: "把 CSV 批量导入校验改成逐行高亮错误，并支持跳过错误行继续导入",
                    latestActivity: "RUN pnpm test -- ImportModal.spec.ts (14/18)",
                    previewSnippets: ["▸ ✓ parses 2000 rows without blocking main thread", "▸ running: skips failed rows and submits batch…"],
                    previewKind: .command,
                    capturedAt: now.addingTimeInterval(-19)
                ),
                for: SessionCacheKey(machineID: workLaptop.id, paneID: "pane-work-web")
            )
        }
    }
    #endif
}
