import Foundation

enum AgentCLIProfile: String, CaseIterable, Hashable, Sendable {
    case antigravity
    case claude
    case codex
    case grok
    case gemini
    case generic

    var displayCode: String {
        switch self {
        case .antigravity: "AGY"
        case .claude: "CLAUDE"
        case .codex: "CODEX"
        case .grok: "GROK"
        case .gemini: "GEMINI"
        case .generic: "AGENT"
        }
    }

    static func detect(from rawIdentifier: String?) -> AgentCLIProfile {
        guard let raw = rawIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return .generic
        }
        if raw == "agy" || raw.contains("antigravity") {
            return .antigravity
        }
        if raw.contains("claude") {
            return .claude
        }
        if raw.contains("codex") {
            return .codex
        }
        if raw.contains("grok") {
            return .grok
        }
        if raw.contains("gemini") {
            return .gemini
        }
        return .generic
    }
}

struct SlashCommandItem: Identifiable, Hashable, Sendable {
    let command: String
    let description: String
    let category: String
    let insertsTrailingSpace: Bool

    var id: String { command }
}

enum SlashCommandCatalog {
    /// Authoritative Antigravity CLI (`agy`) slash commands (from antigravity.google/docs/cli/reference.md).
    static let antigravityCommands: [SlashCommandItem] = [
        SlashCommandItem(command: "/plan", description: "探索代码并起草可审阅的实现方案", category: "PLAN", insertsTrailingSpace: true),
        SlashCommandItem(command: "/compact", description: "总结上下文生成检查点，释放窗口", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/clear", description: "清空终端并重置当前对话（/new）", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/goal", description: "设定目标后自主持续执行直至验证完成", category: "REASON", insertsTrailingSpace: true),
        SlashCommandItem(command: "/boost", description: "多视角深度思考与严格验证模式", category: "REASON", insertsTrailingSpace: true),
        SlashCommandItem(command: "/grill-me", description: "逐题交互式追问，对齐关键设计决策", category: "PLAN", insertsTrailingSpace: true),
        SlashCommandItem(command: "/btw", description: "后台顺手问旁支问题，不打断主线", category: "UTIL", insertsTrailingSpace: true),
        SlashCommandItem(command: "/diff", description: "打开交互式 Diff 查看改动与提交", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/context", description: "打开上下文占用可视化面板", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/model", description: "切换默认推理模型或单轮指定模型", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/effort", description: "查看或调整推理深度（low–max）", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/browser", description: "派发浏览器子代理进行网页调试与验证", category: "TOOLS", insertsTrailingSpace: true),
        SlashCommandItem(command: "/swarm", description: "启动共享看板的多代理协作 Swarm", category: "REASON", insertsTrailingSpace: true),
        SlashCommandItem(command: "/teamwork", description: "启动长程多代理协作团队", category: "REASON", insertsTrailingSpace: true),
        SlashCommandItem(command: "/schedule", description: "设置一次性定时器或 Cron 周期任务", category: "TOOLS", insertsTrailingSpace: true),
        SlashCommandItem(command: "/learn", description: "将本轮纠偏沉淀为持久化规则或技能", category: "TOOLS", insertsTrailingSpace: true),
        SlashCommandItem(command: "/resume", description: "打开历史会话选择器切换线程", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/fork", description: "从当前线程分叉出一条并行会话", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/rewind", description: "回滚对话历史到之前的某条消息", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/agents", description: "打开代理管理面板监控后台子代理", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/tasks", description: "打开任务面板查看后台 Shell 日志", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/skills", description: "浏览或重载已加载的 Agent Skills", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/mcp", description: "打开 MCP 服务管理面板", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/artifact", description: "打开 Artifact 审阅面板", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/codesearch", description: "打开交互式工作区代码搜索", category: "UTIL", insertsTrailingSpace: true),
        SlashCommandItem(command: "/usage", description: "查看当前模型配额用量（/quota）", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/copy", description: "复制最近一条回复内容", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/config", description: "打开交互式设置编辑器（/settings）", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/permissions", description: "管理工具执行权限设置", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/help", description: "查看 Antigravity CLI 全部指令与快捷键", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/exit", description: "退出 Antigravity CLI 会话（/quit）", category: "CORE", insertsTrailingSpace: false),
    ]

    static let claudeCommands: [SlashCommandItem] = [
        SlashCommandItem(command: "/compact", description: "压缩上下文，释放对话窗口", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/clear", description: "清空当前会话历史", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/plan", description: "切换至 Plan 模式先规划再执行", category: "PLAN", insertsTrailingSpace: true),
        SlashCommandItem(command: "/review", description: "审查当前代码改动与潜在问题", category: "WORKFLOW", insertsTrailingSpace: false),
        SlashCommandItem(command: "/diff", description: "查看工作区改动与提交差异", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/model", description: "切换当前 Claude 模型", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/effort", description: "调整推理深度（low / medium / high / xhigh / max）", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/fast", description: "切换快速输出模式", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/status", description: "查看版本、模型与账号状态", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/usage", description: "查看当前会话与每周限额用量", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/config", description: "打开交互式 Claude Code 设置面板", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/stats", description: "查看历史活跃热力图与 Token 统计", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/context", description: "查看上下文 Token 占用明细", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/cost", description: "查看本次会话 Token 用量与费用", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/resume", description: "恢复之前的 Claude 会话", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/memory", description: "查看或编辑 CLAUDE.md 与记忆", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/mcp", description: "查看 MCP 服务连接状态", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/permissions", description: "查看或修改工具权限规则", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/hooks", description: "查看当前生效的 Hooks", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/doctor", description: "诊断 Claude Code 安装与环境", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/init", description: "为当前仓库初始化 CLAUDE.md", category: "WORKFLOW", insertsTrailingSpace: false),
        SlashCommandItem(command: "/add-dir", description: "为本次会话添加工作目录", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/background", description: "把当前会话转到后台继续", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/branch", description: "从当前对话分出一条分支", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/rewind", description: "回退到之前的对话或代码状态", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/rename", description: "重命名当前会话", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/export", description: "导出当前对话", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/copy", description: "复制上一条回复", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/btw", description: "顺带问一个问题，不打断主线", category: "CORE", insertsTrailingSpace: true),
        SlashCommandItem(command: "/tasks", description: "查看后台任务", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/skills", description: "查看可用 Skills", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/code-review", description: "审查当前 diff", category: "WORKFLOW", insertsTrailingSpace: true),
        SlashCommandItem(command: "/autocompact", description: "设置自动压缩的触发阈值", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/theme", description: "切换终端配色", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/changelog", description: "查看版本更新记录", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/letter", description: "打开 Claude Code 团队来信", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/snow", description: "开关启动页雪花动画", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/help", description: "查看 Claude Code 帮助信息", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/exit", description: "退出 Claude Code", category: "CORE", insertsTrailingSpace: false),
    ]

    static let codexCommands: [SlashCommandItem] = [
        SlashCommandItem(command: "/compact", description: "压缩当前上下文总结历史", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/new", description: "在当前窗口开启全新对话", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/model", description: "选择模型与推理力度", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/approvals", description: "调整命令执行审批与沙箱模式", category: "CONFIG", insertsTrailingSpace: false),
        SlashCommandItem(command: "/review", description: "审查当前改动、分支或提交", category: "WORKFLOW", insertsTrailingSpace: true),
        SlashCommandItem(command: "/diff", description: "查看当前 git diff 变更", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/status", description: "查看当前会话配置与 Token 用量", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/mention", description: "附加工作区文件到当前提示词", category: "TOOLS", insertsTrailingSpace: true),
        SlashCommandItem(command: "/mcp", description: "列出已配置的 MCP 工具", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/init", description: "为项目生成 AGENTS.md", category: "WORKFLOW", insertsTrailingSpace: false),
        SlashCommandItem(command: "/resume", description: "恢复历史 Codex 会话", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/fork", description: "分叉当前会话继续探索", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/undo", description: "撤销最近一轮文件改动", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/quit", description: "退出 Codex CLI", category: "CORE", insertsTrailingSpace: false),
    ]

    static let grokCommands: [SlashCommandItem] = [
        SlashCommandItem(command: "/compact", description: "压缩上下文释放窗口", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/clear", description: "清空当前会话", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/new", description: "新建对话会话", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/model", description: "切换当前 Grok 模型", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/status", description: "查看会话与连接状态", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/context", description: "查看上下文占用情况", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/memory", description: "查看会话记忆", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/mcp", description: "查看 MCP 服务状态", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/skills", description: "列出可用 Skills", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/help", description: "查看帮助与指令列表", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/exit", description: "退出 Grok CLI", category: "CORE", insertsTrailingSpace: false),
    ]

    static let geminiCommands: [SlashCommandItem] = [
        SlashCommandItem(command: "/compress", description: "压缩对话历史节省上下文", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/clear", description: "清空终端与当前上下文", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/chat", description: "保存或恢复对话检查点", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/model", description: "切换当前 Gemini 模型", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/memory", description: "管理 GEMINI.md 记忆上下文", category: "TOOLS", insertsTrailingSpace: true),
        SlashCommandItem(command: "/mcp", description: "查看已连接的 MCP 服务", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/tools", description: "列出当前可用工具", category: "TOOLS", insertsTrailingSpace: false),
        SlashCommandItem(command: "/stats", description: "查看本次会话统计与用量", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/restore", description: "恢复之前的检查点状态", category: "SESSION", insertsTrailingSpace: true),
        SlashCommandItem(command: "/help", description: "显示 Gemini CLI 帮助", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/quit", description: "退出 Gemini CLI", category: "CORE", insertsTrailingSpace: false),
    ]

    static let genericCommands: [SlashCommandItem] = [
        SlashCommandItem(command: "/help", description: "查看当前 CLI 支持的指令", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/compact", description: "压缩上下文释放窗口", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/clear", description: "清空当前会话", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/model", description: "查看或切换模型", category: "CONFIG", insertsTrailingSpace: true),
        SlashCommandItem(command: "/diff", description: "查看当前代码改动", category: "UTIL", insertsTrailingSpace: false),
        SlashCommandItem(command: "/status", description: "查看当前状态", category: "SESSION", insertsTrailingSpace: false),
        SlashCommandItem(command: "/exit", description: "退出当前会话", category: "CORE", insertsTrailingSpace: false),
    ]

    static func commands(for profile: AgentCLIProfile) -> [SlashCommandItem] {
        switch profile {
        case .antigravity: antigravityCommands
        case .claude: claudeCommands
        case .codex: codexCommands
        case .grok: grokCommands
        case .gemini: geminiCommands
        case .generic: genericCommands
        }
    }

    /// Returns matching slash commands for the active CLI profile when the user is actively typing
    /// a single-line `/` command before space-separated arguments.
    static func suggestions(
        for rawInput: String,
        profile: AgentCLIProfile,
        extraCommands: [String] = []
    ) -> [SlashCommandItem] {
        guard !rawInput.contains("\n") else { return [] }
        let trimmedStart = rawInput.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmedStart.hasPrefix("/") else { return [] }
        // Once the user types a space (arguments), dismiss autocomplete tray.
        guard !trimmedStart.contains(" ") else { return [] }

        let query = String(trimmedStart).lowercased()

        var pool = commands(for: profile)
        var known = Set(pool.map { $0.command.lowercased() })
        for raw in extraCommands {
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.hasPrefix("/"), normalized.count > 1, !normalized.contains(" ") else { continue }
            if known.insert(normalized.lowercased()).inserted {
                pool.append(
                    SlashCommandItem(
                        command: normalized,
                        description: "会话中检测到的自定义指令",
                        category: "CUSTOM",
                        insertsTrailingSpace: false
                    )
                )
            }
        }

        if query == "/" {
            return pool
        }

        let needle = String(query.dropFirst())
        let prefixMatches = pool.filter { $0.command.lowercased().hasPrefix(query) }
        let containsMatches = pool.filter { item in
            !item.command.lowercased().hasPrefix(query)
                && (item.command.lowercased().contains(needle) || item.description.lowercased().contains(needle))
        }
        return prefixMatches + containsMatches
    }
}
