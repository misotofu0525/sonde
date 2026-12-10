import Foundation

// MARK: - Supported Herdr Agent Kinds

enum HerdrAgentKind: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case agy
    case claude
    case codex
    case gemini
    case opencode
    case grok
    case cursor
    case pi
    case amp
    case copilot
    case kimi
    case kiro
    case qwen
    case cline
    case droid

    var id: String { rawValue }

    static let primaryKinds: [HerdrAgentKind] = [.agy, .claude, .codex, .gemini]
    static let extendedKinds: [HerdrAgentKind] = allCases.filter { !primaryKinds.contains($0) }

    var isPrimary: Bool {
        Self.primaryKinds.contains(self)
    }

    var displayCode: String {
        switch self {
        case .agy: "AGY"
        case .claude: "CLAUDE"
        case .codex: "CODEX"
        case .gemini: "GEMINI"
        case .opencode: "OPENCODE"
        case .grok: "GROK"
        case .cursor: "CURSOR"
        case .pi: "PI"
        case .amp: "AMP"
        case .copilot: "COPILOT"
        case .kimi: "KIMI"
        case .kiro: "KIRO"
        case .qwen: "QWEN"
        case .cline: "CLINE"
        case .droid: "DROID"
        }
    }

    var displayTitle: String {
        switch self {
        case .agy: "Antigravity"
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .gemini: "Gemini CLI"
        case .opencode: "OpenCode"
        case .grok: "Grok CLI"
        case .cursor: "Cursor Agent"
        case .pi: "Pi"
        case .amp: "Amp"
        case .copilot: "Copilot CLI"
        case .kimi: "Kimi CLI"
        case .kiro: "Kiro CLI"
        case .qwen: "Qwen Code"
        case .cline: "Cline"
        case .droid: "Droid"
        }
    }

    var supportsModelFlag: Bool {
        switch self {
        case .agy, .claude, .codex, .gemini: true
        default: false
        }
    }

    var modelPlaceholder: String {
        switch self {
        case .claude: "opus / sonnet / haiku"
        case .codex: "gpt-5.4 / o3 / ..."
        case .agy: "留空使用默认模型"
        case .gemini: "gemini-2.5-pro / ..."
        default: "留空使用默认模型"
        }
    }

    var modelSuggestions: [String] {
        switch self {
        case .claude: ["opus", "sonnet", "haiku"]
        case .codex: ["gpt-5.4", "gpt-5.4-mini"]
        case .agy: []
        case .gemini: ["gemini-2.5-pro", "gemini-2.5-flash"]
        default: []
        }
    }
}

// MARK: - Curated Per-CLI Launch Parameters

struct AgentLaunchChoice: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let args: [String]
    var isDangerous: Bool = false
}

struct AgentLaunchToggleSpec: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let detail: String
    let args: [String]
    var isDangerous: Bool = false
}

