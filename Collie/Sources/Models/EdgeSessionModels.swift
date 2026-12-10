import Foundation

// MARK: - Wire JSON Decoder (handles Go RFC3339 with or without fractional seconds)

enum EdgeWireJSON {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let d = parseRFC3339(raw) {
                return d
            }
            return Date(timeIntervalSince1970: 0)
        }
        return decoder
    }

    static func parseRFC3339(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: trimmed) {
            return d
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }
}

// MARK: - Provider & Capabilities

struct EdgeProviderCapabilities: Codable, Hashable, Sendable {
    let structuredStream: Bool
    let approvals: Bool
    let cancel: Bool
    let images: Bool
    let audio: Bool
    let configOptions: Bool
    let ptyAttach: Bool

    enum CodingKeys: String, CodingKey {
        case structuredStream = "structured_stream"
        case approvals
        case cancel
        case images
        case audio
        case configOptions = "config_options"
        case ptyAttach = "pty_attach"
    }

    init(
        structuredStream: Bool = true,
        approvals: Bool = true,
        cancel: Bool = true,
        images: Bool = false,
        audio: Bool = false,
        configOptions: Bool = false,
        ptyAttach: Bool = false
    ) {
        self.structuredStream = structuredStream
        self.approvals = approvals
        self.cancel = cancel
        self.images = images
        self.audio = audio
        self.configOptions = configOptions
        self.ptyAttach = ptyAttach
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        structuredStream = try c.decodeIfPresent(Bool.self, forKey: .structuredStream) ?? false
        approvals = try c.decodeIfPresent(Bool.self, forKey: .approvals) ?? false
        cancel = try c.decodeIfPresent(Bool.self, forKey: .cancel) ?? false
        images = try c.decodeIfPresent(Bool.self, forKey: .images) ?? false
        audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? false
        configOptions = try c.decodeIfPresent(Bool.self, forKey: .configOptions) ?? false
        ptyAttach = try c.decodeIfPresent(Bool.self, forKey: .ptyAttach) ?? false
    }
}

struct EdgeProviderInfo: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let available: Bool
    let detail: String?
    let capabilities: EdgeProviderCapabilities

    var displayLabel: String {
        switch id.lowercased() {
        case "agy": "AGY"
        case "codex": "CODEX"
        case "claude": "CLAUDE"
        case "tmux": "TMUX"
        case "herdr": "HERDR"
        default: id.uppercased()
        }
    }
}

// MARK: - Config, Commands, Usage, Diff, Approvals

struct EdgeConfigChoice: Codable, Hashable, Identifiable, Sendable {
    let value: String
    let name: String
    var id: String { value }
}

struct EdgeConfigOption: Codable, Hashable, Identifiable, Sendable {
    static let skipPermissionsID = "skip_permissions"

    let id: String
    let name: String
    let category: String?
    let currentValue: String
    let options: [EdgeConfigChoice]

    var isTruthyValue: Bool {
        let lower = currentValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "on" || lower == "true" || lower == "1" || lower == "yes"
    }

    enum CodingKeys: String, CodingKey {
        case id, name, category
        case currentValue = "current_value"
        case options
    }

    init(id: String, name: String, category: String?, currentValue: String, options: [EdgeConfigChoice] = []) {
        self.id = id
        self.name = name
        self.category = category
        self.currentValue = currentValue
        self.options = options
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        category = try c.decodeIfPresent(String.self, forKey: .category)
        currentValue = try c.decodeIfPresent(String.self, forKey: .currentValue) ?? ""
        options = try c.decodeIfPresent([EdgeConfigChoice].self, forKey: .options) ?? []
    }
}

