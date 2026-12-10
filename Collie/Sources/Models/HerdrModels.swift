import Foundation

enum HerdrAgentStatus: String, Codable, Hashable, Sendable {
    case blocked
    case working
    case done
    case idle
    case unknown

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?.lowercased() ?? "unknown"
        self = HerdrAgentStatus(rawValue: raw) ?? .unknown
    }

    var sortPriority: Int {
        switch self {
        case .blocked: 0
        case .done: 1
        case .working: 2
        case .idle: 3
        case .unknown: 4
        }
    }

    var displayName: String {
        switch self {
        case .blocked: "需要处理"
        case .working: "运行中"
        case .done: "已完成"
        case .idle: "空闲"
        case .unknown: "未知"
        }
    }

    var systemImage: String {
        switch self {
        case .blocked: "exclamationmark.bubble.fill"
        case .working: "bolt.horizontal.circle.fill"
        case .done: "checkmark.circle.fill"
        case .idle: "moon.zzz.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

struct HerdrRPCError: Codable, Error, LocalizedError, Sendable {
    let code: String
    let message: String

    var errorDescription: String? {
        "\(code): \(message)"
    }
}

struct HerdrSnapshotEnvelope: Codable, Sendable {
    let id: String?
    let result: HerdrSnapshotResult?
    let error: HerdrRPCError?
}

struct HerdrSnapshotResult: Codable, Sendable {
    let type: String?
    let snapshot: HerdrSessionSnapshot
}

struct HerdrSessionSnapshot: Codable, Hashable, Sendable {
    let version: String?
    let `protocol`: Int?
    let focusedWorkspaceId: String?
    let focusedTabId: String?
    let focusedPaneId: String?
    let workspaces: [HerdrWorkspace]
    let tabs: [HerdrTab]
    let panes: [HerdrPane]
    let agents: [HerdrAgent]

    enum CodingKeys: String, CodingKey {
        case version
        case `protocol`
        case focusedWorkspaceId = "focused_workspace_id"
        case focusedTabId = "focused_tab_id"
        case focusedPaneId = "focused_pane_id"
        case workspaces
        case tabs
        case panes
        case agents
    }

    init(
        version: String? = nil,
        protocol: Int? = nil,
        focusedWorkspaceId: String? = nil,
        focusedTabId: String? = nil,
        focusedPaneId: String? = nil,
        workspaces: [HerdrWorkspace] = [],
        tabs: [HerdrTab] = [],
        panes: [HerdrPane] = [],
        agents: [HerdrAgent] = []
    ) {
        self.version = version
        self.`protocol` = `protocol`
        self.focusedWorkspaceId = focusedWorkspaceId
        self.focusedTabId = focusedTabId
        self.focusedPaneId = focusedPaneId
        self.workspaces = workspaces
        self.tabs = tabs
        self.panes = panes
        self.agents = agents
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        `protocol` = try c.decodeIfPresent(Int.self, forKey: .protocol)
        focusedWorkspaceId = try c.decodeIfPresent(String.self, forKey: .focusedWorkspaceId)
        focusedTabId = try c.decodeIfPresent(String.self, forKey: .focusedTabId)
        focusedPaneId = try c.decodeIfPresent(String.self, forKey: .focusedPaneId)
        workspaces = try c.decodeIfPresent([HerdrWorkspace].self, forKey: .workspaces) ?? []
        tabs = try c.decodeIfPresent([HerdrTab].self, forKey: .tabs) ?? []
        panes = try c.decodeIfPresent([HerdrPane].self, forKey: .panes) ?? []
        agents = try c.decodeIfPresent([HerdrAgent].self, forKey: .agents) ?? []
    }

    static func decode(from data: Data) throws -> HerdrSessionSnapshot {
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(HerdrSnapshotEnvelope.self, from: data) {
            if let rpcError = envelope.error {
                throw rpcError
            }
            if let snapshot = envelope.result?.snapshot {
                return snapshot
            }
        }
        return try decoder.decode(HerdrSessionSnapshot.self, from: data)
    }
}

struct HerdrWorkspace: Codable, Hashable, Identifiable, Sendable {
    let workspaceId: String
    let label: String
    let number: Int?
    let activeTabId: String?
    let focused: Bool
    let paneCount: Int
    let tabCount: Int
    let agentStatus: HerdrAgentStatus

    var id: String { workspaceId }

    enum CodingKeys: String, CodingKey {
        case workspaceId = "workspace_id"
        case label
        case number
        case activeTabId = "active_tab_id"
        case focused
        case paneCount = "pane_count"
        case tabCount = "tab_count"
        case agentStatus = "agent_status"
    }

    init(
        workspaceId: String,
        label: String,
        number: Int? = nil,
        activeTabId: String? = nil,
        focused: Bool = false,
        paneCount: Int = 0,
        tabCount: Int = 0,
        agentStatus: HerdrAgentStatus = .unknown
    ) {
        self.workspaceId = workspaceId
        self.label = label
        self.number = number
        self.activeTabId = activeTabId
        self.focused = focused
        self.paneCount = paneCount
        self.tabCount = tabCount
        self.agentStatus = agentStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceId = try c.decode(String.self, forKey: .workspaceId)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? workspaceId
        number = try c.decodeIfPresent(Int.self, forKey: .number)
        activeTabId = try c.decodeIfPresent(String.self, forKey: .activeTabId)
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        paneCount = try c.decodeIfPresent(Int.self, forKey: .paneCount) ?? 0
        tabCount = try c.decodeIfPresent(Int.self, forKey: .tabCount) ?? 0
        agentStatus = try c.decodeIfPresent(HerdrAgentStatus.self, forKey: .agentStatus) ?? .unknown
    }
}

struct HerdrTab: Codable, Hashable, Identifiable, Sendable {
    let tabId: String
    let workspaceId: String
    let label: String
    let number: Int?
    let focused: Bool
    let paneCount: Int
    let agentStatus: HerdrAgentStatus

    var id: String { tabId }

    enum CodingKeys: String, CodingKey {
        case tabId = "tab_id"
        case workspaceId = "workspace_id"
        case label
        case number
        case focused
        case paneCount = "pane_count"
        case agentStatus = "agent_status"
    }

    init(
        tabId: String,
        workspaceId: String,
        label: String,
        number: Int? = nil,
        focused: Bool = false,
        paneCount: Int = 1,
        agentStatus: HerdrAgentStatus = .unknown
    ) {
        self.tabId = tabId
        self.workspaceId = workspaceId
        self.label = label
        self.number = number
        self.focused = focused
        self.paneCount = paneCount
        self.agentStatus = agentStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tabId = try c.decode(String.self, forKey: .tabId)
        workspaceId = try c.decode(String.self, forKey: .workspaceId)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? tabId
        number = try c.decodeIfPresent(Int.self, forKey: .number)
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        paneCount = try c.decodeIfPresent(Int.self, forKey: .paneCount) ?? 1
        agentStatus = try c.decodeIfPresent(HerdrAgentStatus.self, forKey: .agentStatus) ?? .unknown
    }
}

struct HerdrPane: Codable, Hashable, Identifiable, Sendable {
    let paneId: String
    let tabId: String
    let workspaceId: String
    let label: String?
    let cwd: String?
    let foregroundCwd: String?
    let focused: Bool
    let terminalId: String?
    let agentStatus: HerdrAgentStatus

    var id: String { paneId }

    var effectiveCwd: String? {
        if let fg = foregroundCwd, !fg.isEmpty { return fg }
        if let cwd, !cwd.isEmpty { return cwd }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case paneId = "pane_id"
        case tabId = "tab_id"
        case workspaceId = "workspace_id"
        case label
        case cwd
        case foregroundCwd = "foreground_cwd"
        case focused
        case terminalId = "terminal_id"
        case agentStatus = "agent_status"
    }

    init(
        paneId: String,
        tabId: String,
        workspaceId: String,
        label: String? = nil,
        cwd: String? = nil,
        foregroundCwd: String? = nil,
        focused: Bool = false,
        terminalId: String? = nil,
        agentStatus: HerdrAgentStatus = .unknown
    ) {
        self.paneId = paneId
        self.tabId = tabId
        self.workspaceId = workspaceId
        self.label = label
        self.cwd = cwd
        self.foregroundCwd = foregroundCwd
        self.focused = focused
        self.terminalId = terminalId
        self.agentStatus = agentStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paneId = try c.decode(String.self, forKey: .paneId)
        tabId = try c.decode(String.self, forKey: .tabId)
        workspaceId = try c.decode(String.self, forKey: .workspaceId)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        foregroundCwd = try c.decodeIfPresent(String.self, forKey: .foregroundCwd)
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        terminalId = try c.decodeIfPresent(String.self, forKey: .terminalId)
        agentStatus = try c.decodeIfPresent(HerdrAgentStatus.self, forKey: .agentStatus) ?? .unknown
    }
}

struct HerdrAgentSession: Codable, Hashable, Sendable {
    let value: String
}

struct HerdrAgent: Codable, Hashable, Identifiable, Sendable {
    let agent: String
    let name: String?
    let agentStatus: HerdrAgentStatus
    let paneId: String
    let tabId: String
    let workspaceId: String
    let cwd: String?
    let foregroundCwd: String?
    let focused: Bool
    let stateChangeSeq: Int?
    let message: String?
    let terminalId: String?
    let agentSession: HerdrAgentSession?
    let terminalTitle: String?
    let terminalTitleStripped: String?

    /// Changes when the pane starts a different conversation.
    var sessionIdentity: String? {
        if let session = agentSession { return "\(agent):\(session.value)" }
        return terminalId.map { "\(agent):\($0)" }
    }

    var id: String { "\(paneId):\(name ?? agent)" }

    /// Identifier accepted by `herdr agent attach` / `herdr agent prompt`.
    var attachTarget: String {
        if let name, !name.isEmpty { return name }
        return paneId
    }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return agent
    }

    var effectiveCwd: String? {
        if let fg = foregroundCwd, !fg.isEmpty { return fg }
        if let cwd, !cwd.isEmpty { return cwd }
        return nil
    }

    /// Meaningful task title from terminal title metadata, ignoring bare CLI/shell echoes.
    var cleanedTerminalTitle: String? {
        let raw = (terminalTitleStripped?.isEmpty == false ? terminalTitleStripped : terminalTitle) ?? ""
        let trimmed = Self.stripLeadingStatusGlyphs(raw)
        guard !trimmed.isEmpty, !Self.isGenericProcessLabel(trimmed, agent: agent) else { return nil }
        return trimmed
    }

    /// Explicit user/session name when it is more specific than the bare CLI executable name.
    var meaningfulCustomName: String? {
        guard let name else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !Self.isGenericProcessLabel(trimmed, agent: agent) else { return nil }
        return trimmed
    }

    /// Best human-readable title for cards and session chrome, never repeating bare `agy`/`claude` when a project or title exists.
    func smartTitle(workspaceLabel: String, fallbackCwd: String? = nil) -> String {
        if let title = cleanedTerminalTitle { return title }
        if let custom = meaningfulCustomName { return custom }
        if let project = Self.projectName(cwd: effectiveCwd ?? fallbackCwd, workspaceLabel: workspaceLabel) {
            return project
        }
        return displayName
    }

    static func projectName(cwd: String?, workspaceLabel: String) -> String? {
        if let cwd, !cwd.isEmpty {
            let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let last = trimmed.split(separator: "/").last, !last.isEmpty {
                return String(last)
            }
        }
        let ws = workspaceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return ws.isEmpty ? nil : ws
    }

    private static func stripLeadingStatusGlyphs(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixScalars = CharacterSet(charactersIn: "✳⠐⠂⠁⠃⠄⠇⠏⠟⠿✻●•◦▶▷⏸⏵⚡⏳🔄·-— ")
        while let first = s.unicodeScalars.first, prefixScalars.contains(first) || (first.value >= 0x2800 && first.value <= 0x28FF) {
            s.unicodeScalars.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isGenericProcessLabel(_ candidate: String, agent: String) -> Bool {
        let lower = candidate.lowercased()
        if lower == agent.lowercased() { return true }
        switch lower {
        case "agy", "antigravity", "claude", "claude code", "codex", "codex-cli", "gemini", "grok",
             "zsh", "bash", "sh", "fish", "fishshell", "agent", "terminal":
            return true
        default:
            return false
        }
    }

    enum CodingKeys: String, CodingKey {
        case agent
        case name
        case agentStatus = "agent_status"
        case paneId = "pane_id"
        case tabId = "tab_id"
        case workspaceId = "workspace_id"
        case cwd
        case foregroundCwd = "foreground_cwd"
        case focused
        case stateChangeSeq = "state_change_seq"
        case message
        case terminalId = "terminal_id"
        case agentSession = "agent_session"
        case terminalTitle = "terminal_title"
        case terminalTitleStripped = "terminal_title_stripped"
    }

    init(
        agent: String,
        name: String? = nil,
        agentStatus: HerdrAgentStatus,
        paneId: String,
        tabId: String,
        workspaceId: String,
        cwd: String? = nil,
        foregroundCwd: String? = nil,
        focused: Bool = false,
        stateChangeSeq: Int? = nil,
        message: String? = nil,
        terminalId: String? = nil,
        agentSession: HerdrAgentSession? = nil,
        terminalTitle: String? = nil,
        terminalTitleStripped: String? = nil
    ) {
        self.agent = agent
        self.name = name
        self.agentStatus = agentStatus
        self.paneId = paneId
        self.tabId = tabId
        self.workspaceId = workspaceId
        self.cwd = cwd
        self.foregroundCwd = foregroundCwd
        self.focused = focused
        self.stateChangeSeq = stateChangeSeq
        self.message = message
        self.terminalId = terminalId
        self.agentSession = agentSession
        self.terminalTitle = terminalTitle
        self.terminalTitleStripped = terminalTitleStripped
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agent = try c.decodeIfPresent(String.self, forKey: .agent) ?? "agent"
        name = try c.decodeIfPresent(String.self, forKey: .name)
        agentStatus = try c.decodeIfPresent(HerdrAgentStatus.self, forKey: .agentStatus) ?? .unknown
        paneId = try c.decode(String.self, forKey: .paneId)
        tabId = try c.decodeIfPresent(String.self, forKey: .tabId) ?? ""
        workspaceId = try c.decodeIfPresent(String.self, forKey: .workspaceId) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        foregroundCwd = try c.decodeIfPresent(String.self, forKey: .foregroundCwd)
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        stateChangeSeq = try c.decodeIfPresent(Int.self, forKey: .stateChangeSeq)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        terminalId = try c.decodeIfPresent(String.self, forKey: .terminalId)
        agentSession = try? c.decodeIfPresent(HerdrAgentSession.self, forKey: .agentSession)
        terminalTitle = try c.decodeIfPresent(String.self, forKey: .terminalTitle)
        terminalTitleStripped = try c.decodeIfPresent(String.self, forKey: .terminalTitleStripped)
    }
}

struct AggregatedAgentItem: Identifiable, Hashable, Sendable {
    let machine: MachineProfile
    let workspaceLabel: String
    let tabLabel: String
    let agent: HerdrAgent
    let pane: HerdrPane?
    let edgeSession: EdgeSessionSummary?

    init(
        machine: MachineProfile,
        workspaceLabel: String,
        tabLabel: String,
        agent: HerdrAgent,
        pane: HerdrPane?,
        edgeSession: EdgeSessionSummary? = nil
    ) {
        self.machine = machine
        self.workspaceLabel = workspaceLabel
        self.tabLabel = tabLabel
        self.agent = agent
        self.pane = pane
        self.edgeSession = edgeSession
    }

    var isNativeV2: Bool { edgeSession != nil }

    var terminalTarget: TerminalSessionTarget {
        if let edgeSession {
            return .edgeSession(machine: machine, session: edgeSession)
        }
        return .herdrAgent(machine: machine, agent: agent, workspaceLabel: workspaceLabel)
    }

    var id: String { "\(machine.id.uuidString):\(agent.paneId)" }

    var cacheKey: SessionCacheKey {
        SessionCacheKey(machineID: machine.id, paneID: agent.paneId)
    }

    var effectiveCwd: String? {
        edgeSession?.cwd ?? agent.effectiveCwd ?? pane?.effectiveCwd
    }

    var projectName: String? {
        if let edgeSession {
            return edgeSession.projectName
        }
        return HerdrAgent.projectName(cwd: effectiveCwd, workspaceLabel: workspaceLabel)
    }

    var primaryTitle: String {
        if let edgeSession {
            return edgeSession.displayTitle
        }
        return agent.smartTitle(workspaceLabel: workspaceLabel, fallbackCwd: pane?.effectiveCwd)
    }

    var cliShortLabel: String {
        if let edgeSession {
            return "\(edgeSession.providerShortLabel) · NATIVE"
        }
        let lower = agent.agent.lowercased()
        if lower.contains("antigravity") || lower == "agy" { return "AGY" }
        if lower.contains("claude") { return "CLAUDE" }
        if lower.contains("codex") { return "CODEX" }
        if lower.contains("gemini") { return "GEMINI" }
        if lower.contains("grok") { return "GROK" }
        return agent.agent.uppercased()
    }

    var contextSubtitle: String {
        if let project = projectName, project.caseInsensitiveCompare(primaryTitle) != .orderedSame {
            return "\(machine.name) · \(project)"
        }
        return machine.name
    }
}