enum AgentLaunchCatalog {
    static func modeChoices(for kind: HerdrAgentKind) -> (title: String, choices: [AgentLaunchChoice])? {
        switch kind {
        case .claude:
            return (
                "PERMISSION MODE",
                [
                    AgentLaunchChoice(id: "default", label: "DEFAULT", args: []),
                    AgentLaunchChoice(id: "auto", label: "AUTO", args: ["--permission-mode", "auto"]),
                    AgentLaunchChoice(id: "acceptEdits", label: "ACCEPT EDITS", args: ["--permission-mode", "acceptEdits"]),
                    AgentLaunchChoice(id: "plan", label: "PLAN", args: ["--permission-mode", "plan"]),
                    AgentLaunchChoice(id: "bypass", label: "SKIP PERMS", args: ["--dangerously-skip-permissions"], isDangerous: true),
                ]
            )
        case .codex:
            return (
                "APPROVAL / SANDBOX",
                [
                    AgentLaunchChoice(id: "default", label: "DEFAULT", args: []),
                    AgentLaunchChoice(id: "auto", label: "AUTO REVIEW", args: ["--approve-for-me"]),
                    AgentLaunchChoice(id: "workspace", label: "WORKSPACE", args: ["--sandbox", "workspace-write"]),
                    AgentLaunchChoice(id: "readonly", label: "READ-ONLY", args: ["--sandbox", "read-only"]),
                    AgentLaunchChoice(id: "yolo", label: "YOLO", args: ["--dangerously-bypass-approvals-and-sandbox"], isDangerous: true),
                ]
            )
        case .agy:
            return (
                "EXECUTION MODE",
                [
                    AgentLaunchChoice(id: "default", label: "DEFAULT", args: []),
                    AgentLaunchChoice(id: "auto", label: "AUTO", args: ["--mode", "auto"]),
                    AgentLaunchChoice(id: "accept-edits", label: "ACCEPT EDITS", args: ["--mode", "accept-edits"]),
                    AgentLaunchChoice(id: "plan", label: "PLAN", args: ["--mode", "plan"]),
                ]
            )
        case .gemini:
            return (
                "APPROVAL MODE",
                [
                    AgentLaunchChoice(id: "default", label: "DEFAULT", args: []),
                    AgentLaunchChoice(id: "auto_edit", label: "AUTO EDIT", args: ["--approval-mode", "auto_edit"]),
                    AgentLaunchChoice(id: "plan", label: "PLAN", args: ["--approval-mode", "plan"]),
                    AgentLaunchChoice(id: "yolo", label: "YOLO", args: ["--yolo"], isDangerous: true),
                ]
            )
        default:
            return nil
        }
    }

    static func effortChoices(for kind: HerdrAgentKind) -> (title: String, choices: [AgentLaunchChoice])? {
        switch kind {
        case .claude:
            return (
                "EFFORT",
                [
                    AgentLaunchChoice(id: "default", label: "AUTO", args: []),
                    AgentLaunchChoice(id: "low", label: "LOW", args: ["--effort", "low"]),
                    AgentLaunchChoice(id: "medium", label: "MED", args: ["--effort", "medium"]),
                    AgentLaunchChoice(id: "high", label: "HIGH", args: ["--effort", "high"]),
                    AgentLaunchChoice(id: "xhigh", label: "XHIGH", args: ["--effort", "xhigh"]),
                    AgentLaunchChoice(id: "max", label: "MAX", args: ["--effort", "max"]),
                ]
            )
        case .agy:
            return (
                "EFFORT",
                [
                    AgentLaunchChoice(id: "default", label: "AUTO", args: []),
                    AgentLaunchChoice(id: "low", label: "LOW", args: ["--effort", "low"]),
                    AgentLaunchChoice(id: "medium", label: "MED", args: ["--effort", "medium"]),
                    AgentLaunchChoice(id: "high", label: "HIGH", args: ["--effort", "high"]),
                    AgentLaunchChoice(id: "xhigh", label: "XHIGH", args: ["--effort", "xhigh"]),
                    AgentLaunchChoice(id: "max", label: "MAX", args: ["--effort", "max"]),
                ]
            )
        case .codex:
            return (
                "REASONING EFFORT",
                [
                    AgentLaunchChoice(id: "default", label: "AUTO", args: []),
                    AgentLaunchChoice(id: "low", label: "LOW", args: ["-c", "model_reasoning_effort=low"]),
                    AgentLaunchChoice(id: "medium", label: "MED", args: ["-c", "model_reasoning_effort=medium"]),
                    AgentLaunchChoice(id: "high", label: "HIGH", args: ["-c", "model_reasoning_effort=high"]),
                    AgentLaunchChoice(id: "xhigh", label: "XHIGH", args: ["-c", "model_reasoning_effort=xhigh"]),
                ]
            )
        default:
            return nil
        }
    }