struct EdgeSlashCommand: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let description: String?
    let argumentHint: String?

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, description
        case argumentHint = "argument_hint"
    }

    var asSlashCommandItem: SlashCommandItem {
        let normalized = name.hasPrefix("/") ? name : "/\(name)"
        return SlashCommandItem(
            command: normalized,
            description: description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            category: "CLI",
            insertsTrailingSpace: !(argumentHint ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }
}

struct EdgeSessionUsage: Codable, Hashable, Sendable {
    let usedTokens: Int64?
    let contextWindow: Int64?
    let inputTokens: Int64?
    let outputTokens: Int64?
    let cachedTokens: Int64?
    let thoughtTokens: Int64?

    enum CodingKeys: String, CodingKey {
        case usedTokens = "used_tokens"
        case contextWindow = "context_window"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
        case thoughtTokens = "thought_tokens"
    }

    var contextUtilization: Double? {
        guard let used = usedTokens, let win = contextWindow, win > 0 else { return nil }
        return min(1.0, max(0.0, Double(used) / Double(win)))
    }
}

struct EdgeDiffContent: Codable, Hashable, Sendable {
    let path: String
    let oldText: String?
    let newText: String?

    enum CodingKeys: String, CodingKey {
        case path
        case oldText = "old_text"
        case newText = "new_text"
    }
}

struct EdgeApprovalOption: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let label: String
    let kind: String?
}

struct EdgeApprovalRequest: Codable, Hashable, Identifiable, Sendable {
    let approvalId: String
    let callId: String?
    let kind: String?
    let title: String
    let detail: String?
    let commandPreview: String?
    let diff: EdgeDiffContent?
    let options: [EdgeApprovalOption]
    let createdAt: Date?

    var id: String { approvalId }

    enum CodingKeys: String, CodingKey {
        case approvalId = "approval_id"
        case callId = "call_id"
        case kind, title, detail
        case commandPreview = "command_preview"
        case diff, options
        case createdAt = "created_at"
    }

    init(
        approvalId: String,
        callId: String? = nil,
        kind: String? = nil,
        title: String,
        detail: String? = nil,
        commandPreview: String? = nil,
        diff: EdgeDiffContent? = nil,
        options: [EdgeApprovalOption],
        createdAt: Date? = nil
    ) {
        self.approvalId = approvalId
        self.callId = callId
        self.kind = kind
        self.title = title
        self.detail = detail
        self.commandPreview = commandPreview
        self.diff = diff
        self.options = options
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        approvalId = try c.decode(String.self, forKey: .approvalId)
        callId = try c.decodeIfPresent(String.self, forKey: .callId)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Permission Required"
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        commandPreview = try c.decodeIfPresent(String.self, forKey: .commandPreview)
        diff = try c.decodeIfPresent(EdgeDiffContent.self, forKey: .diff)
        options = try c.decodeIfPresent([EdgeApprovalOption].self, forKey: .options) ?? []
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
    }
}

// MARK: - Session Summary & Detail

enum EdgeSessionStatus: String, Codable, Hashable, Sendable {
    case idle
    case working
    case blocked
    case done
    case error

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self))?.lowercased() ?? "idle"
        self = EdgeSessionStatus(rawValue: raw) ?? .idle
    }

    var herdrStatus: HerdrAgentStatus {
        switch self {
        case .blocked: .blocked
        case .working: .working
        case .done: .done
        case .idle: .idle
        case .error: .blocked
        }
    }
}

struct EdgeSessionSummary: Codable, Hashable, Identifiable, Sendable {
    let id: String // "<provider>:<native_id>"
    let provider: String
    let nativeId: String
    let cwd: String?
    let title: String?
    let status: EdgeSessionStatus
    let active: Bool
    let model: String?
    let mode: String?
    let skipPermissions: Bool
    let pendingApprovals: [EdgeApprovalRequest]
    let usage: EdgeSessionUsage?
    let updatedAt: Date
    let capabilities: EdgeProviderCapabilities

    enum CodingKeys: String, CodingKey {
        case id, provider
        case nativeId = "native_id"
        case cwd, title, status, active, model, mode
        case skipPermissions = "skip_permissions"
        case pendingApprovals = "pending_approvals"
        case usage
        case updatedAt = "updated_at"
        case capabilities
    }

    init(
        id: String,
        provider: String,
        nativeId: String,
        cwd: String? = nil,
        title: String? = nil,
        status: EdgeSessionStatus = .idle,
        active: Bool = false,
        model: String? = nil,
        mode: String? = nil,
        skipPermissions: Bool = false,
        pendingApprovals: [EdgeApprovalRequest] = [],
        usage: EdgeSessionUsage? = nil,
        updatedAt: Date = Date(),
        capabilities: EdgeProviderCapabilities = EdgeProviderCapabilities()
    ) {
        self.id = id
        self.provider = provider
        self.nativeId = nativeId
        self.cwd = cwd
        self.title = title
        self.status = status
        self.active = active
        self.model = model
        self.mode = mode
        self.skipPermissions = skipPermissions
        self.pendingApprovals = pendingApprovals
        self.usage = usage
        self.updatedAt = updatedAt
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "agy"
        nativeId = try c.decodeIfPresent(String.self, forKey: .nativeId) ?? id
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        let decodedStatus = try c.decodeIfPresent(EdgeSessionStatus.self, forKey: .status) ?? .idle
        status = decodedStatus
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? (decodedStatus != .idle)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        skipPermissions = try c.decodeIfPresent(Bool.self, forKey: .skipPermissions) ?? false
        pendingApprovals = try c.decodeIfPresent([EdgeApprovalRequest].self, forKey: .pendingApprovals) ?? []
        usage = try c.decodeIfPresent(EdgeSessionUsage.self, forKey: .usage)
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? Date(timeIntervalSince1970: 0)
        capabilities = try c.decodeIfPresent(EdgeProviderCapabilities.self, forKey: .capabilities) ?? EdgeProviderCapabilities()
    }

    var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        if let project = projectName, !project.isEmpty {
            return project
        }
        return "\(provider.uppercased()) · \(String(nativeId.prefix(8)))"
    }

    var projectName: String? {
        guard let cwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !cwd.isEmpty else { return nil }
        let clean = cwd.hasSuffix("/") && cwd.count > 1 ? String(cwd.dropLast()) : cwd
        let name = URL(fileURLWithPath: clean).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    var providerShortLabel: String {
        switch provider.lowercased() {
        case "agy": "AGY"
        case "codex": "CODEX"
        case "claude": "CLAUDE"
        case "tmux": "TMUX"
        default: provider.uppercased()
        }
    }

    /// Synthesizes a `HerdrAgent` projection so existing SpaceDeck / HQ / Search / Filtering UI
    /// treats native v2 sessions as first-class citizens without duplicating card layout logic.
    func asProjectedAgent() -> HerdrAgent {
        let approvalMsg = pendingApprovals.first.map { req in
            if let cmd = req.commandPreview, !cmd.isEmpty {
                return "\(req.title): \(cmd)"
            }
            return req.title
        }
        return HerdrAgent(
            agent: provider,
            name: displayTitle,
            agentStatus: status.herdrStatus,
            paneId: id,
            tabId: id,
            workspaceId: "native:\(provider)",
            cwd: cwd,
            foregroundCwd: cwd,
            focused: false,
            stateChangeSeq: nil,
            message: approvalMsg,
            terminalId: id,
            agentSession: nil,
            terminalTitle: title,
            terminalTitleStripped: title
        )
    }
}

struct EdgeSessionDetail: Codable, Hashable, Sendable {
    let summary: EdgeSessionSummary
    let configOptions: [EdgeConfigOption]
    let commands: [EdgeSlashCommand]

    enum CodingKeys: String, CodingKey {
        case configOptions = "config_options"
        case commands
    }

    init(summary: EdgeSessionSummary, configOptions: [EdgeConfigOption] = [], commands: [EdgeSlashCommand] = []) {
        self.summary = summary
        self.configOptions = configOptions
        self.commands = commands
    }

    init(from decoder: Decoder) throws {
        summary = try EdgeSessionSummary(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configOptions = try c.decodeIfPresent([EdgeConfigOption].self, forKey: .configOptions) ?? []
        commands = try c.decodeIfPresent([EdgeSlashCommand].self, forKey: .commands) ?? []
    }

    func encode(to encoder: Encoder) throws {
        try summary.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(configOptions, forKey: .configOptions)
        try c.encode(commands, forKey: .commands)
    }
}

// MARK: - Canonical Session Events & Attachments

struct EdgePromptAttachment: Codable, Hashable, Sendable {
    let kind: String // image | audio | file
    let path: String
    let mime: String?

    var wireDict: [String: Any] {
        var d: [String: Any] = ["kind": kind, "path": path]
        if let mime, !mime.isEmpty { d["mime"] = mime }
        return d
    }
}

struct EdgeToolCallEvent: Codable, Hashable, Sendable {
    let callId: String
    let kind: String?
    let name: String?
    let title: String?
    let status: String
    let input: String?
    let output: String?
    let locations: [String]
    let diff: EdgeDiffContent?

    enum CodingKeys: String, CodingKey {
        case callId = "call_id"
        case kind, name, title, status, input, output, locations, diff
    }