    static func toggles(for kind: HerdrAgentKind) -> [AgentLaunchToggleSpec] {
        switch kind {
        case .claude:
            return [
                AgentLaunchToggleSpec(id: "continue", label: "CONTINUE", detail: "续接当前目录最近一次对话 (-c)", args: ["--continue"]),
                AgentLaunchToggleSpec(id: "worktree", label: "WORKTREE", detail: "新建独立 Git Worktree (-w)", args: ["--worktree"]),
                AgentLaunchToggleSpec(id: "chrome", label: "CHROME", detail: "启用 Claude in Chrome", args: ["--chrome"]),
            ]
        case .codex:
            return [
                AgentLaunchToggleSpec(id: "search", label: "WEB SEARCH", detail: "启用联网搜索 (--search)", args: ["--search"]),
                AgentLaunchToggleSpec(id: "worktree", label: "WORKTREE", detail: "新建托管 Git Worktree", args: ["--worktree"]),
                AgentLaunchToggleSpec(id: "no-alt-screen", label: "INLINE", detail: "禁用全屏缓冲以保留终端滚动 (--no-alt-screen)", args: ["--no-alt-screen"]),
            ]
        case .agy:
            return [
                AgentLaunchToggleSpec(id: "skip-perms", label: "SKIP PERMS", detail: "自动批准所有工具权限请求", args: ["--dangerously-skip-permissions"], isDangerous: true),
                AgentLaunchToggleSpec(id: "continue", label: "CONTINUE", detail: "续接最近一次对话 (-c)", args: ["--continue"]),
                AgentLaunchToggleSpec(id: "sandbox", label: "SANDBOX", detail: "在受限终端沙箱中运行", args: ["--sandbox"]),
                AgentLaunchToggleSpec(id: "remote-agent", label: "REMOTE", detail: "启用 Remote Agent 模式", args: ["--remote-agent"]),
            ]
        case .gemini:
            return [
                AgentLaunchToggleSpec(id: "sandbox", label: "SANDBOX", detail: "在沙箱中运行 (-s)", args: ["--sandbox"]),
                AgentLaunchToggleSpec(id: "skip-trust", label: "SKIP TRUST", detail: "跳过工作区信任确认", args: ["--skip-trust"]),
                AgentLaunchToggleSpec(id: "resume", label: "RESUME", detail: "恢复最近一次会话 (--resume latest)", args: ["--resume", "latest"]),
            ]
        default:
            return []
        }
    }
}

// MARK: - Launch Options & Request

struct AgentLaunchOptions: Hashable, Sendable {
    var modeChoiceID: String = "default"
    var effortChoiceID: String = "default"
    var enabledToggleIDs: Set<String> = []
    var model: String = ""
    var extraArgsText: String = ""

    func resolvedArguments(for kind: HerdrAgentKind) -> [String] {
        var args: [String] = []

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind.supportsModelFlag, !trimmedModel.isEmpty {
            args.append("--model")
            args.append(trimmedModel)
        }

        if let modeGroup = AgentLaunchCatalog.modeChoices(for: kind),
           let selected = modeGroup.choices.first(where: { $0.id == modeChoiceID }) {
            args.append(contentsOf: selected.args)
        }

        if let effortGroup = AgentLaunchCatalog.effortChoices(for: kind),
           let selected = effortGroup.choices.first(where: { $0.id == effortChoiceID }) {
            args.append(contentsOf: selected.args)
        }

        for toggle in AgentLaunchCatalog.toggles(for: kind) where enabledToggleIDs.contains(toggle.id) {
            args.append(contentsOf: toggle.args)
        }

        let extra = AgentLaunchCommandBuilder.tokenizeArguments(extraArgsText)
        args.append(contentsOf: extra)

        return args
    }
}

enum AgentLaunchPlacement: Hashable, Sendable {
    case newTab(workspaceId: String, workspaceLabel: String)
    case newWorkspace
}

struct AgentLaunchRequest: Sendable {
    let machine: MachineProfile
    let kind: HerdrAgentKind
    let directory: String
    let createDirectoryIfMissing: Bool
    let placement: AgentLaunchPlacement
    let agentName: String
    let args: [String]
    var initialPrompt: String? = nil
}

struct AgentLaunchContext: Identifiable, Hashable, Sendable {
    let id = UUID()
    let preselectedMachineID: UUID?
    let preselectedWorkspaceID: String?
    let preselectedDirectory: String?

    init(
        machineID: UUID? = nil,
        workspaceID: String? = nil,
        directory: String? = nil
    ) {
        self.preselectedMachineID = machineID
        self.preselectedWorkspaceID = workspaceID
        self.preselectedDirectory = directory
    }
}