    init(
        callId: String,
        kind: String? = nil,
        name: String? = nil,
        title: String? = nil,
        status: String = "in_progress",
        input: String? = nil,
        output: String? = nil,
        locations: [String] = [],
        diff: EdgeDiffContent? = nil
    ) {
        self.callId = callId
        self.kind = kind
        self.name = name
        self.title = title
        self.status = status
        self.input = input
        self.output = output
        self.locations = locations
        self.diff = diff
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        callId = try c.decodeIfPresent(String.self, forKey: .callId) ?? UUID().uuidString
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "in_progress"
        input = try c.decodeIfPresent(String.self, forKey: .input)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        locations = try c.decodeIfPresent([String].self, forKey: .locations) ?? []
        diff = try c.decodeIfPresent(EdgeDiffContent.self, forKey: .diff)
    }
}

struct EdgeEvidenceCheck: Codable, Hashable, Sendable {
    let name: String
    let passed: Bool
    let summary: String?
}

struct EdgeEvidenceArtifact: Codable, Hashable, Sendable {
    let path: String
    let kind: String
    let label: String?
}

struct EdgeEvidenceBundle: Codable, Hashable, Sendable {
    let runId: String?
    let title: String
    let status: String
    let checks: [EdgeEvidenceCheck]
    let previewURLs: [String]
    let artifacts: [EdgeEvidenceArtifact]
    let diffSummary: String?

    enum CodingKeys: String, CodingKey {
        case runId = "run_id"
        case title, status, checks
        case previewURLs = "preview_urls"
        case artifacts
        case diffSummary = "diff_summary"
    }

    init(
        runId: String? = nil,
        title: String,
        status: String = "info",
        checks: [EdgeEvidenceCheck] = [],
        previewURLs: [String] = [],
        artifacts: [EdgeEvidenceArtifact] = [],
        diffSummary: String? = nil
    ) {
        self.runId = runId
        self.title = title
        self.status = status
        self.checks = checks
        self.previewURLs = previewURLs
        self.artifacts = artifacts
        self.diffSummary = diffSummary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runId = try c.decodeIfPresent(String.self, forKey: .runId)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Evidence"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "info"
        checks = try c.decodeIfPresent([EdgeEvidenceCheck].self, forKey: .checks) ?? []
        previewURLs = try c.decodeIfPresent([String].self, forKey: .previewURLs) ?? []
        artifacts = try c.decodeIfPresent([EdgeEvidenceArtifact].self, forKey: .artifacts) ?? []
        diffSummary = try c.decodeIfPresent(String.self, forKey: .diffSummary)
    }
}

struct EdgeSessionMetaUpdate: Codable, Hashable, Sendable {
    let title: String?
    let status: EdgeSessionStatus?
    let model: String?
    let mode: String?
    let skipPermissions: Bool?
    let configOptions: [EdgeConfigOption]?
    let commands: [EdgeSlashCommand]?

    enum CodingKeys: String, CodingKey {
        case title, status, model, mode
        case skipPermissions = "skip_permissions"
        case configOptions = "config_options"
        case commands
    }
}

enum EdgeSessionEventPayload: Equatable, Sendable {
    case userMessage(itemId: String, text: String, attachments: [EdgePromptAttachment])
    case thinkingDelta(itemId: String, delta: String)
    case thinking(itemId: String, text: String)
    case assistantDelta(itemId: String, delta: String)
    case assistantMessage(itemId: String, text: String)
    case toolCall(EdgeToolCallEvent)
    case approvalRequested(EdgeApprovalRequest)
    case approvalResolved(approvalId: String, selectedOptionId: String, outcome: String)
    case usageUpdated(EdgeSessionUsage)
    case sessionMeta(EdgeSessionMetaUpdate)
    case turnCompleted(stopReason: String, error: String?, usage: EdgeSessionUsage?)
    case evidenceAttached(EdgeEvidenceBundle)
    case unknown(String)
}

struct EdgeSessionEvent: Decodable, Equatable, Sendable {
    let sessionId: String
    let seq: UInt64
    let timestamp: Date
    let type: String
    let payload: EdgeSessionEventPayload

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case seq, timestamp, type, payload
    }

    init(
        sessionId: String,
        seq: UInt64,
        timestamp: Date = Date(),
        type: String,
        payload: EdgeSessionEventPayload
    ) {
        self.sessionId = sessionId
        self.seq = seq
        self.timestamp = timestamp
        self.type = type
        self.payload = payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        seq = try c.decodeIfPresent(UInt64.self, forKey: .seq) ?? 0
        timestamp = (try? c.decodeIfPresent(Date.self, forKey: .timestamp)) ?? Date()
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "unknown"

        switch type {
        case "user_message":
            struct P: Decodable {
                let item_id: String?
                let text: String?
                let attachments: [EdgePromptAttachment]?
            }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .userMessage(itemId: p.item_id ?? "u-\(seq)", text: p.text ?? "", attachments: p.attachments ?? [])

        case "thinking_delta":
            struct P: Decodable { let item_id: String?; let delta: String? }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .thinkingDelta(itemId: p.item_id ?? "t-\(seq)", delta: p.delta ?? "")

        case "thinking":
            struct P: Decodable { let item_id: String?; let text: String?; let delta: String? }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .thinking(itemId: p.item_id ?? "t-\(seq)", text: p.text ?? p.delta ?? "")

        case "assistant_delta":
            struct P: Decodable { let item_id: String?; let delta: String? }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .assistantDelta(itemId: p.item_id ?? "a-\(seq)", delta: p.delta ?? "")

        case "assistant_message":
            struct P: Decodable { let item_id: String?; let text: String?; let delta: String? }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .assistantMessage(itemId: p.item_id ?? "a-\(seq)", text: p.text ?? p.delta ?? "")

        case "tool_call":
            let tc = try c.decode(EdgeToolCallEvent.self, forKey: .payload)
            payload = .toolCall(tc)

        case "approval_requested":
            let req = try c.decode(EdgeApprovalRequest.self, forKey: .payload)
            payload = .approvalRequested(req)

        case "approval_resolved":
            struct P: Decodable {
                let approval_id: String?
                let selected_option_id: String?
                let outcome: String?
            }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .approvalResolved(
                approvalId: p.approval_id ?? "",
                selectedOptionId: p.selected_option_id ?? "",
                outcome: p.outcome ?? "selected"
            )

        case "usage_updated":
            let u = try c.decode(EdgeSessionUsage.self, forKey: .payload)
            payload = .usageUpdated(u)

        case "session_meta":
            let m = try c.decode(EdgeSessionMetaUpdate.self, forKey: .payload)
            payload = .sessionMeta(m)

        case "turn_completed":
            struct P: Decodable {
                let stop_reason: String?
                let error: String?
                let usage: EdgeSessionUsage?
            }
            let p = try c.decode(P.self, forKey: .payload)
            payload = .turnCompleted(stopReason: p.stop_reason ?? "end_turn", error: p.error, usage: p.usage)

        case "evidence_attached":
            let b = try c.decode(EdgeEvidenceBundle.self, forKey: .payload)
            payload = .evidenceAttached(b)

        default:
            payload = .unknown(type)
        }
    }
}

struct EdgeSubscribeResult: Decodable, Sendable {
    let session: EdgeSessionDetail
    let snapshotSeq: UInt64
    let events: [EdgeSessionEvent]
    let truncated: Bool

    enum CodingKeys: String, CodingKey {
        case session
        case snapshotSeq = "snapshot_seq"
        case events
        case truncated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decode(EdgeSessionDetail.self, forKey: .session)
        snapshotSeq = try c.decodeIfPresent(UInt64.self, forKey: .snapshotSeq) ?? 0
        events = try c.decodeIfPresent([EdgeSessionEvent].self, forKey: .events) ?? []
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

// MARK: - V2 Approval Action Encoding (Bridges TEInteractivePanelCard → Native RPC)

enum EdgeV2ApprovalKey {
    private static let prefix = "sonde_v2_approval:"

    static func encode(approvalId: String, optionId: String) -> String {
        "\(prefix)\(approvalId):\(optionId)"
    }

    static func decode(_ key: String) -> (approvalId: String, optionId: String)? {
        guard key.hasPrefix(prefix) else { return nil }
        let rest = key.dropFirst(prefix.count)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let approvalId = String(rest[..<colon])
        let optionId = String(rest[rest.index(after: colon)...])
        guard !approvalId.isEmpty, !optionId.isEmpty else { return nil }
        return (approvalId, optionId)
    }
}