// MARK: - Name Validation & Generation

enum AgentLaunchNameGenerator {
    /// Herdr requires live agent names to match `^[a-z][a-z0-9_-]{0,31}$`.
    static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 32 else { return false }
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first, first >= "a" && first <= "z" else { return false }
        for scalar in scalars.dropFirst() {
            let ok = (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
            if !ok { return false }
        }
        return true
    }

    static func sanitize(_ raw: String, fallbackPrefix: String = "agent") -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var prevSep = false
        for ch in lower {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
                out.append(ch)
                prevSep = false
            } else if ch == "-" || ch == "_" || ch == " " || ch == "." || ch == "/" {
                if !out.isEmpty && !prevSep {
                    out.append("-")
                    prevSep = true
                }
            }
        }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        if out.isEmpty {
            return String(fallbackPrefix.prefix(32))
        }
        if let first = out.unicodeScalars.first, !(first >= "a" && first <= "z") {
            out = "\(fallbackPrefix)-\(out)"
        }
        if out.count > 32 {
            out = String(out.prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        }
        return out.isEmpty ? String(fallbackPrefix.prefix(32)) : out
    }

    static func generateUnique(
        kind: HerdrAgentKind,
        directory: String,
        existingNames: Set<String>
    ) -> String {
        let dirName = directoryBasename(from: directory)
        let baseRaw: String
        if let dirName, !dirName.isEmpty {
            baseRaw = "\(kind.rawValue)-\(dirName)"
        } else {
            baseRaw = kind.rawValue
        }
        let base = sanitize(baseRaw, fallbackPrefix: kind.rawValue)
        let lowerExisting = Set(existingNames.map { $0.lowercased() })
        if !lowerExisting.contains(base) {
            return base
        }
        for n in 2...99 {
            let suffix = "-\(n)"
            let trimmedBase = String(base.prefix(32 - suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
            let candidate = (trimmedBase.isEmpty ? kind.rawValue : trimmedBase) + suffix
            if !lowerExisting.contains(candidate) {
                return candidate
            }
        }
        return "\(kind.rawValue)-\(Int.random(in: 100...999))"
    }

    static func directoryBasename(from path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty || trimmed == "~" { return nil }
        let parts = trimmed.split(separator: "/")
        guard let last = parts.last, last != "~" else { return nil }
        return String(last)
    }
}

// MARK: - Herdr Launch Command Builder & Response Decoders

struct RemoteDirectoryListing: Sendable, Equatable {
    let resolvedPath: String
    let subdirectories: [String]
}

struct HerdrTabCreatedResponse: Codable, Sendable {
    let id: String?
    let result: ResultBody?
    let error: HerdrRPCError?

    struct ResultBody: Codable, Sendable {
        let type: String?
        let tab: HerdrTab
        let rootPane: HerdrPane

        enum CodingKeys: String, CodingKey {
            case type
            case tab
            case rootPane = "root_pane"
        }
    }
}

struct HerdrWorkspaceCreatedResponse: Codable, Sendable {
    let id: String?
    let result: ResultBody?
    let error: HerdrRPCError?

    struct ResultBody: Codable, Sendable {
        let type: String?
        let workspace: HerdrWorkspace
        let tab: HerdrTab
        let rootPane: HerdrPane

        enum CodingKeys: String, CodingKey {
            case type
            case workspace
            case tab
            case rootPane = "root_pane"
        }
    }
}

struct HerdrAgentStartedResponse: Codable, Sendable {
    let id: String?
    let result: ResultBody?
    let error: HerdrRPCError?

    struct ResultBody: Codable, Sendable {
        let type: String?
        let agent: HerdrAgent
        let argv: [String]?
    }
}

struct HerdrGenericErrorEnvelope: Codable, Sendable {
    let error: HerdrRPCError?
}

enum AgentLaunchCommandBuilder {
    static let exitCodeMarker = "__SONDE_RC__="
    static let pwdMarker = "__SONDE_PWD__="
    static let errMarker = "__SONDE_ERR__="

    /// Converts a user-supplied path (`~`, `~/workspace/app`, `/opt/foo bar`) into a safe POSIX shell expression.
    static func shellPathExpression(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "~" {
            return "\"$HOME\""
        }
        if trimmed.hasPrefix("~/") {
            let suffix = String(trimmed.dropFirst(2))
            if suffix.isEmpty { return "\"$HOME\"" }
            return "\"$HOME/\"\(ShellEscaping.quote(suffix))"
        }
        return ShellEscaping.quote(trimmed)
    }

    /// Formats an absolute path compactly using `~/` when under the machine's remote home directory.
    static func displayPath(_ rawPath: String, remoteHome: String?) -> String {
        guard let home = remoteHome?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
              !home.isEmpty else {
            return rawPath
        }
        let normalizedHome = "/" + home
        if rawPath == normalizedHome { return "~" }
        if rawPath.hasPrefix(normalizedHome + "/") {
            return "~" + String(rawPath.dropFirst(normalizedHome.count))
        }
        return rawPath
    }

    /// Parses a free-form CLI argument string with shell-like single/double quote and backslash handling.
    static func tokenizeArguments(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var hasContent = false
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaping = false

        for ch in input {
            if escaping {
                current.append(ch)
                hasContent = true
                escaping = false
                continue
            }
            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                    hasContent = true
                }
                continue
            }
            if inDoubleQuote {
                if ch == "\"" {
                    inDoubleQuote = false
                } else if ch == "\\" {
                    escaping = true
                } else {
                    current.append(ch)
                    hasContent = true
                }
                continue
            }
            switch ch {
            case "\\":
                escaping = true
            case "'":
                inSingleQuote = true
                hasContent = true
            case "\"":
                inDoubleQuote = true
                hasContent = true
            case " ", "\t", "\n", "\r":
                if hasContent {
                    tokens.append(current)
                    current = ""
                    hasContent = false
                }
            default:
                current.append(ch)
                hasContent = true
            }
        }
        if hasContent {
            tokens.append(current)
        }
        return tokens
    }

    /// Wraps a command so both stdout & stderr and the exact exit code are preserved across Citadel `executeCommand`.
    static func wrapCapturingExitCode(_ command: String) -> String {
        "out=$({ \(command); } 2>&1); rc=$?; printf '\(exitCodeMarker)%d\\n%s' \"$rc\" \"$out\""
    }

    static func parseWrappedOutput(_ raw: String) -> (exitCode: Int, body: String) {
        guard raw.hasPrefix(exitCodeMarker) else {
            return (0, raw)
        }
        let afterPrefix = raw.dropFirst(exitCodeMarker.count)
        if let nl = afterPrefix.firstIndex(of: "\n") {
            let code = Int(afterPrefix[..<nl].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
            let body = String(afterPrefix[afterPrefix.index(after: nl)...])
            return (code, body)
        }
        let code = Int(afterPrefix.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        return (code, "")
    }

    static func decodeRPCError(from body: String) -> HerdrRPCError? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let env = try? JSONDecoder().decode(HerdrGenericErrorEnvelope.self, from: data),
           let err = env.error {
            return err
        }
        // Sometimes stderr has a JSON object on the last line
        for line in trimmed.split(separator: "\n").reversed() {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("{"), let data = s.data(using: .utf8),
               let env = try? JSONDecoder().decode(HerdrGenericErrorEnvelope.self, from: data),
               let err = env.error {
                return err
            }
        }
        return nil
    }

    static func ensureDirectoryCommand(path: String, createIfMissing: Bool) -> String {
        let expr = shellPathExpression(path)
        if createIfMissing {
            return wrapCapturingExitCode("mkdir -p \(expr) && cd \(expr) && pwd -P")
        }
        return wrapCapturingExitCode("if [ -d \(expr) ]; then cd \(expr) && pwd -P; else printf 'DIRECTORY_NOT_FOUND'; exit 44; fi")
    }

    static func createWorkspaceCommand(herdr: String, cwd: String, label: String?) -> String {
        var cmd = "\(herdr) workspace create --cwd \(shellPathExpression(cwd))"
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            cmd += " --label \(ShellEscaping.quote(label))"
        }
        cmd += " --no-focus"
        return wrapCapturingExitCode(cmd)
    }

    static func createTabCommand(herdr: String, workspaceId: String, cwd: String, label: String?) -> String {
        var cmd = "\(herdr) tab create --workspace \(ShellEscaping.quote(workspaceId)) --cwd \(shellPathExpression(cwd))"
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            cmd += " --label \(ShellEscaping.quote(label))"
        }
        cmd += " --no-focus"
        return wrapCapturingExitCode(cmd)
    }

    static func startAgentCommand(
        herdr: String,
        name: String,
        kind: HerdrAgentKind,
        paneId: String,
        timeoutMs: Int = 25_000,
        args: [String]
    ) -> String {
        var cmd = "\(herdr) agent start \(ShellEscaping.quote(name)) --kind \(ShellEscaping.quote(kind.rawValue)) --pane \(ShellEscaping.quote(paneId)) --timeout \(timeoutMs)"
        if !args.isEmpty {
            let quoted = args.map(ShellEscaping.quote).joined(separator: " ")
            cmd += " -- \(quoted)"
        }
        return wrapCapturingExitCode(cmd)
    }

    static func closePaneCommand(herdr: String, paneId: String) -> String {
        "\(herdr) pane close \(ShellEscaping.quote(paneId)) >/dev/null 2>&1 || true"
    }

    static func listDirectoriesCommand(path: String) -> String {
        let expr = shellPathExpression(path)
        return "d=\(expr); resolved=$(cd \"$d\" 2>/dev/null && pwd -P) || { printf '\(errMarker)NOT_FOUND\\n'; exit 0; }; printf '\(pwdMarker)%s\\n' \"$resolved\"; count=0; for e in \"$resolved\"/*; do [ -d \"$e\" ] || continue; printf '%s\\n' \"${e##*/}\"; count=$((count+1)); [ \"$count\" -ge 200 ] && break; done"
    }

    static func parseDirectoryListing(_ raw: String) throws -> RemoteDirectoryListing {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first else {
            throw CollieSSHError.emptyOutput
        }
        if first.hasPrefix(errMarker) {
            throw CollieSSHError.commandFailed("远端目录不存在或无法访问。")
        }
        guard first.hasPrefix(pwdMarker) else {
            throw CollieSSHError.commandFailed("无法读取远端目录列表。")
        }
        let resolved = String(first.dropFirst(pwdMarker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let subdirs = lines.dropFirst()
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return RemoteDirectoryListing(resolvedPath: resolved, subdirectories: subdirs)
    }

    static func previewCommandLine(kind: HerdrAgentKind, args: [String]) -> String {
        guard !args.isEmpty else { return kind.rawValue }
        let formatted = args.map { arg -> String in
            if arg.contains(where: { $0.isWhitespace || $0 == "'" || $0 == "\"" }) {
                return ShellEscaping.quote(arg)
            }
            return arg
        }
        return ([kind.rawValue] + formatted).joined(separator: " ")
    }
}

// MARK: - Recent Launch Directories Persistence

enum RecentLaunchDirsStore {
    private static let key = "collie.recentLaunchDirs"
    private static let lastKindKey = "collie.lastLaunchAgentKind"
    private static let maxPerMachine = 8

    static func recentDirs(for machineID: UUID) -> [String] {
        guard let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] else {
            return []
        }
        return dict[machineID.uuidString] ?? []
    }

    static func record(_ path: String, for machineID: UUID) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: key) as? [String: [String]]) ?? [:]
        var list = dict[machineID.uuidString] ?? []
        list.removeAll { $0 == trimmed }
        list.insert(trimmed, at: 0)
        if list.count > maxPerMachine {
            list = Array(list.prefix(maxPerMachine))
        }
        dict[machineID.uuidString] = list
        UserDefaults.standard.set(dict, forKey: key)
    }

    static var lastKind: HerdrAgentKind {
        get {
            guard let raw = UserDefaults.standard.string(forKey: lastKindKey),
                  let kind = HerdrAgentKind(rawValue: raw) else {
                return .claude
            }
            return kind
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: lastKindKey)
        }
    }
}
