import Foundation

struct ReaderStatusStep: Identifiable, Equatable, Sendable {
    static let checklistDoneIcon = "checklist.done"
    static let checklistActiveIcon = "checklist.active"
    static let checklistPendingIcon = "checklist.pending"
    static let checklistFailedIcon = "checklist.failed"

    let id: Int
    let icon: String
    let text: String

    var isChecklistItem: Bool {
        icon == Self.checklistDoneIcon
            || icon == Self.checklistActiveIcon
            || icon == Self.checklistPendingIcon
            || icon == Self.checklistFailedIcon
    }
}

enum ReaderSubagentStatus: String, Equatable, Hashable, Sendable {
    case running
    case completed
    case blocked
    case failed
    case queued
}

struct ReaderSubagentItem: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let role: String?
    let status: ReaderSubagentStatus
    let summary: String?
    let steps: [String]
}

struct ReaderSessionBanner: Equatable, Hashable, Sendable {
    let brand: String
    let version: String?
    let logoLines: [String]
    let metadata: [String]
    let noticeTitle: String?
    let noticeBody: String?
}

enum ReaderSystemEventKind: String, Equatable, Hashable, Sendable {
    case compacted
    case commandReceipt
    case turnSummary
    case callout
}

struct ReaderSystemEvent: Equatable, Hashable, Sendable {
    let kind: ReaderSystemEventKind
    let title: String
    let detail: String?
}

struct ReaderKeyValue: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let key: String
    let value: String
    let status: ReaderSubagentStatus?
}

struct ReaderMetricBar: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let label: String
    let percent: Double?
    let valueText: String
    let detail: String?
}

struct ReaderMetricSection: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String?
    let subtitle: String?
    let bars: [ReaderMetricBar]
    let keyValues: [ReaderKeyValue]
}

struct ReaderInteractiveAction: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let label: String
    let keyName: String
    let isPrimary: Bool
}

struct ReaderMetricPanel: Equatable, Hashable, Sendable {
    let title: String
    let subtitle: String?
    let tabs: [String]
    let sections: [ReaderMetricSection]
    let footnote: String?
    let modalActions: [ReaderInteractiveAction]

    init(
        title: String,
        subtitle: String?,
        tabs: [String] = [],
        sections: [ReaderMetricSection],
        footnote: String?,
        modalActions: [ReaderInteractiveAction]
    ) {
        self.title = title
        self.subtitle = subtitle
        self.tabs = tabs
        self.sections = sections
        self.footnote = footnote
        self.modalActions = modalActions
    }
}

enum ReaderInteractivePanelKind: String, Equatable, Hashable, Sendable {
    case picker
    case approval
    case settings
    case mcpList
    case viewer
    /// Claude asks the user something; a digit answers (or toggles) an option in one tap.
    case question
}

struct ReaderInteractiveOption: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let index: Int
    let label: String
    let detail: String?
    let badge: String?
    let status: ReaderSubagentStatus?
    let isSelected: Bool
    let shortcutKey: String?
}

struct ReaderSliderControl: Equatable, Hashable, Sendable {
    let label: String
    let steps: [String]
    let selectedIndex: Int
    let description: String?
}

struct ReaderInteractivePanel: Equatable, Hashable, Sendable {
    let kind: ReaderInteractivePanelKind
    let title: String
    let subtitle: String?
    let searchQuery: String?
    let tabs: [String]
    let metadata: [ReaderKeyValue]
    let commandPreview: String?
    let options: [ReaderInteractiveOption]
    let slider: ReaderSliderControl?
    let bodyLines: [String]
    let footerHint: String?
    let actions: [ReaderInteractiveAction]
    let hasCursorNavigation: Bool

    func keysForSelectingOption(_ option: ReaderInteractiveOption) -> [String] {
        if kind == .approval || kind == .question, let shortcut = option.shortcutKey, !shortcut.isEmpty {
            return [shortcut]
        }
        if option.isSelected {
            return ["enter"]
        }
        if hasCursorNavigation, let current = options.first(where: \.isSelected)?.index {
            let delta = option.index - current
            if delta > 0 {
                return Array(repeating: "down", count: min(delta, 25))
            } else if delta < 0 {
                return Array(repeating: "up", count: min(-delta, 25))
            }
        }
        if let shortcut = option.shortcutKey, !shortcut.isEmpty {
            return [shortcut]
        }
        return ["enter"]
    }

    func keysForSelectingSliderStep(_ stepIndex: Int) -> [String] {
        guard let slider, stepIndex >= 0, stepIndex < slider.steps.count else { return [] }
        let delta = stepIndex - slider.selectedIndex
        if delta > 0 {
            return Array(repeating: "right", count: delta)
        } else if delta < 0 {
            return Array(repeating: "left", count: -delta)
        }
        return []
    }
}

enum ReaderBlock: Identifiable, Equatable, Sendable {
    case heading(id: Int, level: Int, text: String)
    case userPrompt(id: Int, text: String)
    case statusGroup(id: Int, steps: [ReaderStatusStep])
    case subagentGroup(id: Int, agents: [ReaderSubagentItem])
    case sessionBanner(id: Int, banner: ReaderSessionBanner)
    case systemEvent(id: Int, event: ReaderSystemEvent)
    case metricPanel(id: Int, panel: ReaderMetricPanel)
    case interactivePanel(id: Int, panel: ReaderInteractivePanel)
    case table(id: Int, headers: [String], rows: [[String]])
    case bulletItem(id: Int, marker: String, indentLevel: Int, text: String)
    case blockquote(id: Int, text: String)
    case divider(id: Int)
    case codeBlock(id: Int, text: String)
    case fileChange(id: Int, change: ReaderFileChange)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _, _),
             .userPrompt(let id, _),
             .statusGroup(let id, _),
             .subagentGroup(let id, _),
             .sessionBanner(let id, _),
             .systemEvent(let id, _),
             .metricPanel(let id, _),
             .interactivePanel(let id, _),
             .table(let id, _, _),
             .bulletItem(let id, _, _, _),
             .blockquote(let id, _),
             .divider(let id),
             .codeBlock(let id, _),
             .fileChange(let id, _),
             .paragraph(let id, _):
            return id
        }
    }

    func withID(_ newID: Int) -> ReaderBlock {
        switch self {
        case .heading(_, let level, let text):
            .heading(id: newID, level: level, text: text)
        case .userPrompt(_, let text):
            .userPrompt(id: newID, text: text)
        case .statusGroup(_, let steps):
            .statusGroup(id: newID, steps: steps)
        case .subagentGroup(_, let agents):
            .subagentGroup(id: newID, agents: agents)
        case .sessionBanner(_, let banner):
            .sessionBanner(id: newID, banner: banner)
        case .systemEvent(_, let event):
            .systemEvent(id: newID, event: event)
        case .metricPanel(_, let panel):
            .metricPanel(id: newID, panel: panel)
        case .interactivePanel(_, let panel):
            .interactivePanel(id: newID, panel: panel)
        case .table(_, let headers, let rows):
            .table(id: newID, headers: headers, rows: rows)
        case .bulletItem(_, let marker, let indentLevel, let text):
            .bulletItem(id: newID, marker: marker, indentLevel: indentLevel, text: text)
        case .blockquote(_, let text):
            .blockquote(id: newID, text: text)
        case .divider:
            .divider(id: newID)
        case .codeBlock(_, let text):
            .codeBlock(id: newID, text: text)
        case .fileChange(_, let change):
            .fileChange(id: newID, change: change)
        case .paragraph(_, let text):
            .paragraph(id: newID, text: text)
        }
    }

    /// Structural content key independent of assigned `id`, used to anchor identical blocks across polls.
    var contentKey: String {
        switch self {
        case .heading(_, let level, let text):
            return "h\(level):\(text)"
        case .userPrompt(_, let text):
            return "prompt:\(text)"
        case .statusGroup(_, let steps):
            return "status:" + steps.map { "\($0.icon)|\($0.text)" }.joined(separator: "\n")
        case .subagentGroup(_, let agents):
            let rows = agents.map { agent in
                "\(agent.id)|\(agent.name)|\(agent.role ?? "")|\(agent.status.rawValue)|\(agent.summary ?? "")|\(agent.steps.joined(separator: "\u{1F}"))"
            }
            return "subagent:" + rows.joined(separator: "\n")
        case .sessionBanner(_, let banner):
            let meta = banner.metadata.joined(separator: "\u{1F}")
            return "banner:\(banner.brand)|\(banner.version ?? "")|\(meta)|\(banner.noticeTitle ?? "")|\(banner.noticeBody ?? "")"
        case .systemEvent(_, let event):
            return "event:\(event.kind.rawValue)|\(event.title)|\(event.detail ?? "")"
        case .metricPanel(_, let panel):
            let tabs = panel.tabs.joined(separator: ",")
            let secText = panel.sections.map { sec -> String in
                let bars = sec.bars.map { bar -> String in
                    let pct = bar.percent.map { String(format: "%.2f", $0) } ?? ""
                    return "\(bar.id)|\(bar.label)|\(pct)|\(bar.valueText)|\(bar.detail ?? "")"
                }.joined(separator: ";")
                let kvs = sec.keyValues.map { kv -> String in
                    "\(kv.id)|\(kv.key)|\(kv.value)|\(kv.status?.rawValue ?? "")"
                }.joined(separator: ";")
                return "\(sec.id)|\(sec.title ?? "")|\(sec.subtitle ?? "")|\(bars)|\(kvs)"
            }.joined(separator: "\n")
            let acts = panel.modalActions.map(\.id).joined(separator: ",")
            return "metric:\(panel.title)|\(panel.subtitle ?? "")|\(tabs)|\(secText)|\(panel.footnote ?? "")|\(acts)"
        case .interactivePanel(_, let panel):
            let meta = panel.metadata.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
            let opts = panel.options.map { opt -> String in
                "\(opt.index)|\(opt.label)|\(opt.detail ?? "")|\(opt.badge ?? "")|\(opt.status?.rawValue ?? "")|\(opt.isSelected)|\(opt.shortcutKey ?? "")"
            }.joined(separator: "\n")
            let sliderKey = panel.slider.map { "\($0.label):\($0.selectedIndex):\($0.steps.joined(separator: ","))" } ?? ""
            let body = panel.bodyLines.joined(separator: "\n")
            let tabs = panel.tabs.joined(separator: ",")
            return "interactive:\(panel.kind.rawValue)|\(panel.title)|\(panel.subtitle ?? "")|\(panel.searchQuery ?? "")|\(tabs)|\(meta)|\(panel.commandPreview ?? "")|\(opts)|\(sliderKey)|\(body)|\(panel.footerHint ?? "")"
        case .table(_, let headers, let rows):
            let head = headers.joined(separator: "\u{1F}")
            let body = rows.map { $0.joined(separator: "\u{1F}") }.joined(separator: "\n")
            return "table:\(head)\n\(body)"
        case .bulletItem(_, let marker, let indentLevel, let text):
            return "li:\(marker):\(indentLevel):\(text)"
        case .blockquote(_, let text):
            return "quote:\(text)"
        case .divider:
            return "div"
        case .codeBlock(_, let text):
            return "code:\(text)"
        case .fileChange(_, let change):
            return "change:\(change.verb)|\(change.addedCount)|\(change.removedCount)|\(change.lines.first?.number ?? 0)|" + change.unifiedText
        case .paragraph(_, let text):
            return "p:\(text)"
        }
    }

    /// Clean plain-text / Markdown representation for clipboard copy & free-selection sheet.
    var plainCopyText: String {
        switch self {
        case .heading(_, _, let text):
            return text
        case .userPrompt(_, let text):
            return text
        case .paragraph(_, let text):
            return text
        case .bulletItem(_, let marker, let indentLevel, let text):
            let indent = String(repeating: "  ", count: max(0, indentLevel))
            return "\(indent)\(marker) \(text)"
        case .blockquote(_, let text):
            return "> \(text)"
        case .codeBlock(_, let text):
            return text
        case .fileChange(_, let change):
            return change.unifiedText
        case .table(_, let headers, let rows):
            return Self.markdownTable(headers: headers, rows: rows)
        case .statusGroup(_, let steps):
            return steps.map(\.text).joined(separator: "\n")
        case .subagentGroup(_, let agents):
            return agents.map { agent -> String in
                var lines: [String] = []
                let rolePart = agent.role.map { " (\($0))" } ?? ""
                let summaryPart = agent.summary.flatMap { s -> String? in
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    return t.isEmpty ? nil : " — \(t)"
                } ?? ""
                lines.append("\(agent.name)\(rolePart) [\(agent.status.rawValue.uppercased())]\(summaryPart)")
                for step in agent.steps {
                    lines.append("  • \(step)")
                }
                return lines.joined(separator: "\n")
            }.joined(separator: "\n")
        case .sessionBanner(_, let banner):
            var parts: [String] = []
            let header = banner.version.map { "\(banner.brand) \($0)" } ?? banner.brand
            parts.append(header)
            parts.append(contentsOf: banner.metadata)
            if let noticeTitle = banner.noticeTitle, !noticeTitle.isEmpty {
                parts.append(noticeTitle)
            }
            if let noticeBody = banner.noticeBody, !noticeBody.isEmpty {
                parts.append(noticeBody)
            }
            return parts.joined(separator: "\n")
        case .systemEvent(_, let event):
            if let detail = event.detail, !detail.isEmpty {
                return "\(event.title)\n\(detail)"
            }
            return event.title
        case .metricPanel(_, let panel):
            var lines: [String] = [panel.title]
            if let subtitle = panel.subtitle, !subtitle.isEmpty {
                lines.append(subtitle)
            }
            for section in panel.sections {
                if let title = section.title, !title.isEmpty {
                    lines.append(title)
                }
                if let sub = section.subtitle, !sub.isEmpty {
                    lines.append(sub)
                }
                for bar in section.bars {
                    let detail = bar.detail.map { " — \($0)" } ?? ""
                    lines.append("  \(bar.label): \(bar.valueText)\(detail)")
                }
                for kv in section.keyValues {
                    lines.append("  \(kv.key): \(kv.value)")
                }
            }
            if let footnote = panel.footnote, !footnote.isEmpty {
                lines.append(footnote)
            }
            return lines.joined(separator: "\n")
        case .interactivePanel(_, let panel):
            var lines: [String] = [panel.title]
            if let subtitle = panel.subtitle, !subtitle.isEmpty {
                lines.append(subtitle)
            }
            for kv in panel.metadata {
                lines.append("\(kv.key): \(kv.value)")
            }
            if let cmd = panel.commandPreview, !cmd.isEmpty {
                lines.append(cmd)
            }
            for opt in panel.options {
                let prefix = opt.isSelected ? "> " : "  "
                let badge = opt.badge.map { " \($0)" } ?? ""
                let detail = opt.detail.map { " — \($0)" } ?? ""
                lines.append("\(prefix)\(opt.label)\(badge)\(detail)")
            }
            if let slider = panel.slider {
                let current = slider.selectedIndex >= 0 && slider.selectedIndex < slider.steps.count
                    ? slider.steps[slider.selectedIndex]
                    : ""
                lines.append("\(slider.label): \(current)")
            }
            lines.append(contentsOf: panel.bodyLines)
            return lines.joined(separator: "\n")
        case .divider:
            return ""
        }
    }

    static func markdownTable(headers: [String], rows: [[String]]) -> String {
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        guard colCount > 0 else { return "" }

        func formatRow(_ cells: [String]) -> String {
            let normalized = (0..<colCount).map { idx -> String in
                let raw = idx < cells.count ? cells[idx] : ""
                return raw
                    .replacingOccurrences(of: "|", with: "\\|")
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
            }
            return "| " + normalized.joined(separator: " | ") + " |"
        }

        let headerLine = formatRow(headers)
        let separatorLine = "| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |"
        let bodyLines = rows.map(formatRow)
        return ([headerLine, separatorLine] + bodyLines).joined(separator: "\n")
    }

    /// Collects the contiguous conversation turn surrounding `blockID` (all blocks between the nearest
    /// preceding `.userPrompt` and the next `.userPrompt`). Pressing on a `.userPrompt` returns that prompt.
    static func turnCopyText(aroundBlockID blockID: Int, in blocks: [ReaderBlock]) -> String {
        guard let targetIndex = blocks.firstIndex(where: { $0.id == blockID }) else { return "" }
        let targetBlock = blocks[targetIndex]
        switch targetBlock {
        case .userPrompt, .sessionBanner, .metricPanel, .interactivePanel:
            return targetBlock.plainCopyText.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            break
        }

        var start = targetIndex
        while start > 0 {
            if case .userPrompt = blocks[start - 1] {
                break
            }
            start -= 1
        }

        var end = targetIndex + 1
        while end < blocks.count {
            if case .userPrompt = blocks[end] {
                break
            }
            end += 1
        }

        let turnSlice = blocks[start..<end]
        let includeToolStatus: Bool = {
            switch targetBlock {
            case .statusGroup, .subagentGroup, .fileChange: return true
            default: return false
            }
        }()

        let filtered = turnSlice.compactMap { block -> String? in
            switch block {
            case .divider, .sessionBanner, .interactivePanel:
                return nil
            case .statusGroup where !includeToolStatus, .fileChange where !includeToolStatus:
                return nil
            default:
                let text = block.plainCopyText.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
        }

        if !filtered.isEmpty {
            return filtered.joined(separator: "\n\n")
        }

        // Fallback if the turn contained only status groups.
        return turnSlice.compactMap { block -> String? in
            if case .divider = block { return nil }
            let text = block.plainCopyText.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }.joined(separator: "\n\n")
    }
}

/// Cleans TUI screen chrome (bottom prompt box, shortcut footers, box lines) and reflows
/// desktop fixed-width hard-wrapped lines back into structured, mobile-native blocks.
enum ReaderFormatter {
    private static let dividerChars = CharacterSet(charactersIn: "─━═—-_┄┅┈┉")
    private static let statusPrefixes: [(prefix: String, icon: String)] = [
        ("○ ", "circle"),
        ("● ", "circle.fill"),
        ("✓ ", "checkmark.circle.fill"),
        ("✔ ", "checkmark.circle.fill"),
        ("✗ ", "xmark.circle.fill"),
        ("✘ ", "xmark.circle.fill"),
        ("⚠ ", "exclamationmark.triangle.fill"),
        ("⠋ ", "ellipsis.circle"),
        ("⠙ ", "ellipsis.circle"),
        ("⠹ ", "ellipsis.circle"),
        ("⠸ ", "ellipsis.circle"),
        ("⠼ ", "ellipsis.circle"),
        ("⠴ ", "ellipsis.circle"),
        ("⠦ ", "ellipsis.circle"),
        ("⠧ ", "ellipsis.circle"),
        ("⠇ ", "ellipsis.circle"),
        ("⠏ ", "ellipsis.circle"),
        ("⣟ ", "ellipsis.circle"),
        ("⣯ ", "ellipsis.circle"),
        ("⣷ ", "ellipsis.circle"),
        ("⣾ ", "ellipsis.circle"),
        ("⣽ ", "ellipsis.circle"),
        ("⣻ ", "ellipsis.circle"),
        ("⢿ ", "ellipsis.circle"),
        ("⡿ ", "ellipsis.circle"),
    ]

    private static let footerNoiseMarkers = [
        "? for shortcuts",
        "← for agents",
        "f2 to view",
        "esc to cancel",
        "esc to interrupt",
        "ctrl+c to interrupt",
        "shift+tab to cycle",
        "↑/↓ navigate",
        "enter select",
        "tab complete",
        "ctrl+o to expand",
        "no matches",
    ]

    private static let codexToolActionPrefixes = [
        "Ran ", "Ran(",
        "Running ", "Running(",
        "Explored ", "Exploring ",
        "Read ", "Reading ",
        "Edited ", "Editing ",
        "Wrote ", "Writing ",
        "Searched ", "Searching ",
        "Loading ", "Loaded ",
        "Connecting ", "Connected ",
        "Fetching ", "Checking ",
    ]

    private static let claudeToolCallPrefixes = [
        "Running ",
        "Bash(",
        "Code(",
        "Read(",
        "Edit(",
        "Write(",
        "MultiEdit(",
        "Grep(",
        "Glob(",
        "Search(",
        "Agent(",
        "WebFetch(",
        "WebSearch(",
        "NotebookEdit(",
        "TodoWrite(",
        "Task(",
        "Skill(",
        "ToolSearch(",
        "MCP(",
        "MCP task ",
        "mcp__",
    ]

    private enum ParsedModal {
        case metric(ReaderMetricPanel)
        case interactive(ReaderInteractivePanel)
        /// A panel that decides about something worth reading first: a plan, or a file edit.
        case document([String], ReaderInteractivePanel)
        case change(ReaderFileChange, ReaderInteractivePanel)

        var awaitsDecision: Bool {
            switch self {
            case .metric: false
            case .interactive(let panel): panel.kind == .approval || panel.kind == .question
            case .document, .change: true
            }
        }
    }

    static func format(_ raw: String) -> [ReaderBlock] {
        let stripped = ANSIScrubber.strip(raw)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let (screen, sidePanel) = ClaudeScreen.separatingSidePanel(
            ClaudeScreen.flatten(stripped).components(separatedBy: "\n")
        )
        var lines = ClaudeScreen.closingClippedTables(ClaudeScreen.removingSurvey(screen))

        let claudeWidth = claudePaneWidth(lines)
        let detectedPaneWidth = claudeWidth ?? genericPaneWidth(lines)

        // Extract live bottom modal BEFORE bottom TUI chrome stripping consumes its footer.
        let extractedModal = extractBottomModal(from: lines)
        let roster = ClaudeScreen.agentRoster(lines)
        lines = stripBottomTUIChrome(extractedModal.prefixLines)
        if extractedModal.modal?.awaitsDecision == true {
            lines = ClaudeTranscriptParser.markingPendingStep(lines)
        }

        var blocks: [ReaderBlock] = []
        // Scrolled halfway through /context: the header is gone, but the token grid is still beside the legend.
        if let end = lines.firstIndex(where: { $0.hasPrefix("❯") || $0.hasPrefix("⏺") || $0.contains("Context Usage") }) ?? lines.indices.last,
           !lines[end].contains("Context Usage") {
            for row in 0..<end {
                lines[row] = lines[row].replacingOccurrences(
                    of: #"^\s*(?:[⛀⛁⛶⛝](?: |$)){5,}\s*"#, with: "  ", options: .regularExpression
                )
            }
        }

        var occurrenceCounts: [String: Int] = [:]
        var unfencedCode: String?
        var i = 0

        func stableID(kind: String, content: String) -> Int {
            let key = "\(kind):\(content)"
            let count = occurrenceCounts[key, default: 0]
            occurrenceCounts[key] = count + 1
            return Self.fnv1aHash("\(key)#\(count)")
        }

        func emit(_ kind: String, _ content: String, _ make: (Int) -> ReaderBlock) {
            blocks.append(make(stableID(kind: kind, content: content)))
        }

        /// Claude prose keeps real line breaks; only rows the pane width forced to wrap are rejoined.
        func joinWrapped(_ text: String, previousRow: String, nextRow: String) -> String {
            joinTerminalRows(text, previousRow: previousRow, nextRow: nextRow, paneWidth: claudeWidth)
        }

        /// Claude's plan as readable Markdown, plus the START key when it waits in the side panel.
        func emitPlan(_ rows: [String], isSidePanel: Bool) {
            var body = dedent(rows)
            let footer = body.last?.trimmingCharacters(in: .whitespaces) ?? ""
            let canStart = isSidePanel && footer.hasPrefix("[ Start ]")
            if isSidePanel, canStart || footer.hasSuffix("to comment") { body.removeLast() }
            let isWriting = body.contains { $0.trimmingCharacters(in: .whitespaces) == "Writing plan…" }
            // Rows are indented like assistant prose, so the transcript rules (forced wraps, nested lists) apply.
            let width = (rows.map(tableDisplayWidth).max() ?? 0) + 1
            let rule = String(repeating: "─", count: max(30, width))
            let plan = format((["⏺ PLAN", ""] + body.map { "  " + $0 } + ["", rule, "❯", rule]).joined(separator: "\n"))
            for (index, block) in plan.enumerated() {
                let id = stableID(kind: "plan", content: "\(index)|\(block.contentKey)")
                if index == 0 {
                    blocks.append(.heading(id: id, level: 1, text: "PLAN"))
                } else if index == 1, !isWriting, case .paragraph(_, let title) = block {
                    blocks.append(.heading(id: id, level: 2, text: title))
                } else if case .paragraph(_, "Writing plan…") = block {
                    continue
                } else {
                    blocks.append(block.withID(id))
                }
            }
            guard canStart else { return }
            let panel = ReaderInteractivePanel(
                kind: .approval, title: "Plan ready", subtitle: "Start executing this plan?", searchQuery: nil,
                tabs: [], metadata: [], commandPreview: nil, options: [], slider: nil, bodyLines: [], footerHint: nil,
                actions: [ReaderInteractiveAction(id: "start", label: "START", keyName: "enter", isPrimary: true)],
                hasCursorNavigation: false
            )
            emit("interactive:approval", panel.title) { .interactivePanel(id: $0, panel: panel) }
        }

        func emitProse(_ raw: String) {
            let text = ClaudeTranscriptParser.strippingSummaryMarker(raw)
            guard !text.isEmpty else { return }
            if claudeWidth != nil, case .codeBlock(_, let above)? = blocks.last, unfencedCode == above, isCodeRow(text) {
                // A blank line inside a code block splits it; the parts belong together.
                blocks.removeLast()
                let whole = above + "\n\n" + text
                unfencedCode = whole
                emit("code", whole) { .codeBlock(id: $0, text: whole) }
            } else if claudeWidth != nil, looksLikeUnfencedCode(text) {
                unfencedCode = text
                emit("code", text) { .codeBlock(id: $0, text: text) }
            } else {
                emit("p", text) { .paragraph(id: $0, text: text) }
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 0a. Skip leading shell launch echo lines (`user@host dir % agy`, `% codex`, or bare `agy` before banner)
            if (isShellLaunchLine(trimmed) && (blocks.isEmpty || nextNonEmptyStartsSessionBanner(lines: lines, after: i)))
                || (blocks.isEmpty && isBareAgentCommandLine(trimmed) && nextNonEmptyStartsSessionBanner(lines: lines, after: i)) {
                i += 1
                continue
            }

            // 0b. Skip standalone Braille dot-matrix art lines (e.g. Codex's 17-line startup logo)
            if isBrailleArtLine(trimmed) {
                i += 1
                continue
            }

            // 0b2. Skip Codex idle placeholder prompt (`› Ask Codex to do anything`) and model status bar anywhere in buffer
            let cleanedIdle = trimmed.hasPrefix("›") ? stripBrailleScalars(trimmed) : trimmed
            if isCodexIdlePromptLine(cleanedIdle) || isCodexModelStatusBar(cleanedIdle) {
                i += 1
                continue
            }

            // 0b3. Skip Claude Code verbose transcript right-aligned timestamps (`01:31 PM claude-opus-5-5`)
            if isClaudeVerboseTimestampLine(line, trimmed: trimmed) {
                i += 1
                continue
            }

            if let answers = ClaudeTranscriptParser.parseAnswers(lines: lines, startIndex: i) {
                emit("event:commandReceipt", "\(answers.event.title)|\(answers.event.detail ?? "")") {
                    .systemEvent(id: $0, event: answers.event)
                }
                i = answers.nextIndex
                continue
            }

            // 0b4. Claude Code transcript events, parsed by column structure (tools, diffs, results, spinner)
            if let run = ClaudeTranscriptParser.parseToolRun(lines: lines, startIndex: i, isBufferStart: isViewportStart(blocks)) {
                var steps: [ReaderStatusStep] = []
                func flushSteps() {
                    guard let first = steps.first else { return }
                    let grouped = steps
                    emit("status", first.text) { .statusGroup(id: $0, steps: grouped) }
                    steps = []
                }
                for item in run.items {
                    switch item {
                    case .step(let icon, let text):
                        guard !text.isEmpty else { continue }
                        steps.append(ReaderStatusStep(id: steps.count, icon: icon, text: text))
                    case .change(let change):
                        flushSteps()
                        emit("change", "\(change.verb)|\(change.path ?? "")|\(change.lines.first?.text ?? "")") {
                            .fileChange(id: $0, change: change)
                        }
                    }
                }
                flushSteps()
                i = run.nextIndex
                continue
            }
            if trimmed == "· summary"
                || (trimmed.hasPrefix("⎿")
                    && ClaudeTranscriptParser.isNoiseResult(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))) {
                i += 1
                continue
            }
            if let recap = ClaudeTranscriptParser.parseRecap(lines: lines, startIndex: i) {
                emit("event:callout", recap.event.title) { .systemEvent(id: $0, event: recap.event) }
                i = recap.nextIndex
                continue
            }
            // The glyph differs between versions, and the settings hint after it wraps on narrow panes.
            if trimmed.hasPrefix("✻ Conversation compacted")
                || (leadingSpaces(line) == 0 && trimmed.range(of: #"^\S Compacted while idle\b"#, options: .regularExpression) != nil) {
                let event = ReaderSystemEvent(kind: .compacted, title: "Conversation compacted", detail: nil)
                emit("event:compacted", event.title) { .systemEvent(id: $0, event: event) }
                i += 1
                while i < lines.count, leadingSpaces(lines[i]) == 2, !lines[i].allSatisfy(\.isWhitespace),
                      !isStructuralBoundary(lines[i].trimmingCharacters(in: .whitespaces)) {
                    i += 1
                }
                continue
            }
            if trimmed.hasPrefix("▎") {
                var logical: [String] = []
                var previousRow: String?
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix("▎") else { break }
                    let body = row.dropFirst().trimmingCharacters(in: .whitespaces)
                    if let previousRow, let last = logical.last, !body.isEmpty, extractListItem(body) == nil,
                       !last.isEmpty, isForcedWrap(previousRow: previousRow, nextRow: body, paneWidth: claudeWidth) {
                        logical[logical.count - 1] = joinReflowed(last, body)
                    } else {
                        logical.append(body)
                    }
                    previousRow = lines[i]
                    i += 1
                }
                for body in logical where !body.isEmpty {
                    if let (marker, text) = extractListItem(body) {
                        emit("li:\(marker):0", text) { .bulletItem(id: $0, marker: marker, indentLevel: 0, text: text) }
                    } else {
                        emit("quote", body) { .blockquote(id: $0, text: body) }
                    }
                }
                continue
            }

            // 0c. Compaction banner (`──── Conversation compacted ────` + optional metrics line)
            if let (event, nextIndex) = parseCompactionDividerBanner(lines: lines, startIndex: i) {
                emit("event:compacted", event.title) { .systemEvent(id: $0, event: event) }
                i = nextIndex
                continue
            }

            // 0d. Codex compaction event (`• Context compacted · 2s`)
            if let event = parseCodexCompactedLine(trimmed) {
                emit("event:compacted", event.title) { .systemEvent(id: $0, event: event) }
                i += 1
                continue
            }

            // 0e. Turn summary (`Worked for 7s • 12:36`, `✻ Brewed for 3s · done 1:31 PM`)
            if let event = parseTurnSummaryLine(trimmed) {
                emit("event:turnSummary", "\(event.title)|\(event.detail ?? "")") { .systemEvent(id: $0, event: event) }
                i += 1
                continue
            }

            // 0f1. Claude Code inline `/context` receipt (`⎿  Context usage` + visual token grid)
            if let (panel, nextIndex) = parseClaudeContextPanel(lines: lines, startIndex: i) {
                emit("metric", panel.title) { .metricPanel(id: $0, panel: panel) }
                i = nextIndex
                continue
            }

            // 0f2. Claude Code compaction receipt (`⎿  Compacted (ctrl+o to see full summary)` + PostCompact hook dump)
            if let (event, nextIndex) = parseClaudeCompactedReceipt(lines: lines, startIndex: i) {
                emit("event:compacted", event.title) { .systemEvent(id: $0, event: event) }
                i = nextIndex
                continue
            }

            if let receipt = ClaudeTranscriptParser.contextReceipt(lines: lines, at: i) {
                let event = ReaderSystemEvent(kind: .commandReceipt, title: receipt.text, detail: nil)
                emit("event:commandReceipt", event.title) { .systemEvent(id: $0, event: event) }
                i = receipt.nextIndex
                continue
            }

            // 0f3. Command exit / info receipt (`⎿  Exited /model command`, multi-line `⎿  The /agents wizard...`)
            if let (event, nextIndex) = parseCommandReceiptBlock(lines: lines, startIndex: i) {
                emit("event:commandReceipt", event.title) { .systemEvent(id: $0, event: event) }
                i = nextIndex
                continue
            }

            // 0f4a. Start-screen mail notice (`✉ You've got mail · a letter from … · /letter to open`)
            if trimmed.hasPrefix("✉ "), leadingSpaces(line) <= 4 {
                var text = String(trimmed.dropFirst(2))
                i += 1
                while i < lines.count, leadingSpaces(lines[i]) >= 2, !isStructuralBoundary(lines[i].trimmingCharacters(in: .whitespaces)),
                      !lines[i].allSatisfy(\.isWhitespace) {
                    text = joinReflowed(text, lines[i].trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                let parts = text.components(separatedBy: " · ")
                let event = ReaderSystemEvent(
                    kind: .callout, title: parts[0], detail: parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil
                )
                emit("event:callout", event.title) { .systemEvent(id: $0, event: event) }
                continue
            }

            // 0f4. Standalone Claude Code warning/update callout (e.g. `⚠ Code Mode (experimental) is on · ...` when banner scrolled off)
            if let (event, nextIndex) = parseStandaloneWarningCallout(lines: lines, startIndex: i) {
                emit("event:callout", event.title) { .systemEvent(id: $0, event: event) }
                i = nextIndex
                continue
            }

            // 0g1. Claude Code startup block-art session banner + optional `⚠` notice
            if let (banner, nextIndex) = parseClaudeSessionBanner(lines: lines, startIndex: i) {
                emit("banner", banner.brand) { .sessionBanner(id: $0, banner: banner) }
                i = nextIndex
                continue
            }

            // 0g2. Antigravity (`agy`) startup block-art session banner + optional `┃` announcement
            if let (banner, nextIndex) = parseAgySessionBanner(lines: lines, startIndex: i) {
                emit("banner", banner.brand) { .sessionBanner(id: $0, banner: banner) }
                i = nextIndex
                continue
            }

            // 0h. Codex `/status` inline telemetry panel (checked BEFORE Codex startup banner!)
            if let (panel, nextIndex) = parseCodexStatusPanel(lines: lines, startIndex: i) {
                emit("metric", panel.title) { .metricPanel(id: $0, panel: panel) }
                i = nextIndex
                continue
            }

            // 0i. Codex startup session banner (`>_ OpenAI Codex (v0.170.0)`)
            if let (banner, nextIndex) = parseCodexSessionBanner(lines: lines, startIndex: i) {
                emit("banner", banner.brand) { .sessionBanner(id: $0, banner: banner) }
                i = nextIndex
                continue
            }

            // 0j. Codex `/mcp` inline telemetry panel (`🔌  MCP Tools`)
            if let (panel, nextIndex) = parseCodexMCPPanel(lines: lines, startIndex: i) {
                emit("metric", panel.title) { .metricPanel(id: $0, panel: panel) }
                i = nextIndex
                continue
            }

            // 0z. Claude's narrow-pane replacement for a table
            if claudeWidth != nil, let table = ClaudeScreen.stackedTable(lines, at: i) {
                emit("table", table.headers.joined(separator: "|")) { .table(id: $0, headers: table.headers, rows: table.rows) }
                i = table.next
                continue
            }

            // 1. Horizontal rule / box divider line
            if isDividerLine(trimmed) {
                if case .divider = blocks.last {
                    // skip duplicate
                } else {
                    emit("div", "-") { .divider(id: $0) }
                }
                i += 1
                continue
            }

            // 1b. Transient CLI tips rendered under Working.../Thinking... (e.g. `└ Tip: Use /diff ...`)
            if isTransientTipLine(trimmed) {
                i += 1
                while i < lines.count {
                    let nextLine = lines[i]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty || isStructuralBoundary(nextTrimmed) || leadingSpaces(nextLine) < 2 {
                        break
                    }
                    i += 1
                }
                continue
            }

            // 2. Fenced code block (``` ... ```)
            if trimmed.hasPrefix("```") {
                i += 1
                var codeLines: [String] = []
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                let code = dedent(codeLines).joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !code.isEmpty {
                    emit("code", code) { .codeBlock(id: $0, text: code) }
                }
                continue
            }

            // 3. Subagent group (`Agent(...)`, `Subagent(...)`, `Running N subagents...`, etc.)
            if isSubagentTriggerLine(trimmed, nextLine: i + 1 < lines.count ? lines[i + 1] : nil) {
                let (agents, nextIndex) = parseSubagentGroup(lines: lines, startIndex: i)
                if !agents.isEmpty {
                    let key = agents.first?.name ?? ""
                    emit("subagent", key) { .subagentGroup(id: $0, agents: agents) }
                    i = nextIndex
                    continue
                }
            }

            // 4. Markdown pipe table (`| Col1 | Col2 |` + `| --- | --- |`)
            if let (headers, rows, nextIndex) = parseMarkdownPipeTable(lines: lines, startIndex: i) {
                let tableKey = headers.joined(separator: "\u{1F}") + "\n" + rows.map { $0.joined(separator: "\u{1F}") }.joined(separator: "\n")
                emit("table", tableKey) { .table(id: $0, headers: headers, rows: rows) }
                i = nextIndex
                continue
            }

            // 5. Box-drawing table (structured `.table`), rounded box callout (`.systemEvent(.callout)`), or fallback diagram (`.codeBlock`)
            if isBoxDrawingTableStart(lines: lines, at: i) {
                let (tableLines, nextIndex) = collectBoxDrawingTableLines(lines: lines, startIndex: i)
                i = nextIndex
                if let (headers, rows) = parseBoxDrawingTable(from: tableLines) {
                    let tableKey = headers.joined(separator: "\u{1F}") + "\n" + rows.map { $0.joined(separator: "\u{1F}") }.joined(separator: "\n")
                    emit("table", tableKey) { .table(id: $0, headers: headers, rows: rows) }
                } else if let callout = parseRoundedBoxCallout(from: tableLines) {
                    emit("event:callout", callout.title) { .systemEvent(id: $0, event: callout) }
                } else {
                    let tableText = dedent(tableLines).joined(separator: "\n")
                    emit("code", tableText) { .codeBlock(id: $0, text: tableText) }
                }
                continue
            }

            // 6. Explicit Markdown heading (`# `, `## `, `### `)
            if let (level, title) = extractMarkdownHeading(trimmed) {
                emit("h\(level)", title) { .heading(id: $0, level: level, text: title) }
                i += 1
                continue
            }

            // 7a. Standalone Codex slash command echo at column 0 (`/status`, `/mcp`, `/compact`) followed by blank line + output
            if isStandaloneSlashCommandEcho(lines: lines, at: i) {
                emit("prompt", trimmed) { .userPrompt(id: $0, text: trimmed) }
                i += 1
                continue
            }

            // 7b. User prompt (`> ...`, `❯ ...`, or `› ...`)
            if let promptStart = extractUserPromptPrefix(trimmed) {
                let promptGlyph = trimmed.first
                var text = promptStart
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty {
                        var j = i + 1
                        while j < lines.count && lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                            j += 1
                        }
                        if j < lines.count,
                           shouldContinueUserPromptAcrossBlankLine(
                               lines: lines,
                               nextNonEmptyIndex: j,
                               promptGlyph: promptGlyph,
                               hasClaudeWidth: claudeWidth != nil
                           ) {
                            let resumed = lines[j]
                            let resumedTrimmed = resumed.trimmingCharacters(in: .whitespaces)
                            let relIndent = String(repeating: " ", count: max(0, leadingSpaces(resumed) - 2))
                            text += text.isEmpty ? (relIndent + resumedTrimmed) : ("\n\n" + relIndent + resumedTrimmed)
                            i = j + 1
                            continue
                        }
                        break
                    }
                    if isUserPromptHardBoundary(next, trimmed: nextTrimmed) {
                        break
                    }
                    // A prompt pinned above a fullscreen view is followed by whatever was scrolled there.
                    if blocks.isEmpty, claudeWidth != nil,
                       next.range(of: #"^ {5,}\d+ (?:[+\- ]|$)"#, options: .regularExpression) != nil {
                        break
                    }
                    text = joinUserPromptRow(
                        text,
                        previousRow: lines[i - 1],
                        nextRow: next,
                        paneWidth: detectedPaneWidth
                    )
                    i += 1
                }
                if !text.isEmpty {
                    emit("prompt", text) { .userPrompt(id: $0, text: text) }
                }
                continue
            }

            // 8. Consecutive status / tool / thinking events -> grouped into one collapsible block
            if extractStatusPrefix(trimmed) != nil {
                var steps: [ReaderStatusStep] = []
                var stepID = 0
                var inChecklist = false
                var previousRawLine: String?
                while i < lines.count {
                    let rawLine = lines[i]
                    let curTrimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if curTrimmed.isEmpty {
                        // Allow single blank line inside consecutive status lines if followed by another non-subagent status line.
                        if i + 1 < lines.count {
                            let peekTrimmed = lines[i + 1].trimmingCharacters(in: .whitespaces)
                            let peekNext = i + 2 < lines.count ? lines[i + 2] : nil
                            if extractStatusPrefix(peekTrimmed) != nil && !isSubagentTriggerLine(peekTrimmed, nextLine: peekNext) {
                                i += 1
                                continue
                            }
                        }
                        break
                    }
                    if isTransientTipLine(curTrimmed) {
                        i += 1
                        continue
                    }
                    if isSubagentTriggerLine(curTrimmed, nextLine: i + 1 < lines.count ? lines[i + 1] : nil) {
                        break
                    }
                    if let subSummary = extractToolSubResult(curTrimmed) {
                        if let (checkIcon, checkText) = extractChecklistItem(subSummary) {
                            inChecklist = true
                            steps.append(ReaderStatusStep(id: stepID, icon: checkIcon, text: checkText))
                            stepID += 1
                        } else {
                            inChecklist = false
                            let cleaned = cleanStatusStepText(subSummary)
                            if !cleaned.isEmpty {
                                steps.append(ReaderStatusStep(id: stepID, icon: "arrow.turn.down.right", text: cleaned))
                                stepID += 1
                            }
                        }
                        previousRawLine = rawLine
                        i += 1
                        continue
                    }
                    if inChecklist, leadingSpaces(rawLine) >= 2,
                       let (checkIcon, checkText) = extractChecklistItem(curTrimmed) {
                        steps.append(ReaderStatusStep(id: stepID, icon: checkIcon, text: checkText))
                        stepID += 1
                        previousRawLine = rawLine
                        i += 1
                        continue
                    }
                    if let (icon, body) = extractStatusPrefix(curTrimmed) {
                        inChecklist = (icon == "ellipsis.circle")
                        steps.append(ReaderStatusStep(id: stepID, icon: icon, text: body))
                        stepID += 1
                        previousRawLine = rawLine
                        i += 1
                        continue
                    }
                    if let lastStep = steps.last,
                       let prevRaw = previousRawLine,
                       isWrappedStatusContinuation(
                           previousStep: lastStep,
                           previousRawLine: prevRaw,
                           currentLine: rawLine,
                           currentTrimmed: curTrimmed,
                           nextLine: i + 1 < lines.count ? lines[i + 1] : nil,
                           paneWidth: detectedPaneWidth
                       ) {
                        let merged = cleanStatusStepText(joinStatusContinuation(lastStep.text, curTrimmed))
                        steps[steps.count - 1] = ReaderStatusStep(id: lastStep.id, icon: lastStep.icon, text: merged)
                        previousRawLine = rawLine
                        i += 1
                        continue
                    }
                    break
                }
                if !steps.isEmpty {
                    let key = steps.first?.text ?? ""
                    emit("status", key) { .statusGroup(id: $0, steps: steps) }
                }
                continue
            }

            // 7. Bullet or numbered list item (including bare orphan bullet markers `•` wrapped onto their own line)
            let parsedListStart: (marker: String, firstBody: String, baseIndent: Int, startAdvance: Int)? = {
                if let (marker, firstBody) = extractListItem(trimmed) {
                    return (marker, firstBody, leadingSpaces(line), 1)
                }
                if isStandaloneBulletMarker(trimmed) {
                    if i + 1 < lines.count {
                        let next = lines[i + 1]
                        let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                        if !nextTrimmed.isEmpty && !isStructuralBoundary(nextTrimmed) {
                            return ("•", nextTrimmed, leadingSpaces(line), 2)
                        }
                    }
                    return nil
                }
                return nil
            }()
            if isStandaloneBulletMarker(trimmed) && parsedListStart == nil {
                // Orphan bullet glyph at EOF or immediately before a structural boundary — drop instead of emitting `.paragraph("•")`.
                i += 1
                continue
            }
            if let listStart = parsedListStart {
                let marker = listStart.marker
                let baseIndent = listStart.baseIndent
                // Claude's top-level list sits at column 2 and nests by 2 (bullets) or 3 (ordinals).
                // agy/codex sit at column 2 and nest by 4 spaces (2 -> 0, 6 -> 1, 10 -> 2, 14 -> 3);
                // standard Markdown indents by 4 spaces (0 -> 0, 4 -> 1, 8 -> 2, 12 -> 3).
                let indentLevel: Int
                if claudeWidth != nil {
                    indentLevel = min(3, max(0, (baseIndent - 2) / 2))
                } else if baseIndent <= 3 {
                    indentLevel = 0
                } else {
                    indentLevel = min(3, baseIndent / 4)
                }
                var text = listStart.firstBody
                i += listStart.startAdvance
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty || isStructuralBoundary(nextTrimmed) {
                        break
                    }
                    // When a real terminal pane width is known, a short line that did NOT wrap
                    // (e.g. a standalone heading or footnote directly below a list item) starts a new block.
                    if claudeWidth == nil,
                       let width = detectedPaneWidth,
                       !isForcedWrap(previousRow: lines[i - 1], nextRow: nextTrimmed, paneWidth: width),
                       leadingSpaces(next) <= baseIndent,
                       isImplicitSectionHeading(
                           nextTrimmed,
                           previousBlock: nil,
                           precededByBlank: false,
                           nextLine: i + 1 < lines.count ? lines[i + 1] : nil,
                           nextNonBlankLine: nextNonEmptyLine(in: lines, after: i),
                           paneWidth: width
                       ) {
                        break
                    }
                    text = joinWrapped(text, previousRow: lines[i - 1], nextRow: next)
                    i += 1
                }
                text = ClaudeTranscriptParser.strippingSummaryMarker(text)
                emit("li:\(marker):\(indentLevel)", text) { .bulletItem(id: $0, marker: marker, indentLevel: indentLevel, text: text) }
                continue
            }

            // 8. Implicit TUI section heading (short standalone line right after divider, blank line, or section boundary)
            let precededByBlank = i == 0 || lines[i - 1].trimmingCharacters(in: .whitespaces).isEmpty
            if isImplicitSectionHeading(
                trimmed,
                previousBlock: blocks.last,
                precededByBlank: precededByBlank,
                nextLine: i + 1 < lines.count ? lines[i + 1] : nil,
                nextNonBlankLine: nextNonEmptyLine(in: lines, after: i),
                paneWidth: detectedPaneWidth
            ) {
                let headingLevel: Int
                if case .divider = blocks.last {
                    // Remove redundant divider immediately above an explicit section title.
                    blocks.removeLast()
                    headingLevel = 2
                } else {
                    headingLevel = trimmed.hasSuffix("：") || trimmed.hasSuffix(":") ? 3 : 2
                }
                let displayTitle = (headingLevel == 3 && (trimmed.hasSuffix("：") || trimmed.hasSuffix(":")))
                    ? String(trimmed.dropLast())
                    : trimmed
                emit("h\(headingLevel)", displayTitle) { .heading(id: $0, level: headingLevel, text: displayTitle) }
                i += 1
                continue
            }

            // 8a. Claude bold section label (bold is lost in text mode): short column-2 line sitting directly on a list.
            if claudeWidth != nil, leadingSpaces(line) == 2, i > 0, i + 1 < lines.count,
               lines[i - 1].allSatisfy(\.isWhitespace),
               extractListItem(lines[i + 1].trimmingCharacters(in: .whitespaces)) != nil,
               tableDisplayWidth(trimmed) <= 28,
               let last = trimmed.last, !"。！？.!?,;；，：:)）".contains(last) {
                emit("h3", trimmed) { .heading(id: $0, level: 3, text: trimmed) }
                i += 1
                continue
            }

            // 8b. TUI blockquote lines (`│ ...` / `┃ ...`) emitted by CLI renderers for Markdown `> ...`.
            // Runs after box-drawing tables so multi-column tables are never mistaken for blockquotes.
            if let firstQuote = extractBlockquoteRail(trimmed) {
                var quoteText = firstQuote
                i += 1
                while i < lines.count {
                    let nextTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty {
                        break
                    }
                    if let railBody = extractBlockquoteRail(nextTrimmed) {
                        if !railBody.isEmpty {
                            quoteText = joinReflowed(quoteText, railBody)
                        }
                        i += 1
                        continue
                    }
                    if isStructuralBoundary(nextTrimmed) {
                        break
                    }
                    quoteText = joinReflowed(quoteText, nextTrimmed)
                    i += 1
                }
                if !quoteText.isEmpty {
                    emit("quote", quoteText) { .blockquote(id: $0, text: quoteText) }
                }
                continue
            }

            // 8c. Claude Code assistant prose (`⏺ <text>` that was not classified as a tool call in step 8)
            if trimmed.hasPrefix("⏺ ") {
                let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !body.isEmpty {
                    if let (level, title) = extractMarkdownHeading(body) {
                        emit("h\(level)", title) { .heading(id: $0, level: level, text: title) }
                        i += 1
                        continue
                    }
                    if let (marker, firstBody) = extractListItem(body) {
                        var text = firstBody
                        i += 1
                        while i < lines.count {
                            let next = lines[i]
                            let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                            if nextTrimmed.isEmpty || isStructuralBoundary(nextTrimmed) {
                                break
                            }
                            text = joinWrapped(text, previousRow: lines[i - 1], nextRow: next)
                            i += 1
                        }
                        text = ClaudeTranscriptParser.strippingSummaryMarker(text)
                        emit("li:\(marker):0", text) { .bulletItem(id: $0, marker: marker, indentLevel: 0, text: text) }
                        continue
                    }
                    var paragraph = body
                    i += 1
                    while i < lines.count {
                        let next = lines[i]
                        let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                        if nextTrimmed.isEmpty || isStructuralBoundary(nextTrimmed) {
                            break
                        }
                        paragraph = joinWrapped(paragraph, previousRow: lines[i - 1], nextRow: next)
                        i += 1
                    }
                    emitProse(paragraph)
                    continue
                }
                i += 1
                continue
            }

            // 9. Regular paragraph: reflow hard-wrapped lines while preserving intentional line breaks
            //    (headings, footnotes, and short standalone lines when terminal pane width is known).
            var paragraph = trimmed
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty || isStructuralBoundary(nextTrimmed) {
                    break
                }
                // Keep Markdown footnote definitions (`[1]: ...`) on separate rows instead of mashing them.
                if isFootnoteReferenceLine(nextTrimmed) {
                    break
                }
                if claudeWidth == nil, let width = detectedPaneWidth {
                    let prevRow = lines[i - 1]
                    if !isForcedWrap(previousRow: prevRow, nextRow: nextTrimmed, paneWidth: width) {
                        // A non-wrapped line followed by a heading or after a colon/footnote starts a new block.
                        if isImplicitSectionHeading(
                            nextTrimmed,
                            previousBlock: nil,
                            precededByBlank: false,
                            nextLine: i + 1 < lines.count ? lines[i + 1] : nil,
                            nextNonBlankLine: nextNonEmptyLine(in: lines, after: i),
                            paneWidth: width
                        ) || isFootnoteReferenceLine(prevRow.trimmingCharacters(in: .whitespaces)) {
                            break
                        }
                        paragraph += "\n" + nextTrimmed
                        i += 1
                        continue
                    }
                }
                paragraph = joinWrapped(paragraph, previousRow: lines[i - 1], nextRow: next)
                i += 1
            }
            emitProse(paragraph)
        }

        while case .divider = blocks.first { blocks.removeFirst() }
        while case .divider = blocks.last { blocks.removeLast() }

        // The spinner already says so.
        if claudeWidth != nil, case .statusGroup(let id, let steps)? = blocks.last, steps.contains(where: { $0.text.contains("… (") }),
           steps.contains(where: { $0.text == "Working…" }) {
            blocks[blocks.count - 1] = .statusGroup(id: id, steps: steps.filter { $0.text != "Working…" })
        }

        if claudeWidth != nil, let lastProse = blocks.lastIndex(where: {
            switch $0 {
            // Not a prompt: one can be queued while the step still runs.
            case .paragraph, .bulletItem: true
            default: false
            }
        }) {
            // Once Claude has written something below a step, that step is over, whatever its last seen state was.
            for index in blocks[..<lastProse].indices {
                guard case .statusGroup(let id, let steps) = blocks[index], steps.contains(where: { $0.icon == "ellipsis.circle" }) else { continue }
                let settled = steps.compactMap { step -> ReaderStatusStep? in
                    guard step.icon == "ellipsis.circle" else { return step }
                    if step.text == "Working…" || step.text.contains("… (") { return nil }
                    return ReaderStatusStep(id: step.id, icon: "circle.fill", text: step.text)
                }
                blocks[index] = .statusGroup(id: id, steps: settled)
            }
            blocks.removeAll { if case .statusGroup(_, let steps) = $0 { steps.isEmpty } else { false } }
        }

        if !roster.isEmpty {
            let id = stableID(kind: "subagent", content: "claude-roster")
            // The spinner stays last: it is what tells the poller that the agent is working.
            var index = blocks.count
            if case .statusGroup(_, let steps)? = blocks.last, steps.contains(where: { $0.icon == "ellipsis.circle" }) { index -= 1 }
            blocks.insert(.subagentGroup(id: id, agents: roster), at: index)
        }

        if !sidePanel.isEmpty { emitPlan(sidePanel, isSidePanel: true) }

        if let modal = extractedModal.modal {
            switch modal {
            case .document(let rows, let panel):
                emitPlan(rows, isSidePanel: false)
                emit("interactive:\(panel.kind.rawValue)", panel.title) { .interactivePanel(id: $0, panel: panel) }
            case .change(let change, let panel):
                emit("change:pending", "\(change.verb)|\(change.path ?? "")") { .fileChange(id: $0, change: change) }
                emit("interactive:\(panel.kind.rawValue)", panel.title) { .interactivePanel(id: $0, panel: panel) }
            case .metric(let panel):
                emit("metric", panel.title) { .metricPanel(id: $0, panel: panel) }
            case .interactive(let panel):
                emit("interactive:\(panel.kind.rawValue)", panel.title) { .interactivePanel(id: $0, panel: panel) }
            }
        }

        return blocks
    }

    /// Nothing rendered yet, or only the prompt Claude pins to the top of its fullscreen view.
    private static func isViewportStart(_ blocks: [ReaderBlock]) -> Bool {
        guard blocks.count <= 1 else { return false }
        guard let only = blocks.first else { return true }
        if case .userPrompt = only { return true }
        return false
    }

    /// Pane width of a Claude Code buffer, read off its full-width prompt-box rule. Nil for other CLIs.
    private static func claudePaneWidth(_ lines: [String]) -> Int? {
        guard lines.contains(where: { $0.hasPrefix("⏺ ") }) || ClaudeScreen.promptBox(lines) != nil else { return nil }
        let width = lines.lazy.filter { $0.hasPrefix("────") && ClaudeScreen.isRule($0) }.map(tableDisplayWidth).max() ?? 0
        return width >= 30 ? width : nil
    }

    /// Pane width for `agy` / `codex` / generic terminal buffers, read from full-width prompt-box rules
    /// (`─` repeated >= 60 times) so short standalone lines and headings are never falsely reflowed together.
    private static func genericPaneWidth(_ lines: [String]) -> Int? {
        let ruleWidth = lines.lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 60 && $0.allSatisfy { $0 == "─" || $0 == "━" } }
            .map(\.count)
            .max() ?? 0
        if ruleWidth >= 60 { return ruleWidth }
        let maxDataWidth = lines.lazy.map(tableDisplayWidth).max() ?? 0
        return maxDataWidth >= 90 ? maxDataWidth : nil
    }

    private static func isFootnoteReferenceLine(_ trimmed: String) -> Bool {
        trimmed.range(of: #"^\[\d+\]:\s+\S"#, options: .regularExpression) != nil
    }

    /// Width of the smallest breakable leading unit on `nextRow` (2 cells for CJK since terminals wrap
    /// between any CJK characters, or the first whitespace-delimited ASCII word).
    private static func firstBreakableUnitWidth(_ nextRow: String) -> Int {
        let trimmed = nextRow.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.unicodeScalars.first else { return 0 }
        if isCJK(first) { return 2 }
        var unit = ""
        for ch in trimmed {
            if ch.isWhitespace { break }
            if let scalar = ch.unicodeScalars.first, isCJK(scalar) { break }
            unit.append(ch)
        }
        return max(1, tableDisplayWidth(unit))
    }

    /// Terminals wrap when the next breakable unit would overflow the pane width.
    private static func isForcedWrap(previousRow: String, nextRow: String, paneWidth: Int?) -> Bool {
        guard let paneWidth else { return true }
        let previous = previousRow.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        let nextUnit = firstBreakableUnitWidth(nextRow)
        if tableDisplayWidth(previous) + 1 + nextUnit > paneWidth - 10 { return true }
        // Claude moves an unspaced run ("里，可以直接取真实数据。") to the next row whole, however short that leaves this one.
        guard let last = previous.last, !"。！？.!?:：;；".contains(last),
              let run = nextRow.split(whereSeparator: \.isWhitespace).first,
              run.unicodeScalars.contains(where: isCJK) else { return false }
        return tableDisplayWidth(previous) + 1 + tableDisplayWidth(String(run)) > paneWidth
    }

    private static func joinTerminalRows(_ text: String, previousRow: String, nextRow: String, paneWidth: Int?) -> String {
        let body = nextRow.trimmingCharacters(in: .whitespaces)
        if isForcedWrap(previousRow: previousRow, nextRow: body, paneWidth: paneWidth) {
            // A URL that filled the row was cut mid-token.
            if let paneWidth, tableDisplayWidth(previousRow) >= paneWidth - 3,
               text.split(whereSeparator: \.isWhitespace).last?.contains("://") == true {
                return text + body
            }
            return joinReflowed(text, body)
        }
        return text + "\n" + String(repeating: " ", count: max(0, leadingSpaces(nextRow) - 2)) + body
    }

    /// Claude renders fenced code without its fences. Only multi-row ASCII text with code punctuation qualifies.
    private static func looksLikeUnfencedCode(_ text: String) -> Bool {
        let rows = text.components(separatedBy: "\n")
        guard rows.count >= 2, text.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        if rows.contains(where: isCodeRow), rows.dropFirst().contains(where: { leadingSpaces($0) >= 2 }) { return true }
        let hits = rows.filter { row in
            let t = row.trimmingCharacters(in: .whitespaces)
            return t.hasSuffix("{") || t.hasSuffix("}") || t.hasSuffix(";") || t.hasSuffix(")") || t.hasSuffix("\\")
                || t.hasPrefix("$ ") || t.hasPrefix("import ") || t.hasPrefix("#!")
                || t.contains(" = ") || t.contains("&&") || t.contains(" --")
        }.count
        return hits * 2 >= rows.count
    }

    /// Rows that read as code on their own: definitions, assignments, bare calls.
    private static func isCodeRow(_ text: String) -> Bool {
        let row = text.components(separatedBy: "\n")[0].trimmingCharacters(in: .whitespaces)
        guard row.unicodeScalars.allSatisfy(\.isASCII) else { return false }
        return row.range(
            of: #"^(?:(?:async )?(?:def|class|func|fn|function|struct|enum|interface|impl) \w.*[:({]\s*$|(?:let|const|var) \w+\s*[:=]|(?:from \S+ )?import [\w{*]|return\b.*[\w)\];]$|[\w.]+\(.*\);?$|[\w.\[\]]+ = \S|#!/|@\w+)"#,
            options: .regularExpression
        ) != nil
    }

    static func strippingBottomChrome(_ rawLines: [String]) -> [String] { stripBottomTUIChrome(rawLines) }

    private static func stripBottomTUIChrome(_ rawLines: [String]) -> [String] {
        var lines = rawLines
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return lines }

        var strippedInputPromptBox = false
        if let box = ClaudeScreen.promptBox(lines) {
            // Whatever Claude prints from the box down (mode bar, update notes, agent roster) is chrome.
            let width = tableDisplayWidth(lines[box.bottom])
            strippedInputPromptBox = true
            lines = Array(lines[..<box.top])
            // Right-aligned hint directly above the box ("talk with Claude out loud · /voice call").
            if let last = lines.last, leadingSpaces(last) >= 10, tableDisplayWidth(last) >= width - 6 {
                lines.removeLast()
            }
            while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
            guard !lines.isEmpty else { return lines }
        }

        var cutIndex = lines.count
        var scan = lines.count - 1
        let minScan = max(0, lines.count - 26)

        while scan >= minScan {
            let trimmed = lines[scan].trimmingCharacters(in: .whitespaces)
            let cleanedBraille = trimmed.hasPrefix("›") ? stripBrailleScalars(trimmed) : trimmed
            let lower = cleanedBraille.lowercased()

            let isStatusLine = extractStatusPrefix(trimmed) != nil
            let isWarningFooter = lower.contains("f2 to view") && (lower.contains("warning") || lower.contains("⚠"))
            let isCodexIdlePrompt = isCodexIdlePromptLine(cleanedBraille)
            let isCodexModelBar = isCodexModelStatusBar(cleanedBraille)
            let isAgyModePrompt = lower.hasPrefix("> auto mode:") || lower.hasPrefix("> plan mode:") || lower.hasPrefix("> default mode:")
            let isClaudeEffortHint = trimmed.hasPrefix("◐") && lower.contains("/effort")
            let isClaudeUpdateHint = (trimmed.hasPrefix("✔ ") || trimmed.hasPrefix("✓ ")) && lower.contains("update installed")
            let isClaudeModeBar = (trimmed.hasPrefix("⏵⏵") || trimmed.hasPrefix("⏸"))
                && (lower.contains("mode on") || lower.contains("shift+tab to cycle")
                    || lower.contains("permissions on") || lower.contains("edits on"))
            let isClaudeTranscriptFooter = lower.hasPrefix("showing detailed transcript") && lower.contains("ctrl+o")
            let isClaudeGhostPrompt: Bool = {
                guard trimmed.hasPrefix("❯ Try \"") || trimmed.hasPrefix("❯ Try “") else { return false }
                let hasDividerBelow = (scan + 1 < lines.count)
                    && isDividerLine(lines[scan + 1].trimmingCharacters(in: .whitespaces))
                return hasDividerBelow && cutIndex <= scan + 1
            }()

            // Unsent single-line draft inside the desktop prompt box (rule above and below).
            let isClaudeDraft = !strippedInputPromptBox
                && (trimmed.hasPrefix("❯ ") || trimmed.hasPrefix("> "))
                && scan > 0 && scan + 1 < lines.count
                && cutIndex <= scan + 1
                && isDividerLine(lines[scan - 1].trimmingCharacters(in: .whitespaces))
                && isDividerLine(lines[scan + 1].trimmingCharacters(in: .whitespaces))
                && abs(lines[scan - 1].trimmingCharacters(in: .whitespaces).count - lines[scan + 1].trimmingCharacters(in: .whitespaces).count) <= 4
            // Right-aligned notice Claude hangs directly above the prompt box.
            let isRightAlignedNotice: Bool = {
                guard leadingSpaces(lines[scan]) >= 2, scan > 0, scan + 1 < lines.count,
                      lines[scan - 1].allSatisfy(\.isWhitespace) else { return false }
                let below = lines[scan + 1].trimmingCharacters(in: .whitespaces)
                guard isDividerLine(below) else { return false }
                return tableDisplayWidth(lines[scan]) >= below.count - 6
            }()

            let isBarePromptLine = trimmed == ">" || trimmed == "❯" || trimmed == "›"
            let isFooterNoise = trimmed.isEmpty
                || isClaudeDraft
                || isRightAlignedNotice
                || isDividerLine(trimmed)
                || isBarePromptLine
                || isWarningFooter
                || isCodexIdlePrompt
                || isCodexModelBar
                || isAgyModePrompt
                || isClaudeEffortHint
                || isClaudeUpdateHint
                || isClaudeModeBar
                || isClaudeTranscriptFooter
                || isClaudeGhostPrompt
                || (!isStatusLine && footerNoiseMarkers.contains(where: { lower.contains($0) }))
                || (lower.contains("auto ·") && lower.contains("·"))
                || (trimmed.hasPrefix("· ") && trimmed.count < 20 && trimmed.dropFirst(2).unicodeScalars.allSatisfy(\.isASCII) && trimmed.contains(where: \.isNumber))

            if isFooterNoise {
                if isBarePromptLine || isClaudeDraft || isClaudeGhostPrompt || isCodexIdlePrompt || isAgyModePrompt {
                    strippedInputPromptBox = true
                }
                cutIndex = scan
                scan -= 1
                continue
            }

            // Multi-line unsent draft sitting inside the desktop prompt box (matched full-width rule above & below).
            if !strippedInputPromptBox,
               cutIndex < lines.count {
                let bottomRule = lines[cutIndex].trimmingCharacters(in: .whitespaces)
                if isDividerLine(bottomRule), bottomRule.count >= 40 {
                    var up = scan
                    let limit = max(0, scan - 12)
                    var foundPromptTop: Int?
                    while up > limit {
                        let upLine = lines[up]
                        let upTrimmed = upLine.trimmingCharacters(in: .whitespaces)
                        if upTrimmed.isEmpty {
                            up -= 1
                            continue
                        }
                        if isDividerLine(upTrimmed) {
                            break
                        }
                        if upTrimmed.hasPrefix("❯ ") || upTrimmed.hasPrefix("> ") || upTrimmed.hasPrefix("› ") {
                            let topRule = lines[up - 1].trimmingCharacters(in: .whitespaces)
                            if isDividerLine(topRule), abs(topRule.count - bottomRule.count) <= 4 {
                                foundPromptTop = up - 1
                            }
                            break
                        }
                        if isUserPromptHardBoundary(upLine, trimmed: upTrimmed) {
                            break
                        }
                        up -= 1
                    }
                    if let topRuleIdx = foundPromptTop {
                        strippedInputPromptBox = true
                        cutIndex = topRuleIdx
                        scan = topRuleIdx - 1
                        continue
                    }
                }
            }
            break
        }

        return Array(lines[..<cutIndex])
    }

    /// Hard turn / TUI boundaries that terminate a `.userPrompt` block even without a preceding blank line.
    /// Deliberately excludes Markdown constructs (`1. `, `- `, `# `, indented `> `, ``` fences, `| table |`)
    /// so multi-line user prompts containing structured text never leak outside the prompt box.
    private static func isUserPromptHardBoundary(_ line: String, trimmed: String) -> Bool {
        if isDividerLine(trimmed) { return true }
        if isTransientTipLine(trimmed) { return true }
        if isBrailleArtLine(trimmed) { return true }
        if isClaudeVerboseTimestampLine(line, trimmed: trimmed) { return true }
        if trimmed.hasPrefix("⎿") { return true }
        if trimmed.hasPrefix("⏺ ") || trimmed.hasPrefix("✻ ") || trimmed.hasPrefix("※ recap:") { return true }
        if parseCompactionDividerTitle(trimmed) != nil { return true }
        if parseCodexCompactedLine(trimmed) != nil { return true }
        if parseTurnSummaryLine(trimmed) != nil { return true }
        if trimmed.hasPrefix(">_ OpenAI Codex") || trimmed.hasPrefix("🔌") { return true }
        let cleanedBraille = trimmed.hasPrefix("›") ? stripBrailleScalars(trimmed) : trimmed
        if isCodexIdlePromptLine(cleanedBraille) || isCodexModelStatusBar(cleanedBraille) { return true }
        if leadingSpaces(line) == 0 {
            if extractUserPromptPrefix(trimmed) != nil { return true }
            if extractStatusPrefix(trimmed) != nil { return true }
            if isSubagentTriggerLine(trimmed, nextLine: nil) { return true }
            if trimmed.hasPrefix("• ") || trimmed.hasPrefix("⚠ ") || trimmed.hasPrefix("└ ") { return true }
        }
        return false
    }

    /// Determines whether an indented paragraph after a blank line still belongs to a multi-paragraph
    /// user prompt (as opposed to an unprefixed `agy` plain assistant reply like `> Reply OK\n\n  OK`).
    private static func shouldContinueUserPromptAcrossBlankLine(
        lines: [String],
        nextNonEmptyIndex: Int,
        promptGlyph: Character?,
        hasClaudeWidth: Bool
    ) -> Bool {
        let candidate = lines[nextNonEmptyIndex]
        let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
        guard !candidateTrimmed.isEmpty else { return false }
        guard leadingSpaces(candidate) >= 2 else { return false }
        guard !isUserPromptHardBoundary(candidate, trimmed: candidateTrimmed) else { return false }
        // Claude's collapsed tool rows sit in the same column as a second prompt paragraph.
        if promptGlyph == "❯", ClaudeTranscriptParser.isToolRow(lines: lines, at: nextNonEmptyIndex) { return false }

        // Look ahead up to 60 lines for an unmistakable assistant turn marker before the next divider
        // or next user prompt. If one appears, this indented block sits strictly between the user's
        // prompt start and the assistant's turn start, so it belongs inside `.userPrompt`.
        let scanLimit = min(lines.count, nextNonEmptyIndex + 60)
        for idx in (nextNonEmptyIndex + 1)..<scanLimit {
            let row = lines[idx]
            let t = row.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if isDividerLine(t) { return false }
            if leadingSpaces(row) == 0, extractUserPromptPrefix(t) != nil { return false }

            if t.hasPrefix("⏺ ") || t.hasPrefix("✻ ") || t.hasPrefix("⎿") { return true }
            if leadingSpaces(row) == 0 {
                if extractStatusPrefix(t) != nil { return true }
                if isSubagentTriggerLine(t, nextLine: idx + 1 < lines.count ? lines[idx + 1] : nil) { return true }
                // For `agy` (`>` prompt), a later `• ` bullet is frequently part of the assistant's own
                // response rather than a turn-start marker; only treat `• `/`⚠ ` as turn boundaries for
                // Codex/Claude (`›`/`❯`) or when appearing immediately after the candidate block.
                if (promptGlyph != ">" || idx <= nextNonEmptyIndex + 3) && (t.hasPrefix("• ") || t.hasPrefix("⚠ ")) {
                    return true
                }
            }
            if parseTurnSummaryLine(t) != nil || parseCodexCompactedLine(t) != nil { return true }
        }

        // At EOF with no reply emitted yet, Claude (`❯`) and Codex (`›`) never emit unprefixed
        // 2-space-indented assistant prose, so trailing indented lines belong to the prompt itself.
        if promptGlyph == "❯" || promptGlyph == "›" || hasClaudeWidth {
            return true
        }
        return false
    }

    /// Appends a continuation row inside `.userPrompt`: preserves intentional line breaks for
    /// structured lines (lists, headings, code fences, quotes, deeper indents) and short rows,
    /// while rejoining desktop terminal soft-wraps near `paneWidth`.
    private static func joinUserPromptRow(
        _ text: String,
        previousRow: String,
        nextRow: String,
        paneWidth: Int?
    ) -> String {
        let trimmedNext = nextRow.trimmingCharacters(in: .whitespaces)
        let indent = leadingSpaces(nextRow)
        let startsStructuredLine = extractListItem(trimmedNext) != nil
            || extractMarkdownHeading(trimmedNext) != nil
            || trimmedNext.hasPrefix("```")
            || trimmedNext.hasPrefix("> ")
            || (trimmedNext.hasPrefix("|") && trimmedNext.filter({ $0 == "|" }).count >= 2)
            || indent >= 4

        if startsStructuredLine {
            let relIndent = String(repeating: " ", count: max(0, indent - 2))
            return text.isEmpty ? (relIndent + trimmedNext) : (text + "\n" + relIndent + trimmedNext)
        }
        return joinTerminalRows(text, previousRow: previousRow, nextRow: nextRow, paneWidth: paneWidth)
    }

    private static func isStructuralBoundary(_ trimmed: String) -> Bool {
        if isDividerLine(trimmed) { return true }
        if isTransientTipLine(trimmed) { return true }
        if isBrailleArtLine(trimmed) { return true }
        if isClaudeVerboseTimestampLine(trimmed, trimmed: trimmed) { return true }
        if trimmed.hasPrefix("```") { return true }
        if trimmed.hasPrefix("⎿") || trimmed.hasPrefix("└ ") || trimmed.hasPrefix("⏺ ") { return true }
        if trimmed.hasPrefix("▎") || trimmed.hasPrefix("※ recap:") { return true }
        if parseCompactionDividerTitle(trimmed) != nil { return true }
        if parseCodexCompactedLine(trimmed) != nil { return true }
        if parseTurnSummaryLine(trimmed) != nil { return true }
        if trimmed.hasPrefix(">_ OpenAI Codex") || trimmed.hasPrefix("🔌") { return true }
        if isSubagentTriggerLine(trimmed, nextLine: nil) { return true }
        if isBoxDrawingTableLine(trimmed) { return true }
        if trimmed.hasPrefix("|") && trimmed.filter({ $0 == "|" }).count >= 2 { return true }
        if extractMarkdownHeading(trimmed) != nil { return true }
        if extractUserPromptPrefix(trimmed) != nil { return true }
        if extractStatusPrefix(trimmed) != nil { return true }
        if extractListItem(trimmed) != nil { return true }
        if isStandaloneBulletMarker(trimmed) { return true }
        if extractBlockquoteRail(trimmed) != nil { return true }
        return false
    }

    private static func isStandaloneBulletMarker(_ trimmed: String) -> Bool {
        trimmed == "•" || trimmed == "·" || trimmed == "▪" || trimmed == "‣"
    }

    /// Parses live checklist sub-items hanging under `N/M steps · ...` (`✓ Done`, `● Active`, `○ Pending`, `✗ Failed`).
    private static func extractChecklistItem(_ trimmed: String) -> (String, String)? {
        let prefixes: [(String, String)] = [
            ("✓ ", ReaderStatusStep.checklistDoneIcon),
            ("✔ ", ReaderStatusStep.checklistDoneIcon),
            ("☑ ", ReaderStatusStep.checklistDoneIcon),
            ("● ", ReaderStatusStep.checklistActiveIcon),
            ("○ ", ReaderStatusStep.checklistPendingIcon),
            ("☐ ", ReaderStatusStep.checklistPendingIcon),
            ("✗ ", ReaderStatusStep.checklistFailedIcon),
            ("✘ ", ReaderStatusStep.checklistFailedIcon),
        ]
        for (prefix, icon) in prefixes where trimmed.hasPrefix(prefix) {
            let body = cleanStatusStepText(String(trimmed.dropFirst(prefix.count)))
            if !body.isEmpty {
                return (icon, body)
            }
        }
        return nil
    }

    /// Detects soft-wrapped tail fragments of a status step in narrow panes (e.g. `… 60 more actions (... 2\nf...`
    /// or `... 29 comman\nt...`) so they rejoin their step instead of splitting the status group into two cards.
    private static func isWrappedStatusContinuation(
        previousStep: ReaderStatusStep,
        previousRawLine: String,
        currentLine: String,
        currentTrimmed: String,
        nextLine: String?,
        paneWidth: Int?
    ) -> Bool {
        guard !currentTrimmed.isEmpty else { return false }
        if isUserPromptHardBoundary(currentLine, trimmed: currentTrimmed) { return false }
        if isStandaloneBulletMarker(currentTrimmed) || extractListItem(currentTrimmed) != nil { return false }
        if extractMarkdownHeading(currentTrimmed) != nil || currentTrimmed.hasPrefix("```") { return false }
        if extractBlockquoteRail(currentTrimmed) != nil { return false }

        let openParens = previousStep.text.filter { $0 == "(" }.count
        let closeParens = previousStep.text.filter { $0 == ")" }.count
        let hasUnclosedParen = openParens > closeParens

        let prevWidth = tableDisplayWidth(previousRawLine.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression))
        let nearWrapEdge = paneWidth.map { prevWidth >= max(24, $0 - 8) } ?? false

        let nextContinuesStatus: Bool = {
            guard let nextTrimmed = nextLine?.trimmingCharacters(in: .whitespaces), !nextTrimmed.isEmpty else {
                return false
            }
            return extractStatusPrefix(nextTrimmed) != nil
                || extractToolSubResult(nextTrimmed) != nil
                || extractChecklistItem(nextTrimmed) != nil
        }()

        let looksLikeTruncatedTail = currentTrimmed.count <= 48 && (
            currentTrimmed.hasSuffix("...")
                || currentTrimmed.hasSuffix("…")
                || currentTrimmed.hasSuffix(")")
                || currentTrimmed.lowercased().hasSuffix("failed")
                || currentTrimmed.lowercased().hasSuffix("expand)")
        )

        if hasUnclosedParen && (nextContinuesStatus || looksLikeTruncatedTail || nearWrapEdge) {
            return true
        }
        if nextContinuesStatus && (looksLikeTruncatedTail || nearWrapEdge || leadingSpaces(currentLine) >= 2) {
            return true
        }
        return false
    }

    private static func joinStatusContinuation(_ lhs: String, _ rhs: String) -> String {
        guard !lhs.isEmpty else { return rhs }
        guard !rhs.isEmpty else { return lhs }
        let lhsTrimmed = lhs.trimmingCharacters(in: .whitespaces)
        // Rejoin mid-word wraps (`comman` + `t...`, `f...` after `2 `) cleanly.
        if let last = lhsTrimmed.unicodeScalars.last, let first = rhs.unicodeScalars.first {
            let lastIsAlpha = CharacterSet.letters.contains(last)
            let firstIsLower = CharacterSet.lowercaseLetters.contains(first)
            if lastIsAlpha && firstIsLower && (rhs.count <= 12 || rhs.hasSuffix("...") || rhs.hasSuffix("…")) {
                return lhsTrimmed + rhs
            }
        }
        return joinReflowed(lhsTrimmed, rhs)
    }

    /// Matches single-rail TUI blockquote lines (`│ text`, `│text`, `┃ text`, or bare `│`) while rejecting
    /// multi-column box-drawing tables and tree branch continuations (`│ ⎿`, `│ └─`, `│ ├─`).
    private static func extractBlockquoteRail(_ trimmed: String) -> String? {
        guard let first = trimmed.first, first == "│" || first == "┃" else {
            return nil
        }
        guard countVerticalTableDelimiters(trimmed) == 1 else {
            return nil
        }
        let rest = trimmed.dropFirst()
        if rest.isEmpty {
            return ""
        }
        let body = rest.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("⎿") || body.hasPrefix("└") || body.hasPrefix("├") || body.hasPrefix("╰") {
            return nil
        }
        if body.hasPrefix("─") || body.hasPrefix("━") || body.hasPrefix("═") {
            return nil
        }
        return body
    }

    private static func isDividerLine(_ trimmed: String) -> Bool {
        guard trimmed.count >= 4 else { return false }
        return trimmed.unicodeScalars.allSatisfy { dividerChars.contains($0) || $0 == " " }
    }

    /// Matches transient tips shown by agy/claude while Working... (`└ Tip: Use /diff...`, `⎿ Tip: ...`).
    private static func isTransientTipLine(_ trimmed: String) -> Bool {
        var stripped = trimmed
        for prefix in ["└ ", "⎿ ", "╰ ", "├ ", "└", "⎿", "╰"] {
            if stripped.hasPrefix(prefix) {
                stripped = String(stripped.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        let lower = stripped.lowercased()
        return lower.hasPrefix("tip:") || lower.hasPrefix("tip：")
    }

    /// Matches indented tool result summary lines (`└ Read 42 lines`, `⎿  Wrote ...`) under status events.
    private static func extractToolSubResult(_ trimmed: String) -> String? {
        for prefix in ["└ ", "⎿ ", "╰ "] {
            if trimmed.hasPrefix(prefix) {
                let body = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !body.isEmpty && !isTransientTipLine(trimmed) && !body.contains("─") && !body.contains("│") {
                    return body
                }
            }
        }
        return nil
    }

    // MARK: - Box-Drawing & Markdown Pipe Table Parsing

    private static let tableRuleChars = CharacterSet(charactersIn: "─━═┼╬╋┬┴├┤┌┐└┘╔╗╚╝╠╣╦╩╭╮╯╰┏┓┗┛┣┫┳┻+- ")
    private static let tableBoxRuleOnlyChars = CharacterSet(charactersIn: "─━═┼╬╋┬┴├┤┌┐└┘╔╗╚╝╠╣╦╩╭╮╯╰┏┓┗┛┣┫┳┻")
    private static let tableJunctionChars = CharacterSet(charactersIn: "┼╬╋┬┴├┤┌┐└┘╔╗╚╝╠╣╦╩╭╮╯╰┏┓┗┛┣┫┳┻")
    private static let tableOpeningBorderStarts = CharacterSet(charactersIn: "┌╔╭┏")
    private static let tableClosingBorderStarts = CharacterSet(charactersIn: "└╚╰┗")
    private static let tableLeftBorderChars = CharacterSet(charactersIn: "┌├└╔╠╚╭╰┏┣┗")
    private static let tableRightBorderChars = CharacterSet(charactersIn: "┐┤┘╗╣╝╮╯┓┫┛")

    private static func isBoxDrawingTableLine(_ trimmed: String) -> Bool {
        if isBoxDrawingTableRuleLine(trimmed) && containsTableJunctionChar(trimmed) {
            return true
        }
        return isBoxDrawingTableDataLine(trimmed, allowLeadingSinglePipe: false)
    }

    private static func isBoxDrawingTableStart(lines: [String], at index: Int) -> Bool {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }

        if isOpeningTableBorder(trimmed) {
            return true
        }
        if isBoxDrawingTableRuleLine(trimmed) && containsTableJunctionChar(trimmed) {
            return index + 1 < lines.count
                && isBoxDrawingTableDataLine(lines[index + 1].trimmingCharacters(in: .whitespaces), allowLeadingSinglePipe: true)
        }
        if isBoxDrawingTableDataLine(trimmed, allowLeadingSinglePipe: false) {
            let verticalCount = countVerticalTableDelimiters(trimmed)
            if verticalCount >= 2 { return true }
            if index + 1 < lines.count {
                let nextTrimmed = lines[index + 1].trimmingCharacters(in: .whitespaces)
                if isBoxDrawingTableRuleLine(nextTrimmed) || isBoxDrawingTableDataLine(nextTrimmed, allowLeadingSinglePipe: true) {
                    return true
                }
            }
        }
        return false
    }

    private static func isBoxDrawingTableRuleLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        guard trimmed.unicodeScalars.allSatisfy({ tableRuleChars.contains($0) }) else {
            return false
        }
        let boxCount = trimmed.unicodeScalars.filter { tableBoxRuleOnlyChars.contains($0) }.count
        if boxCount >= 2 { return true }
        if boxCount >= 1 && containsTableJunctionChar(trimmed) { return true }
        // Support ASCII `+---+---+` table borders
        if trimmed.contains("+") && trimmed.contains("-") && trimmed.count >= 4 {
            return true
        }
        return false
    }

    private static func containsTableJunctionChar(_ trimmed: String) -> Bool {
        trimmed.unicodeScalars.contains { tableJunctionChars.contains($0) }
    }

    private static func isOpeningTableBorder(_ trimmed: String) -> Bool {
        guard isBoxDrawingTableRuleLine(trimmed), let first = trimmed.unicodeScalars.first else {
            return false
        }
        return tableOpeningBorderStarts.contains(first)
    }

    private static func isClosingTableBorder(_ trimmed: String) -> Bool {
        guard isBoxDrawingTableRuleLine(trimmed), let first = trimmed.unicodeScalars.first else {
            return false
        }
        return tableClosingBorderStarts.contains(first)
    }

    private static func countVerticalTableDelimiters(_ trimmed: String) -> Int {
        trimmed.filter { $0 == "│" || $0 == "║" || $0 == "┃" }.count
    }

    private static func isBoxDrawingTableDataLine(_ trimmed: String, allowLeadingSinglePipe: Bool) -> Bool {
        guard !trimmed.isEmpty else { return false }
        if isBoxDrawingTableRuleLine(trimmed) { return false }
        let count = countVerticalTableDelimiters(trimmed)
        guard count >= 1 else { return false }

        // Reject tree branch lines (`├─ foo`, `└─ foo`, `╰─ foo`) without column separators.
        if let first = trimmed.first, "├└╰".contains(first) {
            return false
        }
        // Reject tree continuation lines (`│  ⎿ ...`, `│  └─ ...`, `│  ├─ ...`).
        if let first = trimmed.first, "│║┃".contains(first) {
            let afterFirst = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            if afterFirst.hasPrefix("⎿") || afterFirst.hasPrefix("└") || afterFirst.hasPrefix("├") || afterFirst.hasPrefix("╰") {
                return false
            }
            if count == 1 && !allowLeadingSinglePipe {
                return false
            }
        }
        return true
    }

    private static func collectBoxDrawingTableLines(lines: [String], startIndex: Int) -> ([String], Int) {
        var collected: [String] = []
        var j = startIndex
        var hasOuterLeftBorder = false

        while j < lines.count {
            let cur = lines[j]
            let curTrimmed = cur.trimmingCharacters(in: .whitespaces)
            if curTrimmed.isEmpty { break }

            if collected.isEmpty {
                if let first = curTrimmed.unicodeScalars.first,
                   tableLeftBorderChars.contains(first) || curTrimmed.first == "│" || curTrimmed.first == "║" || curTrimmed.first == "┃" {
                    hasOuterLeftBorder = true
                }
            }

            if isBoxDrawingTableRuleLine(curTrimmed) {
                // Consume consecutive rule lines (handles wrapped `───┼───` across multiple terminal lines).
                var ruleEnd = j
                var sawJunction = false
                var sawClosing = false
                while ruleEnd < lines.count {
                    let rTrimmed = lines[ruleEnd].trimmingCharacters(in: .whitespaces)
                    guard !rTrimmed.isEmpty && isBoxDrawingTableRuleLine(rTrimmed) else { break }
                    if containsTableJunctionChar(rTrimmed) { sawJunction = true }
                    if isClosingTableBorder(rTrimmed) { sawClosing = true }
                    ruleEnd += 1
                }
                let nextIsData = ruleEnd < lines.count
                    && isBoxDrawingTableDataLine(lines[ruleEnd].trimmingCharacters(in: .whitespaces), allowLeadingSinglePipe: hasOuterLeftBorder)
                if nextIsData || sawClosing || sawJunction || collected.isEmpty {
                    collected.append(contentsOf: lines[j..<ruleEnd])
                    j = ruleEnd
                    if sawClosing && !nextIsData {
                        break
                    }
                    continue
                } else {
                    // Plain horizontal divider after table (not part of the table).
                    break
                }
            }

            // A single leading `│ ...` immediately below a borderless table (like `agy` tables where `│` is
            // only between columns) is a Markdown blockquote (`> ...`), NOT a table row!
            if !collected.isEmpty && !hasOuterLeftBorder && extractBlockquoteRail(curTrimmed) != nil {
                break
            }

            if isBoxDrawingTableDataLine(curTrimmed, allowLeadingSinglePipe: !collected.isEmpty && hasOuterLeftBorder) {
                collected.append(cur)
                j += 1
                continue
            }

            break
        }

        return (collected, j)
    }

    private enum TableRawEntry {
        case rule
        case data(String)
    }

    private static func parseBoxDrawingTable(from tableLines: [String]) -> (headers: [String], rows: [[String]])? {
        var entries: [TableRawEntry] = []
        var hasLeftBorder = false
        var hasRightBorder = false
        var verticalCounts: [Character: Int] = [:]

        for line in tableLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if isBoxDrawingTableRuleLine(trimmed) {
                if let first = trimmed.unicodeScalars.first, tableLeftBorderChars.contains(first) {
                    hasLeftBorder = true
                }
                if let last = trimmed.unicodeScalars.last, tableRightBorderChars.contains(last) {
                    hasRightBorder = true
                }
                if case .rule = entries.last {
                    // Collapse consecutive wrapped rule lines into one logical separator.
                } else {
                    entries.append(.rule)
                }
            } else {
                for ch in line where ch == "│" || ch == "║" || ch == "┃" {
                    verticalCounts[ch, default: 0] += 1
                }
                entries.append(.data(line))
            }
        }

        // Strip outer top/bottom border markers.
        while case .rule = entries.first { entries.removeFirst() }
        while case .rule = entries.last { entries.removeLast() }

        guard let delimiter = verticalCounts.max(by: { $0.value < $1.value })?.key else {
            return nil
        }

        // Infer outer borders from the first data line if no box corners were present.
        if !hasLeftBorder && !hasRightBorder,
           let firstData = entries.compactMap({ entry -> String? in
               if case .data(let line) = entry { return line }
               return nil
           }).first {
            let firstTrimmed = firstData.trimmingCharacters(in: .whitespaces)
            if firstTrimmed.first == delimiter && firstTrimmed.last == delimiter && countVerticalTableDelimiters(firstTrimmed) >= 2 {
                hasLeftBorder = true
                hasRightBorder = true
            }
        }

        // Split into segments separated by internal `.rule` markers.
        var segments: [[(raw: [String], trimmed: [String])]] = [[]]
        var columnCount = 0

        for entry in entries {
            switch entry {
            case .rule:
                if !(segments.last?.isEmpty ?? true) {
                    segments.append([])
                }
            case .data(let rawLine):
                let (rawCells, trimmedCells) = splitTableLine(
                    rawLine,
                    delimiter: delimiter,
                    stripLeftBorder: hasLeftBorder,
                    stripRightBorder: hasRightBorder,
                    unescapeBackslash: false
                )
                if columnCount == 0 {
                    columnCount = trimmedCells.count
                }
                guard columnCount >= 2 else { return nil }
                let normalizedRaw = normalizeCells(rawCells, to: columnCount, joinSeparator: " \(delimiter) ")
                let normalizedTrimmed = normalizeCells(trimmedCells, to: columnCount, joinSeparator: " \(delimiter) ")
                segments[segments.count - 1].append((raw: normalizedRaw, trimmed: normalizedTrimmed))
            }
        }

        segments = segments.filter { !$0.isEmpty }
        guard columnCount >= 2, !segments.isEmpty else { return nil }

        // Compute rendered inner column widths from raw slices (excluding ~2 padding spaces).
        var colWidths = Array(repeating: 1, count: columnCount)
        for segment in segments {
            for row in segment {
                for c in 0..<columnCount {
                    let w = max(1, tableDisplayWidth(row.raw[c]) - 2)
                    if w > colWidths[c] { colWidths[c] = w }
                }
            }
        }

        let headers: [String]
        let bodyRows: [[String]]

        if segments.count >= 2 {
            // Segment 0 is the header (possibly multi-line wrapped).
            headers = mergeTableCellRows(segments[0].map(\.trimmed), columnCount: columnCount)
            if segments.count == 2 {
                // Single body segment with no mid-row separators -> group wrapped lines into logical rows.
                bodyRows = groupTableBodyLines(segments[1], columnCount: columnCount, colWidths: colWidths)
            } else {
                // Explicit horizontal separators between body rows.
                bodyRows = segments.dropFirst().flatMap { segment in
                    [mergeTableCellRows(segment.map(\.trimmed), columnCount: columnCount)]
                }
            }
        } else {
            // No internal rule separator (e.g., `┌──┬──┐ / │ Key │ Value │ / └──┴──┘`).
            let grouped = groupTableBodyLines(segments[0], columnCount: columnCount, colWidths: colWidths)
            guard let firstRow = grouped.first else { return nil }
            headers = firstRow
            bodyRows = Array(grouped.dropFirst())
        }

        let cleanRows = bodyRows.filter { row in !row.allSatisfy(\.isEmpty) }
        guard headers.count >= 2, !headers.allSatisfy(\.isEmpty) else { return nil }
        return (headers, cleanRows)
    }

    private static func parseMarkdownPipeTable(lines: [String], startIndex: Int) -> (headers: [String], rows: [[String]], nextIndex: Int)? {
        guard startIndex + 1 < lines.count else { return nil }
        let headerTrimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        let sepTrimmed = lines[startIndex + 1].trimmingCharacters(in: .whitespaces)

        guard headerTrimmed.contains("|"), sepTrimmed.contains("|") else { return nil }
        guard isMarkdownTableSeparatorLine(sepTrimmed) else { return nil }

        let hasLeft = headerTrimmed.hasPrefix("|")
        let hasRight = headerTrimmed.hasSuffix("|")
        let (_, headerCells) = splitTableLine(
            headerTrimmed,
            delimiter: "|",
            stripLeftBorder: hasLeft,
            stripRightBorder: hasRight,
            unescapeBackslash: true
        )
        let columnCount = headerCells.count
        guard columnCount >= 2, !headerCells.allSatisfy(\.isEmpty) else { return nil }

        let (_, sepCells) = splitTableLine(
            sepTrimmed,
            delimiter: "|",
            stripLeftBorder: sepTrimmed.hasPrefix("|"),
            stripRightBorder: sepTrimmed.hasSuffix("|"),
            unescapeBackslash: false
        )
        guard sepCells.count >= 2 else { return nil }

        var rows: [[String]] = []
        var j = startIndex + 2
        while j < lines.count {
            let curTrimmed = lines[j].trimmingCharacters(in: .whitespaces)
            if curTrimmed.isEmpty || !curTrimmed.contains("|") {
                break
            }
            if isDividerLine(curTrimmed) || curTrimmed.hasPrefix("```") || isMarkdownTableSeparatorLine(curTrimmed) {
                break
            }
            let (_, rowCells) = splitTableLine(
                curTrimmed,
                delimiter: "|",
                stripLeftBorder: hasLeft || curTrimmed.hasPrefix("|"),
                stripRightBorder: hasRight || curTrimmed.hasSuffix("|"),
                unescapeBackslash: true
            )
            let normalized = normalizeCells(rowCells, to: columnCount, joinSeparator: " | ")
            if !normalized.allSatisfy(\.isEmpty) {
                rows.append(normalized)
            }
            j += 1
        }

        return (headerCells, rows, j)
    }

    private static func isMarkdownTableSeparatorLine(_ trimmed: String) -> Bool {
        guard trimmed.contains("|") && trimmed.contains("-") else { return false }
        let (_, cells) = splitTableLine(
            trimmed,
            delimiter: "|",
            stripLeftBorder: trimmed.hasPrefix("|"),
            stripRightBorder: trimmed.hasSuffix("|"),
            unescapeBackslash: false
        )
        guard cells.count >= 2 else { return false }
        var totalDashes = 0
        for cell in cells {
            guard !cell.isEmpty else { return false }
            var body = cell
            if body.hasPrefix(":") { body = String(body.dropFirst()) }
            if body.hasSuffix(":") { body = String(body.dropLast()) }
            guard !body.isEmpty, body.allSatisfy({ $0 == "-" }) else { return false }
            totalDashes += body.count
        }
        return totalDashes >= 2
    }

    private static func splitTableLine(
        _ line: String,
        delimiter: Character,
        stripLeftBorder: Bool,
        stripRightBorder: Bool,
        unescapeBackslash: Bool
    ) -> (raw: [String], trimmed: [String]) {
        var working = line.trimmingCharacters(in: .whitespaces)
        if stripLeftBorder, working.first == delimiter {
            working = String(working.dropFirst())
        }
        if stripRightBorder, working.last == delimiter {
            if !(unescapeBackslash && working.hasSuffix("\\\(delimiter)")) {
                working = String(working.dropLast())
            }
        }

        var rawCells: [String] = []
        var current = ""
        var escaped = false
        for ch in working {
            if unescapeBackslash && escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if unescapeBackslash && ch == "\\" {
                escaped = true
                continue
            }
            if ch == delimiter {
                rawCells.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        rawCells.append(current)

        let trimmedCells = rawCells.map { $0.trimmingCharacters(in: .whitespaces) }
        return (rawCells, trimmedCells)
    }

    private static func normalizeCells(_ cells: [String], to columnCount: Int, joinSeparator: String) -> [String] {
        if cells.count == columnCount { return cells }
        if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        }
        let head = Array(cells.prefix(columnCount - 1))
        let tail = cells.dropFirst(columnCount - 1).joined(separator: joinSeparator)
        return head + [tail]
    }

    private static func mergeTableCellRows(_ rows: [[String]], columnCount: Int) -> [String] {
        var merged = Array(repeating: "", count: columnCount)
        for row in rows {
            for c in 0..<min(columnCount, row.count) where !row[c].isEmpty {
                merged[c] = joinTableCellLines(merged[c], row[c])
            }
        }
        return merged
    }

    private static func groupTableBodyLines(
        _ lines: [(raw: [String], trimmed: [String])],
        columnCount: Int,
        colWidths: [Int]
    ) -> [[String]] {
        guard !lines.isEmpty else { return [] }

        // Detect whether this body segment actually contains multi-line wrapped cells.
        let hasWrapping = segmentHasWrappingSignals(lines, columnCount: columnCount, colWidths: colWidths)
        if !hasWrapping {
            return lines.map(\.trimmed)
        }

        var result: [[String]] = []
        var currentRow = lines[0].trimmed
        var prevLine = lines[0].trimmed

        for idx in 1..<lines.count {
            let cur = lines[idx].trimmed
            if cur.allSatisfy(\.isEmpty) { continue }

            if isLikelyTableRowContinuation(
                accumulatedRow: currentRow,
                prevLine: prevLine,
                curLine: cur,
                colWidths: colWidths
            ) {
                for c in 0..<columnCount where !cur[c].isEmpty {
                    currentRow[c] = joinTableCellLines(currentRow[c], cur[c])
                }
            } else {
                result.append(currentRow)
                currentRow = cur
            }
            prevLine = cur
        }
        result.append(currentRow)
        return result
    }

    private static func segmentHasWrappingSignals(
        _ lines: [(raw: [String], trimmed: [String])],
        columnCount: Int,
        colWidths: [Int]
    ) -> Bool {
        guard lines.count >= 2 else { return false }
        for idx in 1..<lines.count {
            let cur = lines[idx].trimmed
            let prev = lines[idx - 1].trimmed
            if cur[0].isEmpty && cur.contains(where: { !$0.isEmpty }) {
                return true
            }
            if isBareRowOrdinal(prev[0]) {
                return true
            }
            for c in 0..<columnCount {
                let p = prev[c]
                let n = cur[c]
                guard !p.isEmpty && !n.isEmpty else { continue }
                if hasUnclosedBracket(p) || endsWithWrapContinuationPunct(p) || startsWithWrapContinuationPunct(n) {
                    return true
                }
                if isStrongMidWordWrap(p, n) {
                    return true
                }
                if colWidths[c] >= 12 && !endsWithTerminalSentencePunct(p) && Double(tableDisplayWidth(p)) >= Double(colWidths[c]) * 0.85 {
                    return true
                }
            }
        }
        return false
    }

    private static func isLikelyTableRowContinuation(
        accumulatedRow: [String],
        prevLine: [String],
        curLine: [String],
        colWidths: [Int]
    ) -> Bool {
        // 1. Empty col 0 is always a continuation of the active row.
        if curLine[0].isEmpty {
            return true
        }
        // 2. Col 0 resumed after being empty on the previous line -> new row!
        if prevLine[0].isEmpty && !curLine[0].isEmpty {
            return false
        }
        // 3. Explicit row ordinal/prefix in col 0 -> new row!
        if startsWithExplicitRowOrdinal(curLine[0]) {
            return false
        }
        // 4. Bare ordinal on previous line's col 0 (e.g. `A.` followed by `inputAccesso`) -> continuation!
        if isBareRowOrdinal(prevLine[0]) {
            return true
        }
        // 5. Check strong cross-column wrap signals.
        for c in 0..<min(prevLine.count, curLine.count) {
            let acc = accumulatedRow[c]
            let p = prevLine[c]
            let n = curLine[c]
            if hasUnclosedBracket(acc) {
                return true
            }
            guard !p.isEmpty && !n.isEmpty else { continue }
            if endsWithWrapContinuationPunct(p) || startsWithWrapContinuationPunct(n) {
                return true
            }
            if isStrongMidWordWrap(p, n) {
                return true
            }
            if c < colWidths.count && colWidths[c] >= 12 && !endsWithTerminalSentencePunct(p)
                && Double(tableDisplayWidth(p)) >= Double(colWidths[c]) * 0.85 {
                return true
            }
        }
        return false
    }

    private static func isBareRowOrdinal(_ cell: String) -> Bool {
        let t = cell.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty && t.count <= 4 else { return false }
        return t.range(of: #"^(?:[A-Z]|\d{1,2})[\.\)）、]$"#, options: .regularExpression) != nil
    }

    private static func startsWithExplicitRowOrdinal(_ cell: String) -> Bool {
        let t = cell.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        if t.range(of: #"^(?:[A-Z]|\d{1,2})[\.\)）、](?:\s|$)"#, options: .regularExpression) != nil {
            return true
        }
        if t.range(of: #"^(?:\(\d{1,2}\)|（\d{1,2}）|[①②③④⑤⑥⑦⑧⑨⑩])"#, options: .regularExpression) != nil {
            return true
        }
        if t.range(of: #"^(?:方案|路线|阶段|步骤|Step|Phase)\s*[A-Z0-9]"#, options: .regularExpression) != nil {
            return true
        }
        if t.range(of: #"^(?:[•·‣▪▸]\s|/[a-zA-Z])"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func hasUnclosedBracket(_ text: String) -> Bool {
        var round = 0
        var fullRound = 0
        var square = 0
        var fullSquare = 0
        for ch in text {
            switch ch {
            case "(": round += 1
            case ")": round = max(0, round - 1)
            case "（": fullRound += 1
            case "）": fullRound = max(0, fullRound - 1)
            case "[": square += 1
            case "]": square = max(0, square - 1)
            case "【": fullSquare += 1
            case "】": fullSquare = max(0, fullSquare - 1)
            default: break
            }
        }
        return round > 0 || fullRound > 0 || square > 0 || fullSquare > 0
    }

    private static func endsWithWrapContinuationPunct(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return "-/+、，,：:；;（([【「『“=".contains(last)
    }

    private static func startsWithWrapContinuationPunct(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return ")）]】」』”、，,。；;：:·".contains(first)
    }

    private static func endsWithTerminalSentencePunct(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return "。！？.!?".contains(last)
    }

    private static func isStrongMidWordWrap(_ lhs: String, _ rhs: String) -> Bool {
        guard let last = lhs.unicodeScalars.last, let first = rhs.unicodeScalars.first else { return false }
        let lastIsASCIILetter = (last.value >= 65 && last.value <= 90) || (last.value >= 97 && last.value <= 122)
        let firstIsLowerASCII = first.value >= 97 && first.value <= 122
        let firstIsUpperASCII = first.value >= 65 && first.value <= 90

        guard lastIsASCIILetter else { return false }
        let lhsToken = trailingASCIIWord(lhs)
        let rhsToken = leadingASCIIWord(rhs)

        if firstIsLowerASCII {
            // Ends with uppercase + starts with lowercase (e.g. `UICollectionV` + `iew`)
            if last.value >= 65 && last.value <= 90 { return true }
            // CamelCase token broken mid-word (e.g. `inputAccesso` + `ryView`, `UIHostingConf` + `iguration`)
            if hasInternalUppercase(lhsToken) || hasInternalUppercase(rhsToken) { return true }
            // Short capitalized prefix broken mid-word (e.g. `Messages、Si` + `gnal-`)
            if lhsToken.count <= 3,
               let firstTok = lhsToken.unicodeScalars.first,
               firstTok.value >= 65 && firstTok.value <= 90,
               !commonShortEnglishWords.contains(lhsToken.lowercased()) {
                return true
            }
        }

        if firstIsUpperASCII {
            // CamelCase compound identifier wrapped at uppercase boundary (e.g. `UICollection` + `View`, `canBecomeFirst` + `Responder`, `Message` + `Kit`)
            if compoundIdentifierSuffixes.contains(rhsToken) {
                return true
            }
        }

        return false
    }

    private static let commonShortEnglishWords: Set<String> = [
        "a", "i", "to", "in", "of", "on", "or", "is", "as", "at", "by", "if", "it", "we", "no", "do", "go",
        "up", "my", "an", "be", "so", "he", "me", "us", "the", "and", "for", "not", "but", "all", "use", "can",
        "new", "old", "one", "two", "via", "add", "set", "get", "run", "fix", "try", "see", "has", "are", "was",
        "its", "our", "out", "now", "way", "may", "day", "key", "app", "api", "cli", "ssh", "pty", "tui", "url",
        "ui", "os", "io", "vc", "with", "from", "that", "this", "when", "your", "into", "only", "also", "each",
        "both", "more", "less", "most", "same", "zero", "full", "auto", "live", "real",
    ]

    private static let compoundIdentifierSuffixes: Set<String> = [
        "Kit", "View", "Views", "Layout", "LayoutGuide", "Controller", "Responder", "Configuration",
        "Manager", "Delegate", "DataSource", "Hosting", "Bar", "Cell", "Button", "Guide", "Stack",
        "Store", "Service", "Client", "Provider", "Coordinator", "Observer", "Handler", "Container",
        "AccessoryView", "HostingConfiguration", "ViewController", "CollectionView",
    ]

    private static func trailingASCIIWord(_ text: String) -> String {
        var chars: [Character] = []
        for ch in text.reversed() {
            if ch.isASCII && ch.isLetter {
                chars.append(ch)
            } else {
                break
            }
        }
        return String(chars.reversed())
    }

    private static func leadingASCIIWord(_ text: String) -> String {
        var chars: [Character] = []
        for ch in text {
            if ch.isASCII && ch.isLetter {
                chars.append(ch)
            } else {
                break
            }
        }
        return String(chars)
    }

    private static func hasInternalUppercase(_ token: String) -> Bool {
        guard token.count >= 2 else { return false }
        var seenLower = false
        var upperCount = 0
        for scalar in token.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                upperCount += 1
                if seenLower { return true }
            } else if scalar.value >= 97 && scalar.value <= 122 {
                seenLower = true
            }
        }
        // Prefixes like `UI...`, `NS...`, `CG...`, `WK...`, `TE...` with trailing lowercase letters.
        return upperCount >= 2 && seenLower
    }

    static func joinTableCellLines(_ lhs: String, _ rhs: String) -> String {
        guard !lhs.isEmpty else { return rhs }
        guard !rhs.isEmpty else { return lhs }

        // Bare row ordinal (`A.`, `1.`) should keep a separating space before the title.
        if isBareRowOrdinal(lhs) {
            return lhs + " " + rhs
        }

        // Hyphenated wrap (`Signal-` + `iOS`) joins directly without space.
        if lhs.hasSuffix("-") {
            return lhs + rhs
        }

        // Mid-word / CamelCase hard wrap inside narrow table columns joins without space.
        if isStrongMidWordWrap(lhs, rhs) {
            return lhs + rhs
        }

        return joinReflowed(lhs, rhs)
    }

    static func tableDisplayWidth(_ text: String) -> Int {
        var width = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x1100...0x115F,
                 0x2E80...0x9FFF,
                 0xAC00...0xD7A3,
                 0xF900...0xFAFF,
                 0xFE10...0xFE6F,
                 0xFF00...0xFF60,
                 0xFFE0...0xFFE6,
                 0x20000...0x3FFFD:
                width += 2
            default:
                width += 1
            }
        }
        return width
    }

    // MARK: - Subagent Group Parsing

    private static let subagentSpinnerGlyphs = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⣟⣯⣷⣾⣽⣻⢿⡿")

    private enum SubagentHeaderKind {
        case groupContainer(glyph: Character?, text: String)
        case directAgent(glyph: Character?, name: String, role: String?, explicitStatus: ReaderSubagentStatus?, summary: String?)
    }

    private struct MutableSubagentDraft {
        var name: String
        var role: String?
        var status: ReaderSubagentStatus
        var hasExplicitStatus: Bool
        var explicitSummary: String?
        var steps: [String]
    }

    private static func isSubagentTriggerLine(_ trimmed: String, nextLine: String?) -> Bool {
        classifySubagentHeader(trimmed, nextLine: nextLine) != nil
    }

    private static func stripLeadingStatusGlyph(_ trimmed: String) -> (glyph: Character?, rest: String) {
        guard let first = trimmed.first else { return (nil, trimmed) }
        let knownGlyphs = Set("●○✓✔✗✘⚠⚡▸◆◇✅❌⏳⏸⊘◌◯🕒")
        if knownGlyphs.contains(first) || subagentSpinnerGlyphs.contains(first) {
            let after = trimmed.dropFirst()
            if after.isEmpty || after.first == " " || after.first == "\t" {
                return (first, after.trimmingCharacters(in: .whitespaces))
            }
        }
        return (nil, trimmed)
    }

    private static func classifySubagentHeader(_ trimmed: String, nextLine: String?) -> SubagentHeaderKind? {
        guard !trimmed.isEmpty else { return nil }
        let (glyph, rawBody) = stripLeadingStatusGlyph(trimmed)
        let body = cleanStatusStepText(rawBody)
        guard !body.isEmpty else { return nil }
        let lower = body.lowercased()

        // 1. Multi-agent container headers (`Running 3 agents...`, `Launched 2 subagents`, `Spawned ... subagent`, `Subagents (3)`)
        if lower.range(
            of: #"^(?:running|launched|launching|spawned|spawning|started|starting|dispatched|dispatching)\s+(?:\d+\s+)?(?:[a-z]+\s+)?(?:sub)?agents?\b"#,
            options: .regularExpression
        ) != nil {
            return .groupContainer(glyph: glyph, text: body)
        }
        if lower.range(of: #"^(?:sub)?agents?\s*\(\s*\d+"#, options: .regularExpression) != nil {
            return .groupContainer(glyph: glyph, text: body)
        }
        if lower.hasPrefix("subagents:") || lower == "subagents" {
            return .groupContainer(glyph: glyph, text: body)
        }
        if lower == "agents:", let nextLine, isSubagentChildTreeLine(nextLine.trimmingCharacters(in: .whitespaces)) {
            return .groupContainer(glyph: glyph, text: body)
        }

        // 2. Direct tool-call style (`Agent(...)`, `Subagent(...)`, `Task(...)`, `invoke_subagent(...)`, `Explore(...)`, `Plan(...)`)
        let toolPrefixes: [(prefix: String, caseSensitive: Bool, defaultRole: String?)] = [
            ("invoke_subagent(", false, "Subagent"),
            ("Subagent(", false, nil),
            ("Agent(", true, nil),
            ("Task(", true, "Task"),
            ("Explore(", true, "Explore"),
            ("Plan(", true, "Plan"),
        ]
        for entry in toolPrefixes {
            let matches: Bool
            if entry.caseSensitive {
                matches = body.hasPrefix(entry.prefix)
            } else {
                matches = lower.hasPrefix(entry.prefix.lowercased())
            }
            if matches {
                let afterOpen = String(body.dropFirst(entry.prefix.count))
                let inner: String
                let trailing: String
                if let closeIdx = afterOpen.lastIndex(of: ")") {
                    inner = String(afterOpen[..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    trailing = String(afterOpen[afterOpen.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    inner = afterOpen.trimmingCharacters(in: .whitespaces)
                    trailing = ""
                }
                let parsed = parseDirectToolAgent(
                    glyph: glyph,
                    inner: inner,
                    trailing: trailing,
                    defaultRole: entry.defaultRole
                )
                return .directAgent(
                    glyph: glyph,
                    name: parsed.name,
                    role: parsed.role,
                    explicitStatus: parsed.explicitStatus,
                    summary: parsed.summary
                )
            }
        }

        // 3. Explicit `[subagent]` or `Subagent:` tagged lines
        if lower.hasPrefix("[subagent]") {
            let rest = String(body.dropFirst("[subagent]".count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                let parsed = parseSubagentRowSpec(glyph: glyph, text: rest)
                return .directAgent(
                    glyph: glyph,
                    name: parsed.name,
                    role: parsed.role,
                    explicitStatus: parsed.explicitStatus,
                    summary: parsed.summary
                )
            }
        }
        if lower.hasPrefix("subagent:") || lower.hasPrefix("subagent：") {
            let rest = String(body.dropFirst("subagent:".count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                let parsed = parseSubagentRowSpec(glyph: glyph, text: rest)
                return .directAgent(
                    glyph: glyph,
                    name: parsed.name,
                    role: parsed.role,
                    explicitStatus: parsed.explicitStatus,
                    summary: parsed.summary
                )
            }
        }

        return nil
    }

    private static func parseDirectToolAgent(
        glyph: Character?,
        inner: String,
        trailing: String,
        defaultRole: String?
    ) -> (name: String, role: String?, explicitStatus: ReaderSubagentStatus?, summary: String?) {
        var name = inner.trimmingCharacters(in: CharacterSet(charactersIn: "\"'").union(.whitespaces))
        var role = defaultRole

        // Handle `invoke_subagent(name: "UI", role: "engineer")` or `Subagent(sonde-engineer: Build table)`
        if let nameMatch = inner.range(of: #"(?:name|agent|task)\s*[:=]\s*["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) {
            let matched = String(inner[nameMatch])
            if let qStart = matched.firstIndex(where: { $0 == "\"" || $0 == "'" }),
               let qEnd = matched.lastIndex(where: { $0 == "\"" || $0 == "'" }),
               qEnd > qStart {
                name = String(matched[matched.index(after: qStart)..<qEnd])
            }
            if let roleMatch = inner.range(of: #"(?:role|type|profile)\s*[:=]\s*["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) {
                let rMatched = String(inner[roleMatch])
                if let qStart = rMatched.firstIndex(where: { $0 == "\"" || $0 == "'" }),
                   let qEnd = rMatched.lastIndex(where: { $0 == "\"" || $0 == "'" }),
                   qEnd > qStart {
                    role = String(rMatched[rMatched.index(after: qStart)..<qEnd])
                }
            }
        } else if let colonIdx = name.firstIndex(of: ":") {
            let candidateRole = String(name[..<colonIdx]).trimmingCharacters(in: .whitespaces)
            let candidateName = String(name[name.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            if !candidateRole.isEmpty && !candidateName.isEmpty && candidateRole.count <= 24 && !candidateRole.contains(" ") {
                role = candidateRole
                name = candidateName
            }
        }

        if name.isEmpty {
            name = defaultRole ?? "Subagent"
        }

        // Parse optional trailing status/summary after `)` (e.g. ` · running — scanning files`).
        var explicitStatus = inferStatusFromGlyph(glyph)
        var summary: String?
        let cleanedTrailing = trailing.trimmingCharacters(in: CharacterSet(charactersIn: "·—–- ").union(.whitespaces))
        if !cleanedTrailing.isEmpty {
            let parsedTrail = parseSubagentTrailingMetadata(cleanedTrailing)
            if let s = parsedTrail.status { explicitStatus = s }
            summary = parsedTrail.summary
        }

        return (name, role, explicitStatus, summary)
    }

    private static func parseSubagentRowSpec(
        glyph: Character?,
        text: String
    ) -> (name: String, role: String?, explicitStatus: ReaderSubagentStatus?, summary: String?) {
        var left = text
        var summary: String?

        // Split summary after ` — ` or ` – `
        if let dashRange = left.range(of: " — ") ?? left.range(of: " – ") {
            summary = String(left[dashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            left = String(left[..<dashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }

        let parts = left.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var rawName = parts.first ?? left
        var role: String?
        var explicitStatus = inferStatusFromGlyph(glyph)

        // Extract parenthesized role from name, e.g. `UIKit Chat Core Architect (sonde-engineer)`
        if let openParen = rawName.lastIndex(of: "("),
           rawName.hasSuffix(")"),
           openParen > rawName.startIndex {
            let inside = String(rawName[rawName.index(after: openParen)..<rawName.index(before: rawName.endIndex)]).trimmingCharacters(in: .whitespaces)
            if !inside.isEmpty && inside.count <= 32 {
                role = inside
                rawName = String(rawName[..<openParen]).trimmingCharacters(in: .whitespaces)
            }
        }

        for seg in parts.dropFirst() {
            if let st = inferExactStatusToken(seg) {
                explicitStatus = st
            } else if role == nil && seg.count <= 24 && !seg.contains(" ") {
                role = seg
            } else if summary == nil {
                summary = seg
            } else {
                summary = (summary ?? "") + " · " + seg
            }
        }

        if explicitStatus == nil {
            explicitStatus = inferStatusFromText(summary ?? left)
        }

        return (rawName.isEmpty ? text : rawName, role, explicitStatus, summary)
    }

    private static func parseSubagentTrailingMetadata(_ text: String) -> (status: ReaderSubagentStatus?, summary: String?) {
        var left = text
        var summary: String?
        if let dashRange = left.range(of: " — ") ?? left.range(of: " – ") {
            summary = String(left[dashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            left = String(left[..<dashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        var status = inferExactStatusToken(left) ?? inferStatusFromText(left)
        if summary == nil && inferExactStatusToken(left) == nil {
            summary = left
        }
        if status == nil, let summary {
            status = inferStatusFromText(summary)
        }
        return (status, summary)
    }

    private static func inferStatusFromGlyph(_ glyph: Character?) -> ReaderSubagentStatus? {
        guard let glyph else { return nil }
        if subagentSpinnerGlyphs.contains(glyph) || glyph == "○" || glyph == "⏳" {
            return .running
        }
        if glyph == "✓" || glyph == "✔" || glyph == "✅" {
            return .completed
        }
        if glyph == "✗" || glyph == "✘" || glyph == "❌" {
            return .failed
        }
        if glyph == "⏸" || glyph == "⚠" || glyph == "⊘" {
            return .blocked
        }
        if glyph == "◌" || glyph == "◯" || glyph == "🕒" {
            return .queued
        }
        return nil
    }

    private static func inferExactStatusToken(_ token: String) -> ReaderSubagentStatus? {
        switch token.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces)) {
        case "running", "working", "in progress", "active", "thinking", "pending":
            return .running
        case "completed", "complete", "done", "finished", "passed", "succeeded", "ok":
            return .completed
        case "failed", "fail", "error", "errored", "crashed":
            return .failed
        case "blocked", "waiting", "paused", "needs input":
            return .blocked
        case "queued", "scheduled", "waiting to start":
            return .queued
        default:
            return nil
        }
    }

    private static func inferStatusFromText(_ text: String) -> ReaderSubagentStatus? {
        let lower = text.lowercased()
        if lower.contains("failed") || lower.contains("error") || lower.contains("crashed") || lower.contains("timed out") {
            return .failed
        }
        if lower.contains("blocked") || lower.contains("needs input") || lower.contains("awaiting approval") || lower.contains("waiting for") {
            return .blocked
        }
        if lower.contains("queued") || lower.contains("waiting to start") {
            return .queued
        }
        if lower.contains("completed") || lower.contains("finished") || lower.contains("passed") || lower.contains("succeeded")
            || lower.hasPrefix("done") || lower.contains(" done") {
            return .completed
        }
        if lower.contains("running") || lower.contains("working") || lower.contains("in progress")
            || lower.contains("thinking") || lower.contains("pending") || lower.hasSuffix("...") || lower.hasSuffix("…") {
            return .running
        }
        // Live ticking elapsed duration at end of active agy subagent row (e.g. `· 41s`, `· 2m 10s`, `· 12.4s`).
        if lower.range(of: #"(?:·|•)\s*\d+(?:\.\d+)?[sm](?:\s+\d+s)?$"#, options: .regularExpression) != nil {
            return .running
        }
        return nil
    }

    private static func isSubagentChildTreeLine(_ trimmed: String) -> Bool {
        for prefix in ["├─", "├──", "└─", "└──", "╰─", "╰──", "⎿", "│ ", "│\t", "├ ", "└ ", "╰ "] {
            if trimmed.hasPrefix(prefix) { return true }
        }
        return false
    }

    private enum SubagentChildKind {
        case primaryBranch(String)
        case nestedStep(String)
    }

    private static func extractSubagentChild(_ rawLine: String, baseHeaderIndent: Int, primaryChildIndent: Int?) -> (kind: SubagentChildKind, indent: Int)? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if isTransientTipLine(trimmed) { return nil }
        let indent = leadingSpaces(rawLine)

        // Nested tree step: `│  ⎿ ...`, `│  └─ ...`, `│  ├─ ...`, `│  ╰─ ...`, `│  ...`
        if trimmed.hasPrefix("│") {
            var body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            for connector in ["⎿", "└──", "└─", "├──", "├─", "╰──", "╰─", "•", "-", "·"] {
                if body.hasPrefix(connector) {
                    body = String(body.dropFirst(connector.count)).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
            return body.isEmpty ? nil : (.nestedStep(body), indent)
        }

        // `⎿ ...` is always a step result under an agent
        if trimmed.hasPrefix("⎿") {
            let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            return body.isEmpty ? nil : (.nestedStep(body), indent)
        }

        // Tree branches `├─`, `└─`, `╰─`
        for connector in ["├──", "├─", "└──", "└─", "╰──", "╰─", "├ ", "└ ", "╰ "] {
            if trimmed.hasPrefix(connector) {
                let body = String(trimmed.dropFirst(connector.count)).trimmingCharacters(in: .whitespaces)
                guard !body.isEmpty else { return nil }
                // Deeper indented branch relative to the first child branch is a nested step.
                if let primaryChildIndent, indent >= primaryChildIndent + 2 {
                    return (.nestedStep(body), indent)
                }
                return (.primaryBranch(body), indent)
            }
        }

        // Indented bullet / status line under a subagent header (`  • ...`, `  - ...`, `  ✓ ...`)
        if indent >= baseHeaderIndent + 2 {
            let nestedThreshold = (primaryChildIndent ?? (baseHeaderIndent + 2)) + 2
            for bullet in ["• ", "- ", "· ", "* "] {
                if trimmed.hasPrefix(bullet) {
                    let body = String(trimmed.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
                    if !body.isEmpty {
                        return (indent >= nestedThreshold ? .nestedStep(body) : .primaryBranch(body), indent)
                    }
                }
            }
            let (glyph, _) = stripLeadingStatusGlyph(trimmed)
            if glyph != nil {
                return (indent >= nestedThreshold ? .nestedStep(trimmed) : .primaryBranch(trimmed), indent)
            }
        }

        return nil
    }

    private static func parseSubagentGroup(lines: [String], startIndex: Int) -> ([ReaderSubagentItem], Int) {
        var drafts: [MutableSubagentDraft] = []
        var i = startIndex
        var inGroupContainer = false
        var containerHeaderText: String?
        var containerHeaderGlyph: Character?
        var containerChildStartCount = 0
        var activeHeaderIndent = leadingSpaces(lines[startIndex])
        var primaryChildIndent: Int?

        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                // Allow a single blank line if followed by another subagent header.
                if i + 1 < lines.count {
                    let peekTrimmed = lines[i + 1].trimmingCharacters(in: .whitespaces)
                    let peekNext = i + 2 < lines.count ? lines[i + 2] : nil
                    if classifySubagentHeader(peekTrimmed, nextLine: peekNext) != nil {
                        i += 1
                        continue
                    }
                }
                break
            }

            if isTransientTipLine(trimmed) {
                i += 1
                continue
            }

            let nextLine = i + 1 < lines.count ? lines[i + 1] : nil
            if let header = classifySubagentHeader(trimmed, nextLine: nextLine) {
                // If previous groupContainer yielded zero child rows (e.g. mid-stream), materialize a placeholder.
                if inGroupContainer && drafts.count == containerChildStartCount, let headerText = containerHeaderText {
                    let status = inferStatusFromGlyph(containerHeaderGlyph) ?? inferStatusFromText(headerText) ?? .running
                    drafts.append(MutableSubagentDraft(
                        name: headerText,
                        role: nil,
                        status: status,
                        hasExplicitStatus: true,
                        explicitSummary: nil,
                        steps: []
                    ))
                }

                activeHeaderIndent = leadingSpaces(raw)
                primaryChildIndent = nil
                switch header {
                case .groupContainer(let glyph, let text):
                    inGroupContainer = true
                    containerHeaderText = text
                    containerHeaderGlyph = glyph
                    containerChildStartCount = drafts.count
                case .directAgent(let glyph, let name, let role, let explicitStatus, let summary):
                    inGroupContainer = false
                    containerHeaderText = nil
                    let resolvedStatus = explicitStatus
                        ?? inferStatusFromGlyph(glyph)
                        ?? inferStatusFromText(summary ?? name)
                        ?? .completed
                    drafts.append(MutableSubagentDraft(
                        name: name,
                        role: role,
                        status: resolvedStatus,
                        hasExplicitStatus: explicitStatus != nil || inferStatusFromGlyph(glyph) != nil,
                        explicitSummary: summary,
                        steps: []
                    ))
                }
                i += 1
                continue
            }

            if let child = extractSubagentChild(raw, baseHeaderIndent: activeHeaderIndent, primaryChildIndent: primaryChildIndent) {
                switch child.kind {
                case .primaryBranch(let body):
                    if primaryChildIndent == nil {
                        primaryChildIndent = child.indent
                    }
                    if inGroupContainer {
                        // Each primary branch under a group container is a subagent item.
                        let (childGlyph, childRest) = stripLeadingStatusGlyph(body)
                        let spec = parseSubagentRowSpec(glyph: childGlyph, text: childRest)
                        let resolvedStatus = spec.explicitStatus
                            ?? inferStatusFromGlyph(childGlyph)
                            ?? inferStatusFromText(spec.summary ?? childRest)
                            ?? .running
                        drafts.append(MutableSubagentDraft(
                            name: spec.name,
                            role: spec.role,
                            status: resolvedStatus,
                            hasExplicitStatus: spec.explicitStatus != nil || inferStatusFromGlyph(childGlyph) != nil,
                            explicitSummary: spec.summary,
                            steps: []
                        ))
                    } else if let nestedHeader = classifySubagentHeader(body, nextLine: nextLine),
                              case .directAgent(let glyph, let name, let role, let explicitStatus, let summary) = nestedHeader {
                        let resolvedStatus = explicitStatus
                            ?? inferStatusFromGlyph(glyph)
                            ?? inferStatusFromText(summary ?? name)
                            ?? .completed
                        drafts.append(MutableSubagentDraft(
                            name: name,
                            role: role,
                            status: resolvedStatus,
                            hasExplicitStatus: explicitStatus != nil || inferStatusFromGlyph(glyph) != nil,
                            explicitSummary: summary,
                            steps: []
                        ))
                    } else if !drafts.isEmpty {
                        appendSubagentStep(body, to: &drafts[drafts.count - 1])
                    }
                case .nestedStep(let body):
                    if !drafts.isEmpty {
                        appendSubagentStep(body, to: &drafts[drafts.count - 1])
                    }
                }
                i += 1
                continue
            }

            break
        }

        // If the group container was at EOF with no children yet (mid-stream), keep a placeholder row.
        if inGroupContainer && drafts.count == containerChildStartCount, let headerText = containerHeaderText {
            let status = inferStatusFromGlyph(containerHeaderGlyph) ?? inferStatusFromText(headerText) ?? .running
            drafts.append(MutableSubagentDraft(
                name: headerText,
                role: nil,
                status: status,
                hasExplicitStatus: true,
                explicitSummary: nil,
                steps: []
            ))
        }

        var idCounts: [String: Int] = [:]
        let items = drafts.map { draft -> ReaderSubagentItem in
            let baseID = draft.name.lowercased()
            let count = idCounts[baseID, default: 0]
            idCounts[baseID] = count + 1
            let stableID = count == 0 ? baseID : "\(baseID)#\(count + 1)"
            let summary = draft.explicitSummary ?? draft.steps.last
            return ReaderSubagentItem(
                id: stableID,
                name: draft.name,
                role: draft.role,
                status: draft.status,
                summary: summary,
                steps: draft.steps
            )
        }

        return (items, i)
    }

    private static func appendSubagentStep(_ step: String, to draft: inout MutableSubagentDraft) {
        let cleaned = step.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return }
        draft.steps.append(cleaned)
        if !draft.hasExplicitStatus, let inferred = inferStatusFromText(cleaned) {
            draft.status = inferred
        }
    }

    private static func extractMarkdownHeading(_ trimmed: String) -> (Int, String)? {
        for level in 1...3 {
            let prefix = String(repeating: "#", count: level) + " "
            if trimmed.hasPrefix(prefix) {
                let title = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return (level, title) }
            }
        }
        return nil
    }

    private static func nextNonEmptyLine(in lines: [String], after index: Int) -> String? {
        var j = index + 1
        while j < lines.count {
            let t = lines[j].trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { return t }
            j += 1
        }
        return nil
    }

    private static func isImplicitSectionHeading(
        _ trimmed: String,
        previousBlock: ReaderBlock?,
        precededByBlank: Bool = false,
        nextLine: String?,
        nextNonBlankLine: String? = nil,
        paneWidth: Int? = nil
    ) -> Bool {
        // Require a following line so a partial streaming sentence at EOF never flashes as a heading.
        guard let nextLine, trimmed.count >= 2 && trimmed.count <= 38 else { return false }
        // Never steal Claude assistant prose (`⏺ ...`) or footnote links (`[1]: ...`) or URLs/paths.
        if trimmed.hasPrefix("⏺ ") || isFootnoteReferenceLine(trimmed) { return false }
        if trimmed.contains("://") || trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") { return false }

        let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
        let followedByListOrTable = extractListItem(nextTrimmed) != nil
            || isBoxDrawingTableLine(nextTrimmed)
            || (nextTrimmed.hasPrefix("|") && nextTrimmed.filter({ $0 == "|" }).count >= 2)
        let followedByBreakOrList = nextTrimmed.isEmpty || followedByListOrTable

        let endsWithColon = trimmed.hasSuffix("：") || trimmed.hasSuffix(":")
        if endsWithColon {
            // Compact sub-header label directly above a list or table (`已排除项（实测正常）：`, `节点实测：`).
            guard trimmed.count <= 26, precededByBlank || previousBlock != nil else { return false }
            if nextTrimmed.isEmpty { return false }
            return followedByListOrTable
        }

        let forbiddenEndings = CharacterSet(charactersIn: "。！？.!,;；，")
        if let last = trimmed.unicodeScalars.last, forbiddenEndings.contains(last) {
            return false
        }

        let precededByDivider: Bool
        let precededBySectionBoundary: Bool
        switch previousBlock {
        case .divider:
            precededByDivider = true
            precededBySectionBoundary = true
        case .statusGroup, .userPrompt, .table, .codeBlock, .subagentGroup, .fileChange, .sessionBanner, nil:
            precededByDivider = false
            precededBySectionBoundary = true
        default:
            precededByDivider = false
            precededBySectionBoundary = precededByBlank
        }

        // 1. Directly after a horizontal divider: heading followed by blank/list/table or a non-wrapped paragraph.
        if precededByDivider {
            if followedByBreakOrList { return true }
            if let paneWidth, !isForcedWrap(previousRow: trimmed, nextRow: nextTrimmed, paneWidth: paneWidth) {
                return true
            }
            return false
        }

        // Reject trivial short acknowledgements (`OK`, `Yes`, `Done`, `好的`) when not explicitly after a divider.
        let trivialReplies: Set<String> = ["ok", "yes", "no", "done", "ack", "lgtm", "好的", "收到", "明白", "好"]
        if trivialReplies.contains(trimmed.lowercased()) { return false }

        // Require actual section body content (list, table, code, blockquote, or prose) to follow,
        // never another divider, user prompt, status event, or EOF.
        let hasSectionBodyBelow: Bool = {
            guard let body = nextNonBlankLine ?? (nextTrimmed.isEmpty ? nil : nextTrimmed) else { return false }
            if isDividerLine(body) { return false }
            if extractUserPromptPrefix(body) != nil { return false }
            if extractStatusPrefix(body) != nil { return false }
            if parseCompactionDividerTitle(body) != nil || parseTurnSummaryLine(body) != nil { return false }
            if body.hasPrefix("⎿") || body.hasPrefix("✻ ") || body.hasPrefix("※ recap:") { return false }
            return true
        }()
        guard hasSectionBodyBelow else { return false }

        // 2. Standalone TUI section heading (`判断`, `改了什么`, `验证结果`, `待确认与风险`)
        //    preceded by a blank line / section boundary, and followed by blank line / list / table.
        if precededBySectionBoundary && followedByBreakOrList {
            if trimmed.count <= 24 && !trimmed.contains("，") && !trimmed.contains(", ") {
                return true
            }
        }

        // 3. Heading sitting directly above a bullet list/table even without a blank line above
        //    when preceded by a non-wrapped line (`上一轮为什么没抓到点子` directly above `• ...`).
        if followedByListOrTable && paneWidth != nil && trimmed.count <= 24 && !trimmed.contains("，") && !trimmed.contains(", ") {
            return true
        }

        return false
    }

    private static func extractUserPromptPrefix(_ trimmed: String) -> String? {
        if trimmed == ">" || trimmed == "❯" || trimmed == "›" { return "" }
        if trimmed.hasPrefix("> ") {
            return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        if trimmed.hasPrefix("❯ ") {
            return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        if trimmed.hasPrefix("› ") {
            let cleaned = stripBrailleScalars(String(trimmed.dropFirst(2))).trimmingCharacters(in: .whitespaces)
            if isCodexIdlePromptLine("› " + cleaned) { return nil }
            return cleaned
        }
        return nil
    }

    private static func extractStatusPrefix(_ trimmed: String) -> (String, String)? {
        // Match agy/CLI collapsed thinking steps (`▸ Thought for 52s`, `▾ Thought for ...`, `▸ Thinking…`)
        // BEFORE `extractListItem` consumes `▸ ` as a bullet!
        if trimmed.hasPrefix("▸ ") || trimmed.hasPrefix("▾ ") {
            let rawBody = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let lowerBody = rawBody.lowercased()
            if lowerBody.hasPrefix("thought for ") || lowerBody.hasPrefix("thinking") {
                let cleaned = cleanStatusStepText(rawBody)
                if !cleaned.isEmpty {
                    let isActive = lowerBody.hasPrefix("thinking")
                    return (isActive ? "ellipsis.circle" : "circle", cleaned)
                }
            }
        }
        // Match collapsed action summary lines emitted by agy/claude (`... 2 more actions (1 read, 1 command) ...`)
        // Use `"ellipsis"` (archived summary), NOT `"ellipsis.circle"` (reserved for live active spinners).
        if let collapsedActions = extractCollapsedActionsSummary(trimmed) {
            return ("ellipsis", collapsedActions)
        }
        // Match Claude Code collapsed Code Mode tool summaries (`Ran 1 shell command`, `Did not run 1 call`, `Read 2 files`, `Edited 1 file`)
        if let claudeSummary = extractClaudeCollapsedToolSummary(trimmed) {
            return (claudeSummary.icon, claudeSummary.text)
        }
        // Match Claude Code explicit tool calls (`⏺ Running ...`, `⏺ Bash(...)`, `⏺ Code(...)`, `⏺ Read(...)`, etc.)
        // Note: normal assistant prose (`⏺ OK`, `⏺ echo hello 已运行...`) returns nil so it renders as paragraph/markdown.
        if trimmed.hasPrefix("⏺ ") {
            let rawBody = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if isClaudeToolCallBody(rawBody) {
                let cleaned = cleanStatusStepText(rawBody)
                if !cleaned.isEmpty {
                    let isActive = cleaned.hasPrefix("Running ")
                    return (isActive ? "ellipsis.circle" : "circle.fill", cleaned)
                }
            }
            return nil
        }
        // Match Codex tool execution events (`• Ran ...`, `• Running ...`, `• Explored ...`, `• Read ...`, etc.)
        if trimmed.hasPrefix("• ") {
            let rawBody = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if codexToolActionPrefixes.contains(where: { rawBody.hasPrefix($0) }) {
                let cleaned = cleanStatusStepText(rawBody)
                if !cleaned.isEmpty {
                    let isActive = cleaned.hasPrefix("Running") || cleaned.hasPrefix("Exploring")
                        || cleaned.hasPrefix("Reading") || cleaned.hasPrefix("Editing")
                        || cleaned.hasPrefix("Writing") || cleaned.hasPrefix("Searching")
                        || cleaned.hasPrefix("Loading") || cleaned.hasPrefix("Connecting")
                        || cleaned.hasPrefix("Fetching") || cleaned.hasPrefix("Checking")
                    return (isActive ? "ellipsis.circle" : "circle.fill", cleaned)
                }
            }
        }
        for entry in statusPrefixes {
            if trimmed.hasPrefix(entry.prefix) {
                let rawBody = String(trimmed.dropFirst(entry.prefix.count)).trimmingCharacters(in: .whitespaces)
                let cleaned = cleanStatusStepText(rawBody)
                if !cleaned.isEmpty {
                    return (entry.icon, cleaned)
                }
            }
        }
        // Match ANY single Braille spinner frame (`U+2801...U+28FF`, including `⣿`, `⢸`, `⢹`, etc.)
        // followed by a space and non-Braille text so live spinner ticks never flicker out of status groups.
        if let firstScalar = trimmed.unicodeScalars.first,
           firstScalar.value >= 0x2801 && firstScalar.value <= 0x28FF {
            let afterFirst = trimmed.unicodeScalars.index(after: trimmed.unicodeScalars.startIndex)
            if afterFirst < trimmed.unicodeScalars.endIndex && trimmed.unicodeScalars[afterFirst] == " " {
                let rawBody = String(trimmed.unicodeScalars[trimmed.unicodeScalars.index(after: afterFirst)...])
                    .trimmingCharacters(in: .whitespaces)
                let cleaned = cleanStatusStepText(rawBody)
                if !cleaned.isEmpty && !isBrailleArtLine(cleaned) {
                    return ("ellipsis.circle", cleaned)
                }
            }
        }
        return nil
    }

    static func isClaudeToolCallBody(_ body: String) -> Bool {
        guard !body.isEmpty else { return false }
        if claudeToolCallPrefixes.contains(where: { body.hasPrefix($0) }) {
            return true
        }
        // Match MCP tool call syntax `server - tool(...)`
        if body.range(of: #"^[a-zA-Z0-9_.:-]+\s+-\s+[a-zA-Z0-9_.:-]+\("#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func extractClaudeCollapsedToolSummary(_ trimmed: String) -> (icon: String, text: String)? {
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        guard trimmed.range(
            of: #"^(?:Ran \d+ (?:shell )?commands?|Did not run \d+ calls?|Read \d+ files?|Edited \d+ files?|Wrote \d+ files?|Searched \d+ (?:files?|patterns?)|Listed \d+ (?:files?|directories)|Ran \d+ tools?)(?:\s*\([^)]*\))?$"#,
            options: .regularExpression
        ) != nil else {
            return nil
        }
        let icon = trimmed.hasPrefix("Did not run ") ? "exclamationmark.triangle.fill" : "circle.fill"
        return (icon, trimmed)
    }

    private static func extractCollapsedActionsSummary(_ trimmed: String) -> String? {
        guard (trimmed.hasPrefix("...") || trimmed.hasPrefix("…")),
              trimmed.lowercased().contains("more action") else {
            return nil
        }
        var body = trimmed
        while body.hasPrefix(".") || body.hasPrefix("…") || body.hasPrefix(" ") {
            body.removeFirst()
        }
        while body.hasSuffix(".") || body.hasSuffix("…") || body.hasSuffix(" ") {
            body.removeLast()
        }
        let cleaned = cleanStatusStepText(body)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Strips desktop-only TUI keyboard hints (`(ctrl+o to expand)`, `(ctrl+c to ...)`, `(esc to ...)`)
    /// from status steps so mobile reader cards maximize readable signal.
    static func cleanStatusStepText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let trailingHintPattern = #"\s*\((?:ctrl\+[a-z0-9]*(?:\s+to\s+[^)]*)?|esc\s+to\s+[^)]*)(?:\)|…|\.{2,3})?\s*$"#
        if let regex = try? NSRegularExpression(pattern: trailingHintPattern, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func extractListItem(_ trimmed: String) -> (String, String)? {
        for bullet in ["• ", "· ", "- ", "* ", "▪ ", "▸ ", "‣ "] {
            if trimmed.hasPrefix(bullet) {
                let rest = String(trimmed.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
                return ("•", rest)
            }
        }
        var idx = trimmed.startIndex
        var digits = ""
        while idx < trimmed.endIndex, trimmed[idx].isNumber, digits.count < 3 {
            digits.append(trimmed[idx])
            idx = trimmed.index(after: idx)
        }
        if !digits.isEmpty, idx < trimmed.endIndex {
            let punct = trimmed[idx]
            if punct == "." || punct == ")" {
                let afterPunct = trimmed.index(after: idx)
                if afterPunct < trimmed.endIndex {
                    let nextChar = trimmed[afterPunct]
                    if nextChar == " " {
                        let rest = String(trimmed[trimmed.index(after: afterPunct)...]).trimmingCharacters(in: .whitespaces)
                        return ("\(digits).", rest)
                    }
                    if digits.count <= 2, let scalar = nextChar.unicodeScalars.first, isCJK(scalar) {
                        let rest = String(trimmed[afterPunct...]).trimmingCharacters(in: .whitespaces)
                        return ("\(digits).", rest)
                    }
                }
            }
        }
        return nil
    }

    static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 4 }
            else { break }
        }
        return count
    }

    private static func dedent(_ lines: [String]) -> [String] {
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let minIndent = nonEmpty.map { leadingSpaces($0) }.min() ?? 0
        guard minIndent > 0 else { return lines }
        return lines.map { line in
            var dropped = 0
            var idx = line.startIndex
            while idx < line.endIndex && dropped < minIndent && line[idx] == " " {
                idx = line.index(after: idx)
                dropped += 1
            }
            return String(line[idx...])
        }
    }

    static func joinReflowed(_ lhs: String, _ rhs: String) -> String {
        guard !lhs.isEmpty else { return rhs }
        guard !rhs.isEmpty else { return lhs }

        guard let lastScalar = lhs.unicodeScalars.last,
              let firstScalar = rhs.unicodeScalars.first else {
            return lhs + rhs
        }

        let noSpaceAfter = CharacterSet(charactersIn: "/.-_([{（【「『“‘")
        let noSpaceBefore = CharacterSet(charactersIn: ".,;:!?)]}，。；：！？、）】」』”’")

        // "… Sonnet 5.6." + "/model to switch": a full stop ends a sentence, it does not start a path.
        if lhs.hasSuffix("."), rhs.range(of: #"^/[a-z][\w-]* "#, options: .regularExpression) != nil {
            return lhs + " " + rhs
        }
        // A standalone ` /` (`chiptune /` + `video`) is an alternation separator, not a POSIX path prefix.
        if lhs.hasSuffix(" /") {
            return lhs + " " + rhs
        }
        if noSpaceAfter.contains(lastScalar) || noSpaceBefore.contains(firstScalar) {
            return lhs + rhs
        }

        let lastIsCJK = isCJK(lastScalar)
        let firstIsCJK = isCJK(firstScalar)
        if lastIsCJK && firstIsCJK {
            return lhs + rhs
        }

        if lastIsCJK || firstIsCJK {
            return lhs + (lhs.hasSuffix(" ") ? "" : " ") + rhs
        }

        // Preserve hard-wrapped URLs and POSIX file paths broken across desktop terminal columns
        // (e.g. `.../Sonde/Sour` + `ces/Terminal/View.swift`).
        if let lastToken = lhs.split(whereSeparator: \.isWhitespace).last,
           (lastToken.contains("/") || lastToken.contains("://")),
           let firstToken = rhs.split(whereSeparator: \.isWhitespace).first,
           (firstToken.contains("/") || firstToken.contains(".") || lastToken.hasSuffix("-")),
           // "a.jpg" + "/tmp/b.jpg" are two paths.
           !(firstToken.hasPrefix("/") && lastToken.range(of: #"\.[A-Za-z0-9]{2,5}$"#, options: .regularExpression) != nil) {
            return lhs + rhs
        }

        return lhs + " " + rhs
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF,
             0x3400...0x4DBF,
             0x3000...0x303F,
             0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    // MARK: - Shell / Braille / Chrome Hygiene

    private static func isShellLaunchLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count <= 160 else { return false }
        return trimmed.range(
            of: #"^(?:[^\s@]+@[^\s]+(?:\s+[^\s%$#]+)*\s+)?[%$#]\s+(?:agy|codex|claude)(?:\s+.*)?$"#,
            options: .regularExpression
        ) != nil
    }

    private static func isBareAgentCommandLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return false }
        return trimmed.range(
            of: #"^(?:agy|codex|claude)(?:\s+--?[a-zA-Z0-9_-]+(?:\s+\S+)?)*$"#,
            options: .regularExpression
        ) != nil
    }

    private static func nextNonEmptyStartsSessionBanner(lines: [String], after index: Int) -> Bool {
        var j = index + 1
        while j < lines.count {
            let t = lines[j].trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                j += 1
                continue
            }
            if isShellLaunchLine(t) || isBareAgentCommandLine(t) {
                j += 1
                continue
            }
            if t.hasPrefix(">_ OpenAI Codex") || t.hasPrefix("╭─") { return true }
            if parseClaudeSessionBanner(lines: lines, startIndex: j) != nil { return true }
            if parseAgySessionBanner(lines: lines, startIndex: j) != nil { return true }
            return false
        }
        return false
    }

    private static func isClaudeVerboseTimestampLine(_ rawLine: String, trimmed: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        if trimmed.range(
            of: #"^\d{1,2}:\d{2}\s*(?:AM|PM)\s+claude-[a-zA-Z0-9._-]+$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }
        if leadingSpaces(rawLine) >= 8,
           trimmed.range(
               of: #"^\d{1,2}:\d{2}\s*(?:AM|PM)\s+[a-zA-Z][a-zA-Z0-9._-]{3,}$"#,
               options: [.regularExpression, .caseInsensitive]
           ) != nil {
            return true
        }
        return false
    }

    private static func isBrailleScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x2800 && scalar.value <= 0x28FF
    }

    private static func isBrailleArtLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        var brailleCount = 0
        var otherNonWhitespace = 0
        for scalar in trimmed.unicodeScalars {
            if isBrailleScalar(scalar) {
                brailleCount += 1
            } else if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                otherNonWhitespace += 1
            }
        }
        if brailleCount >= 2 && otherNonWhitespace == 0 {
            return true
        }
        return brailleCount >= 6 && brailleCount > otherNonWhitespace * 3
    }

    private static func stripBrailleScalars(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !isBrailleScalar($0) }))
    }

    private static func isCodexIdlePromptLine(_ cleanedTrimmed: String) -> Bool {
        guard cleanedTrimmed.hasPrefix("›") else { return false }
        let rest = String(cleanedTrimmed.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
        return rest.isEmpty || rest == "ask codex to do anything" || rest.hasPrefix("ask codex to ")
    }

    private static func isCodexModelStatusBar(_ trimmed: String) -> Bool {
        let lower = trimmed.lowercased()
        guard lower.contains(" · ~/") || lower.contains(" · /users/") || lower.contains(" · /home/") || lower.contains(" · /private/") else {
            return false
        }
        if let last = trimmed.last, "。！？.!?".contains(last) {
            return false
        }
        return lower.hasPrefix("gpt-")
            || lower.hasPrefix("o1")
            || lower.hasPrefix("o3")
            || lower.hasPrefix("o4")
            || lower.hasPrefix("codex")
            || lower.contains(" medium ")
            || lower.contains(" high ")
            || lower.contains(" low ")
            || lower.contains(" xhigh ")
            || lower.contains(" fast ·")
    }

    private static func isStandaloneSlashCommandEcho(lines: [String], at index: Int) -> Bool {
        let line = lines[index]
        guard leadingSpaces(line) == 0 else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: #"^/(?:status|mcp|compact|diff|model|permissions|usage|context|skills|help|config)$"#, options: .regularExpression) != nil else {
            return false
        }
        // Require blank line + following output so we never hijack an arbitrary path line.
        guard index + 2 < lines.count else { return false }
        let nextBlank = lines[index + 1].trimmingCharacters(in: .whitespaces).isEmpty
        guard nextBlank else { return false }
        var k = index + 2
        while k < lines.count && lines[k].trimmingCharacters(in: .whitespaces).isEmpty {
            k += 1
        }
        return k < lines.count
    }

    // MARK: - System Events & Rounded Callout Boxes

    private static func parseCompactionDividerTitle(_ trimmed: String) -> String? {
        guard trimmed.count >= 12,
              trimmed.hasPrefix("────"),
              trimmed.hasSuffix("────") else {
            return nil
        }
        let inner = trimmed.trimmingCharacters(in: dividerChars.union(.whitespaces))
        guard !inner.isEmpty, inner.lowercased().contains("compacted") else {
            return nil
        }
        return inner
    }

    private static func parseCompactionDividerBanner(lines: [String], startIndex: Int) -> (ReaderSystemEvent, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard let title = parseCompactionDividerTitle(trimmed) else { return nil }
        var nextIndex = startIndex + 1
        var detail: String?
        if nextIndex < lines.count {
            let cand = lines[nextIndex].trimmingCharacters(in: .whitespaces)
            let lower = cand.lowercased()
            if !cand.isEmpty && (lower.contains("steps summarized") || lower.contains("context ") || lower.contains("took ") || lower.contains("summary)")) {
                detail = cand
                nextIndex += 1
            }
        }
        return (ReaderSystemEvent(kind: .compacted, title: title, detail: detail), nextIndex)
    }

    private static func parseCodexCompactedLine(_ trimmed: String) -> ReaderSystemEvent? {
        let prefixes = ["• ", "● ", "○ "]
        for p in prefixes where trimmed.hasPrefix(p) {
            let body = String(trimmed.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            let lower = body.lowercased()
            if lower.hasPrefix("context compacted") || lower.hasPrefix("conversation compacted") {
                let parts = body.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let title = parts.first ?? body
                let detail = parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil
                return ReaderSystemEvent(kind: .compacted, title: title, detail: detail)
            }
        }
        return nil
    }

    private static func parseTurnSummaryLine(_ trimmed: String) -> ReaderSystemEvent? {
        if trimmed.hasPrefix("✻ ") {
            let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            guard body.range(
                of: #"^[A-Za-zÀ-ÿ]+ for \d+(?:\.\d+)?[a-z]+(?:\s+\d+[a-z]+)*(?:\s*[•·]\s*.+)?$"#,
                options: .regularExpression
            ) != nil else {
                return nil
            }
            let sep = body.contains(" · ") ? " · " : (body.contains(" • ") ? " • " : nil)
            if let sep {
                let parts = body.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if let first = parts.first {
                    let detail = parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil
                    return ReaderSystemEvent(kind: .turnSummary, title: first, detail: detail)
                }
            }
            return ReaderSystemEvent(kind: .turnSummary, title: body, detail: nil)
        }

        guard trimmed.range(of: #"^Worked for \d+(?:\.\d+)?[a-z]+(?:\s+\d+[a-z]+)?(?:\s*[•·]\s*\S+)?$"#, options: .regularExpression) != nil else {
            return nil
        }
        let sep = trimmed.contains(" • ") ? " • " : (trimmed.contains(" · ") ? " · " : nil)
        if let sep {
            let parts = trimmed.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let first = parts.first {
                let detail = parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil
                return ReaderSystemEvent(kind: .turnSummary, title: first, detail: detail)
            }
        }
        return ReaderSystemEvent(kind: .turnSummary, title: trimmed, detail: nil)
    }

    private static func parseClaudeCompactedReceipt(lines: [String], startIndex: Int) -> (ReaderSystemEvent, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("⎿") else { return nil }
        let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        let lower = body.lowercased()
        guard lower == "compacted" || lower.hasPrefix("compacted (") || lower.hasPrefix("compacted ·") else {
            return nil
        }

        var nextIndex = startIndex + 1
        // Skip immediately following indented PostCompact/PreCompact hook dump lines.
        if nextIndex < lines.count {
            let firstHookLine = lines[nextIndex]
            let firstHookTrimmed = firstHookLine.trimmingCharacters(in: .whitespaces)
            if leadingSpaces(firstHookLine) >= 4
                && (firstHookTrimmed.hasPrefix("PostCompact") || firstHookTrimmed.hasPrefix("PreCompact")) {
                while nextIndex < lines.count {
                    let cur = lines[nextIndex]
                    let curTrimmed = cur.trimmingCharacters(in: .whitespaces)
                    if curTrimmed.isEmpty
                        || leadingSpaces(cur) < 4
                        || curTrimmed.hasPrefix("⎿")
                        || curTrimmed.hasPrefix("❯")
                        || curTrimmed.hasPrefix("⏺")
                        || curTrimmed.hasPrefix("✻")
                        || isDividerLine(curTrimmed) {
                        break
                    }
                    nextIndex += 1
                    if curTrimmed.contains("completed successfully") || curTrimmed.contains("exited with") {
                        break
                    }
                }
            }
        }

        return (ReaderSystemEvent(kind: .compacted, title: "Conversation compacted", detail: nil), nextIndex)
    }

    private static func parseCommandReceiptBlock(lines: [String], startIndex: Int) -> (ReaderSystemEvent, Int)? {
        let rawFirst = lines[startIndex]
        let trimmed = rawFirst.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("⎿") else { return nil }
        let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, !isTransientTipLine(trimmed) else { return nil }
        let title = cleanStatusStepText(body)

        // Probe indented continuation lines (e.g., `/agents` deprecation notice with bullets & Docs link).
        let baseIndent = leadingSpaces(rawFirst)
        let minContIndent = max(4, baseIndent + 2)
        var scan = startIndex + 1
        var continuationSlice: [(raw: String, trimmed: String)] = []
        var nonEmptyContCount = 0
        var lastNonEmptyScan = startIndex + 1

        while scan < lines.count {
            let cur = lines[scan]
            let curTrimmed = cur.trimmingCharacters(in: .whitespaces)
            if curTrimmed.isEmpty {
                continuationSlice.append((cur, ""))
                scan += 1
                continue
            }
            if leadingSpaces(cur) < minContIndent
                || curTrimmed.hasPrefix("⎿")
                || curTrimmed.hasPrefix("❯")
                || curTrimmed.hasPrefix("⏺")
                || curTrimmed.hasPrefix("✻")
                || isDividerLine(curTrimmed)
                || isClaudeModalTopRule(curTrimmed)
                || isClaudeVerboseTimestampLine(cur, trimmed: curTrimmed) {
                break
            }
            continuationSlice.append((cur, curTrimmed))
            nonEmptyContCount += 1
            lastNonEmptyScan = scan + 1
            scan += 1
            if nonEmptyContCount > 14 {
                break
            }
        }

        // For long expanded transcripts (e.g. Compact summary > 14 lines), only absorb immediate non-blank wrapped lines
        // into the title and let the remaining markdown paragraphs/bullets render as rich blocks.
        if nonEmptyContCount > 14 {
            var title = title
            var nextIdx = startIndex + 1
            while nextIdx < lines.count {
                let cur = lines[nextIdx]
                let curTrimmed = cur.trimmingCharacters(in: .whitespaces)
                if curTrimmed.isEmpty || leadingSpaces(cur) < minContIndent || isStructuralBoundary(curTrimmed) {
                    break
                }
                title = joinReflowed(title, curTrimmed)
                nextIdx += 1
            }
            return (ReaderSystemEvent(kind: .commandReceipt, title: title, detail: nil), nextIdx)
        }

        if nonEmptyContCount == 0 {
            return (ReaderSystemEvent(kind: .commandReceipt, title: title, detail: nil), startIndex + 1)
        }

        // Format concise multi-line receipt detail (preserving bullet rows & standalone links/labels).
        let trimmedSlice = continuationSlice.prefix(lastNonEmptyScan - (startIndex + 1))
        var detailLines: [String] = []
        var currentPara = ""

        func flushPara() {
            if !currentPara.isEmpty {
                detailLines.append(currentPara)
                currentPara = ""
            }
        }

        for entry in trimmedSlice {
            let t = extractBlockquoteRail(entry.trimmed) ?? entry.trimmed
            if t.isEmpty {
                flushPara()
                continue
            }
            if let (marker, rest) = extractListItem(t) {
                flushPara()
                let compact = rest.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                detailLines.append("\(marker) \(compact)")
                continue
            }
            if t.hasPrefix("Docs:") || t.hasPrefix("Learn more:") {
                flushPara()
                detailLines.append(t)
                continue
            }
            currentPara = currentPara.isEmpty ? t : joinReflowed(currentPara, t)
        }
        flushPara()

        let detail = detailLines.isEmpty ? nil : detailLines.joined(separator: "\n")
        return (ReaderSystemEvent(kind: .commandReceipt, title: title, detail: detail), lastNonEmptyScan)
    }

    private static func parseRoundedBoxCallout(from tableLines: [String]) -> ReaderSystemEvent? {
        let nonEmpty = tableLines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard nonEmpty.count >= 3,
              let first = nonEmpty.first, first.hasPrefix("╭"), first.hasSuffix("╮"),
              let last = nonEmpty.last, last.hasPrefix("╰"), last.hasSuffix("╯") else {
            return nil
        }

        var innerLines: [String] = []
        for line in nonEmpty.dropFirst().dropLast() {
            guard line.hasPrefix("│"), line.hasSuffix("│"), line.count >= 2 else {
                return nil
            }
            let content = String(line.dropFirst().dropLast())
                .replacingOccurrences(of: "\u{200A}", with: " ")
                .trimmingCharacters(in: .whitespaces)
            innerLines.append(content)
        }

        let contentLines = innerLines.filter { !$0.isEmpty }
        guard let title = contentLines.first else { return nil }
        let joinedLower = contentLines.joined(separator: " ").lowercased()
        let isProseCallout = contentLines.count >= 2
            || joinedLower.contains("update available")
            || joinedLower.contains("http://")
            || joinedLower.contains("https://")
            || title.split(whereSeparator: \.isWhitespace).count >= 4
        guard isProseCallout else { return nil }

        let detailLines = Array(contentLines.dropFirst())
        let detail = detailLines.isEmpty ? nil : detailLines.joined(separator: "\n")
        return ReaderSystemEvent(kind: .callout, title: title, detail: detail)
    }

    // MARK: - Startup Session Banners (`agy` & `codex`)

    private static let blockArtScalars = CharacterSet(charactersIn: "▄▀█▌▐▛▜▙▟▘▝▖▗▞▚")

    private static func splitAgyBannerLine(_ rawLine: String) -> (logo: String, right: String)? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard let firstScalar = trimmed.unicodeScalars.first, blockArtScalars.contains(firstScalar) else {
            return nil
        }

        // Find the last block-art scalar within the left logo column (first ~24 chars).
        var lastBlockEnd: String.Index?
        var blockCount = 0
        var charOffset = 0
        var idx = rawLine.startIndex
        while idx < rawLine.endIndex && charOffset < 28 {
            let ch = rawLine[idx]
            let isBlock = ch.unicodeScalars.allSatisfy { blockArtScalars.contains($0) }
            if isBlock {
                blockCount += 1
                lastBlockEnd = rawLine.index(after: idx)
            } else if ch != " " && blockCount > 0 {
                break
            }
            idx = rawLine.index(after: idx)
            charOffset += 1
        }

        guard blockCount >= 2, let splitEnd = lastBlockEnd else { return nil }
        let logo = String(rawLine[..<splitEnd])
        let right = String(rawLine[splitEnd...]).trimmingCharacters(in: .whitespaces)
        return (logo, right)
    }

    private static func parseClaudeSessionBanner(lines: [String], startIndex: Int) -> (ReaderSessionBanner, Int)? {
        guard splitAgyBannerLine(lines[startIndex]) != nil else { return nil }

        var j = startIndex
        var rawLogoLines: [String] = []
        var rightLines: [String] = []

        while j < lines.count && rawLogoLines.count < 8 {
            if let split = splitAgyBannerLine(lines[j]) {
                rawLogoLines.append(split.logo)
                if !split.right.isEmpty {
                    rightLines.append(split.right)
                }
                j += 1
            } else {
                break
            }
        }

        guard rawLogoLines.count >= 2, !rightLines.isEmpty else { return nil }
        // Never claim an Antigravity CLI banner.
        if rightLines.contains(where: { $0.lowercased().hasPrefix("antigravity") }) {
            return nil
        }

        let firstRight = rightLines[0]
        let isClaudeBrand = firstRight.lowercased().hasPrefix("claude code")
            || rightLines.contains(where: {
                let lower = $0.lowercased()
                return lower.contains("claude pro")
                    || lower.contains("claude max")
                    || lower.contains("claude api")
                    || lower.contains("claude enterprise")
                    || lower.contains("claude team")
                    || lower.contains("with low effort")
                    || lower.contains("with medium effort")
                    || lower.contains("with high effort")
                    || lower.contains("with max effort")
            })
        guard isClaudeBrand else { return nil }

        var version: String?
        var metadata = rightLines

        if firstRight.lowercased().hasPrefix("claude code") {
            let tail = String(firstRight.dropFirst("Claude Code".count)).trimmingCharacters(in: .whitespaces)
            version = tail.isEmpty ? nil : tail
            metadata = Array(rightLines.dropFirst())
        }

        // Attach optional following `Updated: ...` changelog line and/or `⚠ ...` notice (reflowing narrow-pane wraps).
        var noticeTitle: String?
        var noticeBody: String?
        var extraUpdateNote: String?
        var k = j

        func consumeWrappedNote(from start: Int) -> (text: String, nextIndex: Int) {
            var acc = lines[start].trimmingCharacters(in: .whitespaces)
            var idx = start + 1
            while idx < lines.count {
                let curTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                if curTrimmed.isEmpty
                    || curTrimmed.hasPrefix("⚠")
                    || curTrimmed.hasPrefix("❯")
                    || curTrimmed.hasPrefix("⏺")
                    || curTrimmed.hasPrefix("⎿")
                    || isDividerLine(curTrimmed)
                    || isClaudeModalTopRule(curTrimmed) {
                    break
                }
                acc = joinReflowed(acc, curTrimmed)
                idx += 1
            }
            return (acc, idx)
        }

        while k < lines.count {
            while k < lines.count && lines[k].trimmingCharacters(in: .whitespaces).isEmpty {
                k += 1
            }
            guard k < lines.count else { break }
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Updated:") && extraUpdateNote == nil {
                let consumed = consumeWrappedNote(from: k)
                extraUpdateNote = consumed.text
                k = consumed.nextIndex
                j = k
                continue
            }
            if t.hasPrefix("⚠") && noticeTitle == nil {
                let consumed = consumeWrappedNote(from: k)
                let body = String(consumed.text.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !body.isEmpty {
                    if let sep = body.range(of: " · ") {
                        noticeTitle = String(body[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
                        let rest = String(body[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
                        noticeBody = rest.isEmpty ? nil : rest
                    } else {
                        noticeTitle = body
                    }
                }
                k = consumed.nextIndex
                j = k
                continue
            }
            break
        }

        if let extraUpdateNote {
            if noticeTitle == nil {
                noticeTitle = "Claude Code Updated"
                noticeBody = extraUpdateNote
            } else if let existingBody = noticeBody {
                noticeBody = "\(existingBody)\n\(extraUpdateNote)"
            } else {
                noticeBody = extraUpdateNote
            }
        }

        let banner = ReaderSessionBanner(
            brand: "Claude Code",
            version: version,
            logoLines: dedent(rawLogoLines),
            metadata: metadata,
            noticeTitle: noticeTitle,
            noticeBody: noticeBody
        )
        return (banner, j)
    }

    private static func parseStandaloneWarningCallout(lines: [String], startIndex: Int) -> (ReaderSystemEvent, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("⚠ ") else { return nil }
        let lower = trimmed.lowercased()
        // Only treat banner-style session notices (e.g. `⚠ Code Mode (experimental) is on · ...`) as callout cards;
        // ordinary tool warnings stay in `.statusGroup`.
        guard lower.contains("code mode") || lower.contains("this session can be resumed") || lower.contains("experimental") else {
            return nil
        }

        var full = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        var nextIdx = startIndex + 1
        while nextIdx < lines.count {
            let curTrimmed = lines[nextIdx].trimmingCharacters(in: .whitespaces)
            if curTrimmed.isEmpty
                || isStructuralBoundary(curTrimmed)
                || isClaudeModalTopRule(curTrimmed) {
                break
            }
            full = joinReflowed(full, curTrimmed)
            nextIdx += 1
        }

        let title: String
        let detail: String?
        if let sep = full.range(of: " · ") {
            title = String(full[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rest = String(full[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            detail = rest.isEmpty ? nil : rest
        } else {
            title = full
            detail = nil
        }
        return (ReaderSystemEvent(kind: .callout, title: title, detail: detail), nextIdx)
    }

    private static func parseAgySessionBanner(lines: [String], startIndex: Int) -> (ReaderSessionBanner, Int)? {
        guard splitAgyBannerLine(lines[startIndex]) != nil else { return nil }

        var j = startIndex
        var rawLogoLines: [String] = []
        var rightLines: [String] = []

        while j < lines.count && rawLogoLines.count < 10 {
            if let split = splitAgyBannerLine(lines[j]) {
                rawLogoLines.append(split.logo)
                if !split.right.isEmpty {
                    rightLines.append(split.right)
                }
                j += 1
            } else {
                break
            }
        }

        guard rawLogoLines.count >= 2, !rightLines.isEmpty else { return nil }

        var brand = "Antigravity CLI"
        var version: String?
        var metadata = rightLines

        if let firstRight = rightLines.first {
            if let range = firstRight.range(of: #"^(Antigravity CLI)\s+(v?\d+(?:\.\d+)+.*)$"#, options: .regularExpression) {
                let matched = String(firstRight[range])
                let parts = matched.components(separatedBy: "Antigravity CLI")
                brand = "Antigravity CLI"
                version = parts.last?.trimmingCharacters(in: .whitespaces)
                metadata = Array(rightLines.dropFirst())
            } else if firstRight.lowercased().hasPrefix("antigravity cli") {
                brand = "Antigravity CLI"
                let ver = String(firstRight.dropFirst("Antigravity CLI".count)).trimmingCharacters(in: .whitespaces)
                version = ver.isEmpty ? nil : ver
                metadata = Array(rightLines.dropFirst())
            }
        }

        // Optional following `┃` announcement callout (skip blank lines between banner and callout).
        var noticeTitle: String?
        var noticeBody: String?
        var k = j
        while k < lines.count && lines[k].trimmingCharacters(in: .whitespaces).isEmpty {
            k += 1
        }
        if k < lines.count && lines[k].trimmingCharacters(in: .whitespaces).hasPrefix("┃") {
            var noticeLines: [String] = []
            while k < lines.count {
                let t = lines[k].trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix("┃") else { break }
                let body = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !body.isEmpty && !body.lowercased().contains("esc to dismiss") {
                    noticeLines.append(body)
                }
                k += 1
            }
            if let firstNotice = noticeLines.first {
                noticeTitle = firstNotice
                let rest = noticeLines.dropFirst().reduce("") { acc, cur in
                    acc.isEmpty ? cur : joinReflowed(acc, cur)
                }
                noticeBody = rest.isEmpty ? nil : rest
            }
            j = k
        }

        let banner = ReaderSessionBanner(
            brand: brand,
            version: version,
            logoLines: dedent(rawLogoLines),
            metadata: metadata,
            noticeTitle: noticeTitle,
            noticeBody: noticeBody
        )
        return (banner, j)
    }

    private static func parseCodexBrandHeader(_ trimmed: String) -> (brand: String, version: String?)? {
        guard trimmed.hasPrefix(">_ ") else { return nil }
        let rest = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("OpenAI Codex") else { return nil }
        if let open = rest.firstIndex(of: "("),
           let close = rest.lastIndex(of: ")"),
           close > open {
            let brand = String(rest[..<open]).trimmingCharacters(in: .whitespaces)
            let version = String(rest[rest.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
            return (brand.isEmpty ? "OpenAI Codex" : brand, version.isEmpty ? nil : version)
        }
        return (rest, nil)
    }

    private static func parseCodexSessionBanner(lines: [String], startIndex: Int) -> (ReaderSessionBanner, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard let (brand, version) = parseCodexBrandHeader(trimmed) else { return nil }

        var metadata: [String] = []
        var j = startIndex + 1
        while j < lines.count && metadata.count < 4 {
            let nextTrimmed = lines[j].trimmingCharacters(in: .whitespaces)
            if nextTrimmed.isEmpty { break }
            let lower = nextTrimmed.lowercased()
            if nextTrimmed.hasPrefix("~/") || nextTrimmed.hasPrefix("/")
                || lower.hasPrefix("permissions:") || lower.hasPrefix("model:") || lower.hasPrefix("directory:") {
                metadata.append(nextTrimmed)
                j += 1
            } else {
                break
            }
        }

        let banner = ReaderSessionBanner(
            brand: brand,
            version: version,
            logoLines: [],
            metadata: metadata,
            noticeTitle: nil,
            noticeBody: nil
        )
        return (banner, j)
    }

    // MARK: - Inline Telemetry Panels (Claude Code `/context`, Codex `/status` & `/mcp`)

    private static func isClaudeContextGridLine(_ raw: String) -> Bool {
        raw.range(of: #"^\s*(?:[⛀⛁⛶⛝](?: |$)){5,}"#, options: .regularExpression) != nil
    }

    private static func stripClaudeContextGridPrefix(_ raw: String) -> String {
        if let range = raw.range(of: #"^\s*(?:[⛀⛁⛶⛝](?: |$)){5,}"#, options: .regularExpression) {
            return String(raw[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    private static func parseClaudeContextPanel(lines: [String], startIndex: Int) -> (ReaderMetricPanel, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("⎿") else { return nil }
        let headerBody = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard headerBody.lowercased() == "context usage" else { return nil }

        // Confirm a Claude visual token grid (`⛀`/`⛁`/`⛶`/`⛝`) follows within 2 lines.
        var sawGrid = false
        for probe in (startIndex + 1)..<min(lines.count, startIndex + 4) {
            if isClaudeContextGridLine(lines[probe]) {
                sawGrid = true
                break
            }
        }
        guard sawGrid else { return nil }

        var j = startIndex + 1
        var modelParts: [String] = []
        var usagePercent: Double?
        var usageValueText: String?
        var autoCompactDetail: String?
        var categoryKVs: [ReaderKeyValue] = []
        var resourceKVs: [ReaderKeyValue] = []
        var footnote: String?
        var pendingResourceKey: String?
        var consecutiveBlanks = 0

        while j < lines.count {
            let raw = lines[j]
            let t = raw.trimmingCharacters(in: .whitespaces)

            if t.isEmpty {
                consecutiveBlanks += 1
                if consecutiveBlanks >= 3 {
                    break
                }
                j += 1
                continue
            }
            consecutiveBlanks = 0

            // Stop at next prompt, modal top rule, divider, or top-level stream element.
            if leadingSpaces(raw) < 4
                || t.hasPrefix("❯")
                || t.hasPrefix("⏺")
                || t.hasPrefix("✻")
                || t.hasPrefix("⎿")
                || isDividerLine(t)
                || isClaudeModalTopRule(t) {
                break
            }

            // Grid lines + right-side legend (`⛀ ⛁ ⛶ ⛝ ...   Opus 5.5`)
            if isClaudeContextGridLine(raw) {
                let right = stripClaudeContextGridPrefix(raw)
                j += 1
                guard !right.isEmpty else { continue }
                let lowerRight = right.lowercased()
                if lowerRight == "estimated usage by category" {
                    continue
                }
                if usageValueText == nil && lowerRight.contains("tokens") && right.contains("%") && !right.contains(":") {
                    usageValueText = right
                    usagePercent = extractFirstDoublePercent(right)
                    continue
                }
                var cleanedLegend = right
                if let first = cleanedLegend.first, "⛀⛁⛶⛝◉□⊠●○".contains(first) {
                    cleanedLegend = String(cleanedLegend.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                if let colon = cleanedLegend.firstIndex(of: ":") {
                    let key = String(cleanedLegend[..<colon]).trimmingCharacters(in: .whitespaces)
                    let val = String(cleanedLegend[cleanedLegend.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty && !val.isEmpty {
                        categoryKVs.append(ReaderKeyValue(
                            id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(categoryKVs.count)",
                            key: key,
                            value: val,
                            status: nil
                        ))
                        continue
                    }
                }
                if usageValueText == nil && categoryKVs.isEmpty {
                    modelParts.append(right)
                }
                continue
            }

            // Trailing legend rows below the grid (indented right column, e.g. `⛶ Free space: ...`, `⛝ Autocompact buffer: ...`)
            if let first = t.first, "⛀⛁⛶⛝".contains(first) {
                let cleanedLegend = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                if let colon = cleanedLegend.firstIndex(of: ":") {
                    let key = String(cleanedLegend[..<colon]).trimmingCharacters(in: .whitespaces)
                    let val = String(cleanedLegend[cleanedLegend.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty && !val.isEmpty {
                        categoryKVs.append(ReaderKeyValue(
                            id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(categoryKVs.count)",
                            key: key,
                            value: val,
                            status: nil
                        ))
                        j += 1
                        continue
                    }
                }
            }

            // `Auto-compact window:  1m tokens`
            if t.lowercased().hasPrefix("auto-compact window:") {
                let compact = t.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                autoCompactDetail = compact
                j += 1
                continue
            }

            // Resource section header (`MCP tools · /mcp`, `Memory files · /memory`, `Skills · /skills`)
            if !t.hasPrefix("└") && t.contains(" · /") {
                if let sep = t.range(of: " · ") {
                    pendingResourceKey = String(t[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
                } else {
                    pendingResourceKey = t
                }
                j += 1
                continue
            }

            // Resource value line (`└ 90 tools`, `└ 3 files · 5.5k tokens`, `└ 83 skills · 10k tokens`)
            if t.hasPrefix("└"), let resKey = pendingResourceKey {
                let val = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty {
                    resourceKVs.append(ReaderKeyValue(
                        id: "\(resKey.lowercased().replacingOccurrences(of: " ", with: "-"))-\(resourceKVs.count)",
                        key: resKey,
                        value: val,
                        status: nil
                    ))
                }
                pendingResourceKey = nil
                j += 1
                continue
            }

            // Compact v2.1.332+ single-line resource summary (`90 MCP tools · 3 memory files · 86 skills`)
            let tLower = t.lowercased()
            if t.contains(" · ") && (tLower.contains("mcp tools") || tLower.contains("memory files") || tLower.contains("skills")) {
                resourceKVs.append(ReaderKeyValue(
                    id: "resources-summary-\(resourceKVs.count)",
                    key: "Resources",
                    value: t,
                    status: nil
                ))
                j += 1
                continue
            }

            // Footer hint (`/context all to expand`)
            if tLower.hasPrefix("/context ") {
                footnote = t
                j += 1
                break
            }

            break
        }

        var sections: [ReaderMetricSection] = []
        if let valueText = usageValueText {
            sections.append(ReaderMetricSection(
                id: "usage",
                title: nil,
                subtitle: nil,
                bars: [
                    ReaderMetricBar(
                        id: "context-window",
                        label: "Context window",
                        percent: usagePercent,
                        valueText: valueText,
                        detail: autoCompactDetail
                    ),
                ],
                keyValues: []
            ))
        }
        if !categoryKVs.isEmpty {
            sections.append(ReaderMetricSection(
                id: "categories",
                title: "CATEGORIES",
                subtitle: nil,
                bars: [],
                keyValues: categoryKVs
            ))
        }
        if !resourceKVs.isEmpty {
            sections.append(ReaderMetricSection(
                id: "resources",
                title: "LOADED",
                subtitle: nil,
                bars: [],
                keyValues: resourceKVs
            ))
        }

        guard !sections.isEmpty else { return nil }

        let subtitle = modelParts.isEmpty ? nil : modelParts.joined(separator: " · ")
        let panel = ReaderMetricPanel(
            title: "Context Usage",
            subtitle: subtitle,
            tabs: [],
            sections: sections,
            footnote: footnote,
            modalActions: []
        )
        return (panel, j)
    }

    // MARK: - Inline Telemetry Panels (Codex `/status` & `/mcp`)

    private static func parseCodexStatusPanel(lines: [String], startIndex: Int) -> (ReaderMetricPanel, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard let (_, version) = parseCodexBrandHeader(trimmed) else { return nil }

        // Look ahead to confirm this is `/status` (not the short startup banner).
        var probe = startIndex + 1
        var sawStatusSignature = false
        var scannedNonEmpty = 0
        while probe < lines.count && scannedNonEmpty < 8 {
            let t = lines[probe].trimmingCharacters(in: .whitespaces)
            if !t.isEmpty {
                scannedNonEmpty += 1
                let lower = t.lowercased()
                if lower.hasPrefix("visit https://") || lower.hasPrefix("visit http://")
                    || lower.hasPrefix("server:") || lower.hasPrefix("model provider:")
                    || lower.hasPrefix("context window:") || lower.hasPrefix("weekly limit:") {
                    sawStatusSignature = true
                    break
                }
                if t.hasPrefix("› ") || t.hasPrefix("• ") || t.hasPrefix("/") {
                    break
                }
            }
            probe += 1
        }
        guard sawStatusSignature else { return nil }

        var j = startIndex + 1
        var visitLines: [String] = []
        var kvs: [ReaderKeyValue] = []
        var bars: [ReaderMetricBar] = []
        var consecutiveBlanks = 0

        while j < lines.count {
            let t = lines[j].trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                consecutiveBlanks += 1
                if consecutiveBlanks >= 2 && (!kvs.isEmpty || !bars.isEmpty) {
                    break
                }
                j += 1
                continue
            }
            consecutiveBlanks = 0

            // Stop at next user command / tool event / divider / modal header.
            if t.hasPrefix("/") || t.hasPrefix("› ") || t.hasPrefix("• ") || t.hasPrefix("🔌")
                || isDividerLine(t) || isBrailleArtLine(t) {
                break
            }

            let lower = t.lowercased()
            if lower.hasPrefix("visit http://") || lower.hasPrefix("visit https://")
                || (!visitLines.isEmpty && kvs.isEmpty && bars.isEmpty && extractAlignedKeyValue(t) == nil) {
                visitLines.append(t)
                j += 1
                continue
            }

            if let (key, value) = extractAlignedKeyValue(t) {
                let keyLower = key.lowercased()
                if keyLower == "context window" || keyLower == "weekly limit" || keyLower.contains("limit") || value.contains("[█") || value.contains("[░") {
                    let bar = makeMetricBarFromStatusKV(key: key, value: value)
                    bars.append(bar)
                } else {
                    kvs.append(ReaderKeyValue(
                        id: keyLower.replacingOccurrences(of: " ", with: "-"),
                        key: key,
                        value: value,
                        status: nil
                    ))
                }
                j += 1
                continue
            }

            break
        }

        guard !kvs.isEmpty || !bars.isEmpty else { return nil }

        var sections: [ReaderMetricSection] = []
        if !bars.isEmpty {
            sections.append(ReaderMetricSection(
                id: "limits",
                title: "LIMITS",
                subtitle: nil,
                bars: bars,
                keyValues: []
            ))
        }
        if !kvs.isEmpty {
            sections.append(ReaderMetricSection(
                id: "session",
                title: "SESSION",
                subtitle: nil,
                bars: [],
                keyValues: kvs
            ))
        }

        let footnote = visitLines.isEmpty ? nil : visitLines.reduce("") { acc, cur in
            acc.isEmpty ? cur : joinReflowed(acc, cur)
        }
        let panel = ReaderMetricPanel(
            title: "OpenAI Codex Status",
            subtitle: version,
            sections: sections,
            footnote: footnote,
            modalActions: []
        )
        return (panel, j)
    }

    private static func makeMetricBarFromStatusKV(key: String, value: String) -> ReaderMetricBar {
        var working = value
        if let bracketRange = working.range(of: #"\[[█▓▒░\s]+\]\s*"#, options: .regularExpression) {
            working.removeSubrange(bracketRange)
        }
        working = working.trimmingCharacters(in: .whitespaces)

        let percent = extractFirstDoublePercent(working) ?? extractBarFillPercent(value)
        var valueText = working
        var detail: String?
        if let openParen = working.firstIndex(of: "("),
           let closeParen = working.lastIndex(of: ")"),
           closeParen > openParen {
            valueText = String(working[..<openParen]).trimmingCharacters(in: .whitespaces)
            let inside = String(working[working.index(after: openParen)..<closeParen]).trimmingCharacters(in: .whitespaces)
            detail = inside.isEmpty ? nil : inside
        }

        return ReaderMetricBar(
            id: key.lowercased().replacingOccurrences(of: " ", with: "-"),
            label: key,
            percent: percent,
            valueText: valueText.isEmpty ? value : valueText,
            detail: detail
        )
    }

    private static func parseCodexMCPPanel(lines: [String], startIndex: Int) -> (ReaderMetricPanel, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("🔌"), trimmed.lowercased().contains("mcp tools") else {
            return nil
        }

        var j = startIndex + 1
        var rows: [ReaderKeyValue] = []
        var footnote: String?
        var connectedCount = 0

        while j < lines.count {
            let t = lines[j].trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                j += 1
                continue
            }
            if t.hasPrefix("• ") {
                let body = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if let colon = body.firstIndex(of: ":") {
                    let name = String(body[..<colon]).trimmingCharacters(in: .whitespaces)
                    let value = String(body[body.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    let vLower = value.lowercased()
                    let status: ReaderSubagentStatus?
                    if vLower.hasPrefix("connected") {
                        status = .completed
                        connectedCount += 1
                    } else if vLower.hasPrefix("disabled") {
                        status = .queued
                    } else if vLower.contains("error") || vLower.contains("failed") {
                        status = .failed
                    } else {
                        status = nil
                    }
                    rows.append(ReaderKeyValue(
                        id: "\(name.lowercased())-\(rows.count)",
                        key: name,
                        value: value,
                        status: status
                    ))
                    j += 1
                    continue
                }
            }
            if t.lowercased().hasPrefix("use /mcp verbose") {
                footnote = t
                j += 1
                break
            }
            break
        }

        guard !rows.isEmpty else { return nil }

        let panel = ReaderMetricPanel(
            title: "MCP Tools",
            subtitle: "\(connectedCount) connected · \(rows.count) total",
            sections: [
                ReaderMetricSection(
                    id: "servers",
                    title: nil,
                    subtitle: nil,
                    bars: [],
                    keyValues: rows
                ),
            ],
            footnote: footnote,
            modalActions: []
        )
        return (panel, j)
    }

    // MARK: - Live Bottom Modals (`agy` & `codex`)

    private static func extractBottomModal(from rawLines: [String]) -> (prefixLines: [String], modal: ParsedModal?) {
        var lines = ClaudeDialogParser.joiningWrappedFooter(rawLines)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return (rawLines, nil) }

        if let dialog = ClaudeDialogParser.parse(lines) {
            return (
                Array(lines[..<dialog.startIndex]),
                dialog.document.isEmpty ? .interactive(dialog.panel) : .document(dialog.document, dialog.panel)
            )
        }

        // Trim optional trailing status bar line (`auto · Gemini 4 Neon · high`) when checking for agy modal footers.
        var footerIndex = lines.count - 1
        let lastTrimmed = lines[footerIndex].trimmingCharacters(in: .whitespaces)
        let lastLower = lastTrimmed.lowercased()
        if lastLower.contains("auto ·") && lastLower.contains("·") && !lastLower.contains("? for shortcuts") {
            footerIndex -= 1
            while footerIndex >= 0 && lines[footerIndex].trimmingCharacters(in: .whitespaces).isEmpty {
                footerIndex -= 1
            }
        }
        guard footerIndex >= 0 else { return (rawLines, nil) }

        let footerTrimmed = lines[footerIndex].trimmingCharacters(in: .whitespaces)
        let footerLower = footerTrimmed.lowercased()

        // 0a. Claude Code Bash Permission Approval Modal (`Esc to cancel · Tab to amend` / `Do you want to proceed?` + `❯ 1. Yes`)
        if let (startIdx, panel, change) = extractClaudeApprovalModal(lines: lines, footerIndex: footerIndex, footerLower: footerLower, footerLine: footerTrimmed) {
            return (Array(lines[..<startIdx]), change.map { .change($0, panel) } ?? .interactive(panel))
        }

        // 0b. Claude Code `▔` (U+2594) Overline-Anchored Modals (Settings Status/Config/Usage/Stats, Permissions, MCP, Select model, Help, Memory)
        if let (startIdx, parsed) = extractClaudeOverlineModal(lines: lines, footerIndex: footerIndex) {
            return (Array(lines[..<startIdx]), parsed)
        }

        // 0c. Claude Code Inline Slash Autocomplete (`❯ /mcp  desc` above `─── / ❯ /... / ───`)
        if let (startIdx, panel) = extractClaudeSlashMenuModal(lines: lines) {
            return (Array(lines[..<startIdx]), .interactive(panel))
        }

        // 1. Codex `/diff` pager (`q close` + `↑/↓ to scroll` / `/ D I F F /`)
        if footerLower == "q close" || (footerLower.contains("q close") && footerLower.count <= 24) {
            let prevTrimmed = footerIndex > 0 ? lines[footerIndex - 1].trimmingCharacters(in: .whitespaces).lowercased() : ""
            if prevTrimmed.contains("↑/↓ to scroll") || prevTrimmed.contains("pgup/pgdn") {
                var startIdx = 0
                for k in stride(from: footerIndex - 1, through: 0, by: -1) {
                    if lines[k].trimmingCharacters(in: .whitespaces).hasPrefix("/ D I F F /") {
                        startIdx = k
                        break
                    }
                }
                let modalSlice = Array(lines[startIdx...footerIndex])
                let modal = parseCodexDiffModal(lines: modalSlice)
                return (Array(lines[..<startIdx]), .interactive(modal))
            }
        }

        // 2. Codex `?` Keyboard shortcuts (`? / esc close`)
        if footerLower == "? / esc close" {
            if let startIdx = lines[...footerIndex].lastIndex(where: {
                $0.trimmingCharacters(in: .whitespaces).lowercased() == "keyboard shortcuts"
            }) {
                let modalSlice = Array(lines[startIdx...footerIndex])
                let modal = parseCodexShortcutsModal(lines: modalSlice)
                return (Array(lines[..<startIdx]), .interactive(modal))
            }
        }

        // 3. Codex `f2` Warnings (`k keep & next · esc dismiss & close`)
        if footerLower.contains("k keep & next") && footerLower.contains("esc dismiss & close") {
            if let startIdx = lines[...footerIndex].lastIndex(where: {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("Warnings ·") || t == "Warnings"
            }) {
                let modalSlice = Array(lines[startIdx...footerIndex])
                let modal = parseCodexWarningsModal(lines: modalSlice, footerLine: footerTrimmed)
                return (Array(lines[..<startIdx]), .interactive(modal))
            }
        }

        // 4. Codex Command Approval (`Press enter to confirm or esc to cancel`)
        if footerLower.contains("press enter to confirm or esc to cancel")
            || (footerLower.contains("enter to confirm") && footerLower.contains("esc to cancel")) {
            if let (startIdx, panel) = extractCodexApprovalModal(lines: lines, footerIndex: footerIndex, footerLine: footerTrimmed) {
                return (Array(lines[..<startIdx]), .interactive(panel))
            }
        }

        // 5. Codex Picker (`enter select · esc back` / `enter continue · esc back`)
        if footerLower == "enter select · esc back"
            || footerLower == "enter continue · esc back"
            || (footerLower.contains("enter select") && footerLower.contains("esc back"))
            || (footerLower.contains("enter continue") && footerLower.contains("esc back")) {
            if let (startIdx, panel) = extractCodexPickerModal(lines: lines, footerIndex: footerIndex, footerLine: footerTrimmed) {
                return (Array(lines[..<startIdx]), .interactive(panel))
            }
        }

        // 6. `agy` Scrollable Metric Modal (`↑/↓ Scroll · pgup/pgdown Page ... · esc Close`)
        //    or `agy` Interactive Keyboard Modal (`Keyboard: ↑/↓ Navigate ...`)
        let isAgyScrollFooter = footerLower.contains("pgup/pgdown") && footerLower.contains("esc close")
        let isAgyKeyboardFooter = footerTrimmed.hasPrefix("Keyboard:")
        if isAgyScrollFooter || isAgyKeyboardFooter {
            let (prefixEnd, modalStart) = locateAgyModalStart(lines: lines, footerIndex: footerIndex)
            if modalStart <= footerIndex {
                let bodySlice = Array(lines[modalStart..<footerIndex])
                if let parsed = parseAgyModal(lines: bodySlice, footerLine: footerTrimmed, isScrollModal: isAgyScrollFooter) {
                    return (Array(lines[..<prefixEnd]), parsed)
                }
            }
        }

        // 7. Codex inline slash command menu (`› /model  desc` ... `› /` ... `GPT-... · ~/...`)
        if let (startIdx, panel) = extractCodexSlashMenuModal(lines: lines) {
            return (Array(lines[..<startIdx]), .interactive(panel))
        }

        return (rawLines, nil)
    }

    private static func locateAgyModalStart(lines: [String], footerIndex: Int) -> (prefixEnd: Int, modalStart: Int) {
        // Primary anchor: the 3-line empty prompt box (`────` / `>` / `────`) immediately above every agy modal.
        if footerIndex >= 3 {
            for k in stride(from: footerIndex - 3, through: 0, by: -1) {
                let l0 = lines[k].trimmingCharacters(in: .whitespaces)
                let l1 = lines[k + 1].trimmingCharacters(in: .whitespaces)
                let l2 = lines[k + 2].trimmingCharacters(in: .whitespaces)
                if isDividerLine(l0) && (l1 == ">" || l1 == "❯") && isDividerLine(l2) {
                    return (k, k + 3)
                }
            }
        }

        // Fallback if top prompt box scrolled off the visible viewport: scan upwards for known agy modal headers.
        let knownHeaders = [
            "└ Models & Quota",
            "└ Context Usage",
            "MCP Servers",
            "Switch Model",
            "Permission Config Editor",
            "Settings",
            "Skills",
        ]
        for k in stride(from: footerIndex - 1, through: 0, by: -1) {
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if knownHeaders.contains(t) || t.hasPrefix("Antigravity CLI   ") {
                return (k, k)
            }
        }

        return (0, 0)
    }

    private static func parseAgyModal(lines: [String], footerLine: String, isScrollModal: Bool) -> ParsedModal? {
        guard let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
            .trimmingCharacters(in: .whitespaces) else {
            return nil
        }

        if firstNonEmpty == "└ Models & Quota" || firstNonEmpty == "Models & Quota" {
            return .metric(parseAgyUsageModal(lines: lines))
        }
        if firstNonEmpty == "└ Context Usage" || firstNonEmpty == "Context Usage" {
            return .metric(parseAgyContextModal(lines: lines))
        }
        if firstNonEmpty == "MCP Servers" {
            return .interactive(parseAgyMCPModal(lines: lines, footerLine: footerLine))
        }
        if firstNonEmpty == "Switch Model" {
            return .interactive(parseAgyModelModal(lines: lines, footerLine: footerLine))
        }
        if firstNonEmpty == "Permission Config Editor" {
            return .interactive(parseAgyPermissionsModal(lines: lines, footerLine: footerLine))
        }
        if firstNonEmpty == "Settings" {
            return .interactive(parseAgyConfigModal(lines: lines, footerLine: footerLine))
        }
        if firstNonEmpty.hasPrefix("Antigravity CLI   ") || (firstNonEmpty.hasPrefix("Antigravity CLI") && firstNonEmpty.contains("general")) {
            return .interactive(parseAgyHelpModal(lines: lines, footerLine: footerLine))
        }
        if firstNonEmpty == "Skills" {
            return .interactive(parseAgySkillsModal(lines: lines, footerLine: footerLine))
        }
        if isScrollModal {
            return .interactive(parseAgyGenericViewerModal(title: firstNonEmpty, lines: lines, footerLine: footerLine))
        }
        return .interactive(parseAgyGenericPickerModal(title: firstNonEmpty, lines: lines, footerLine: footerLine))
    }

    private static func parseAgyUsageModal(lines: [String]) -> ReaderMetricPanel {
        var subtitle: String?
        var sections: [ReaderMetricSection] = []
        var footnoteLines: [String] = []

        var currentTitle: String?
        var currentSubtitle: String?
        var currentBars: [ReaderMetricBar] = []

        func flushSection() {
            if currentTitle != nil || !currentBars.isEmpty {
                let secID = (currentTitle ?? "group-\(sections.count)").lowercased().replacingOccurrences(of: " ", with: "-")
                sections.append(ReaderMetricSection(
                    id: secID,
                    title: currentTitle,
                    subtitle: currentSubtitle,
                    bars: currentBars,
                    keyValues: []
                ))
            }
            currentTitle = nil
            currentSubtitle = nil
            currentBars = []
        }

        var idx = 0
        while idx < lines.count {
            let raw = lines[idx]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "└ Models & Quota" || trimmed == "Models & Quota" {
                idx += 1
                continue
            }

            if trimmed.hasPrefix("Account:") {
                subtitle = trimmed
                idx += 1
                continue
            }

            if trimmed.hasPrefix("│") {
                let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !body.isEmpty {
                    footnoteLines.append(body)
                }
                idx += 1
                continue
            }

            // Section header in ALL CAPS at column 0 (e.g. `GEMINI MODELS`, `CLAUDE AND GPT MODELS`)
            if leadingSpaces(raw) == 0 && trimmed.count >= 4
                && trimmed == trimmed.uppercased()
                && trimmed.contains(where: \.isLetter) {
                flushSection()
                currentTitle = trimmed
                idx += 1
                continue
            }

            if trimmed.lowercased().hasPrefix("models within this group:") {
                let rest = String(trimmed.dropFirst("Models within this group:".count)).trimmingCharacters(in: .whitespaces)
                currentSubtitle = rest.isEmpty ? trimmed : rest
                idx += 1
                continue
            }

            // Metric bar trio: label line, `[███░░░] 46.73%` bar line, optional `Refreshes in ...` / `Quota available` detail line.
            if idx + 1 < lines.count {
                let nextTrimmed = lines[idx + 1].trimmingCharacters(in: .whitespaces)
                if let barParsed = parseBracketedProgressBar(nextTrimmed) {
                    var detail: String?
                    var consumed = 2
                    if idx + 2 < lines.count {
                        let detailTrimmed = lines[idx + 2].trimmingCharacters(in: .whitespaces)
                        if !detailTrimmed.isEmpty && !detailTrimmed.hasPrefix("│")
                            && leadingSpaces(lines[idx + 2]) >= 2
                            && parseBracketedProgressBar(detailTrimmed) == nil {
                            detail = detailTrimmed
                            consumed = 3
                        }
                    }
                    let barID = "\(currentTitle ?? "s")-\(trimmed)-\(currentBars.count)".lowercased().replacingOccurrences(of: " ", with: "-")
                    currentBars.append(ReaderMetricBar(
                        id: barID,
                        label: trimmed,
                        percent: barParsed.percent,
                        valueText: barParsed.valueText,
                        detail: detail
                    ))
                    idx += consumed
                    continue
                }
            }

            idx += 1
        }

        flushSection()

        let footnote = footnoteLines.isEmpty ? nil : footnoteLines.reduce("") { acc, cur in
            acc.isEmpty ? cur : joinReflowed(acc, cur)
        }

        return ReaderMetricPanel(
            title: "Models & Quota",
            subtitle: subtitle,
            sections: sections,
            footnote: footnote,
            modalActions: [
                ReaderInteractiveAction(id: "pgup", label: "PGUP", keyName: "pageup", isPrimary: false),
                ReaderInteractiveAction(id: "pgdn", label: "PGDN", keyName: "pagedown", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ]
        )
    }

    private static func stripContextWafflePrefix(_ line: String) -> String {
        if let range = line.range(of: #"^\s*(?:[◉⛁□⊠●○]\s+){5,}\s*"#, options: .regularExpression) {
            return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func parseAgyContextModal(lines: [String]) -> ReaderMetricPanel {
        var subtitle: String?
        var usageBar: ReaderMetricBar?
        var usageNotes: [String] = []
        var breakdownKVs: [ReaderKeyValue] = []
        var extraSections: [ReaderMetricSection] = []
        var footnote: String?

        var currentExtraTitle: String?
        var currentExtraKVs: [ReaderKeyValue] = []

        func flushExtraSection() {
            if let title = currentExtraTitle {
                extraSections.append(ReaderMetricSection(
                    id: title.lowercased().replacingOccurrences(of: " ", with: "-"),
                    title: title,
                    subtitle: nil,
                    bars: [],
                    keyValues: currentExtraKVs
                ))
            }
            currentExtraTitle = nil
            currentExtraKVs = []
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "└ Context Usage" || trimmed == "Context Usage" {
                continue
            }

            // Waffle-grid right-side lines
            if raw.range(of: #"^\s*(?:[◉⛁□⊠●○]\s+){5,}"#, options: .regularExpression) != nil {
                let right = stripContextWafflePrefix(raw)
                guard !right.isEmpty else { continue }

                // Primary summary header: `Gemini 4 Neon (High) · 33.0k/1.0M tokens (3.1%)`
                if usageBar == nil && right.contains("tokens") && right.contains("%") {
                    let parts = right.components(separatedBy: " · ")
                    let modelPart = parts.count >= 2 ? parts[0].trimmingCharacters(in: .whitespaces) : nil
                    let valuePart = parts.count >= 2 ? parts.dropFirst().joined(separator: " · ").trimmingCharacters(in: .whitespaces) : right
                    subtitle = modelPart
                    usageBar = ReaderMetricBar(
                        id: "context-usage",
                        label: "Context Window",
                        percent: extractFirstDoublePercent(valuePart),
                        valueText: valuePart,
                        detail: nil
                    )
                    continue
                }

                // Token breakdown KV row (`◉ User messages: 0 tokens (0.0%)`, `⛁ System prompt: ...`, `□ Free space: ...`, `⊠ Checkpoint buffer: ...`)
                var cleanedRight = right
                if let first = cleanedRight.first, "◉⛁□⊠●○".contains(first) {
                    cleanedRight = String(cleanedRight.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                if let colon = cleanedRight.firstIndex(of: ":"),
                   !cleanedRight.lowercased().hasPrefix("to override") {
                    let key = String(cleanedRight[..<colon]).trimmingCharacters(in: .whitespaces)
                    let value = String(cleanedRight[cleanedRight.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty && !value.isEmpty {
                        breakdownKVs.append(ReaderKeyValue(
                            id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(breakdownKVs.count)",
                            key: key,
                            value: value,
                            status: nil
                        ))
                        continue
                    }
                }

                usageNotes.append(right)
                continue
            }

            if trimmed.hasPrefix("Related:") {
                flushExtraSection()
                footnote = trimmed
                continue
            }

            // Section below waffle grid: `Checkpoints (1) · /rewind`, `System files · auto-loaded`
            if !trimmed.hasPrefix("└") && (trimmed.hasPrefix("Checkpoints") || trimmed.hasPrefix("System files") || trimmed.contains(" · ")) {
                flushExtraSection()
                currentExtraTitle = trimmed
                continue
            }

            if trimmed.hasPrefix("└") {
                let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                guard !body.isEmpty else { continue }
                if let colon = body.firstIndex(of: ":") {
                    let key = String(body[..<colon]).trimmingCharacters(in: .whitespaces)
                    let value = String(body[body.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    let status: ReaderSubagentStatus? = key.lowercased().contains("active") ? .completed : nil
                    currentExtraKVs.append(ReaderKeyValue(
                        id: "extra-\(currentExtraKVs.count)",
                        key: key,
                        value: value,
                        status: status
                    ))
                } else {
                    currentExtraKVs.append(ReaderKeyValue(
                        id: "extra-\(currentExtraKVs.count)",
                        key: String(format: "%02d", currentExtraKVs.count + 1),
                        value: body,
                        status: nil
                    ))
                }
            }
        }

        flushExtraSection()

        var sections: [ReaderMetricSection] = []
        if let bar = usageBar {
            let conciseNotes = usageNotes.filter { !$0.lowercased().hasPrefix("to override,") }
            let detailText = conciseNotes.isEmpty ? nil : conciseNotes.joined(separator: " · ")
            let finalBar = ReaderMetricBar(
                id: bar.id,
                label: bar.label,
                percent: bar.percent,
                valueText: bar.valueText,
                detail: detailText
            )
            sections.append(ReaderMetricSection(
                id: "usage",
                title: "TOKEN BREAKDOWN",
                subtitle: nil,
                bars: [finalBar],
                keyValues: breakdownKVs
            ))
        } else if !breakdownKVs.isEmpty {
            sections.append(ReaderMetricSection(
                id: "usage",
                title: "TOKEN BREAKDOWN",
                subtitle: nil,
                bars: [],
                keyValues: breakdownKVs
            ))
        }
        sections.append(contentsOf: extraSections)

        return ReaderMetricPanel(
            title: "Context Usage",
            subtitle: subtitle,
            sections: sections,
            footnote: footnote,
            modalActions: [
                ReaderInteractiveAction(id: "pgup", label: "PGUP", keyName: "pageup", isPrimary: false),
                ReaderInteractiveAction(id: "pgdn", label: "PGDN", keyName: "pagedown", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ]
        )
    }

    private static func parseAgyMCPModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var subtitle: String?
        var options: [ReaderInteractiveOption] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "MCP Servers" { continue }

            var working = trimmed
            var isSelected = false
            if working.hasPrefix("> ") || working.hasPrefix(">\t") {
                isSelected = true
                working = String(working.dropFirst()).trimmingCharacters(in: .whitespaces)
            }

            if let first = working.first, "✓✔✗✘○●⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏".contains(first) {
                let status: ReaderSubagentStatus
                if first == "✓" || first == "✔" {
                    status = .completed
                } else if first == "✗" || first == "✘" {
                    status = .failed
                } else if first == "○" {
                    status = .queued
                } else {
                    status = .running
                }

                let afterGlyph = String(working.dropFirst()).trimmingCharacters(in: .whitespaces)
                let (name, restRaw) = splitFirstTokenAndRest(afterGlyph)
                var rest = restRaw
                var badge: String?
                for candidateBadge in ["[Auth Needed]", "[Authed]", "[Disabled]", "[Error]"] {
                    if let range = rest.range(of: candidateBadge) {
                        badge = candidateBadge
                        rest.removeSubrange(range)
                        rest = rest.trimmingCharacters(in: .whitespaces)
                        break
                    }
                }
                while rest.contains("  ") {
                    rest = rest.replacingOccurrences(of: "  ", with: " ")
                }

                let idx = options.count
                options.append(ReaderInteractiveOption(
                    id: "\(name.lowercased())-\(idx)",
                    index: idx,
                    label: name,
                    detail: rest.isEmpty ? nil : rest,
                    badge: badge,
                    status: status,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            } else if subtitle == nil {
                subtitle = trimmed
            }
        }

        return ReaderInteractivePanel(
            kind: .mcpList,
            title: "MCP Servers",
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "actions", label: "ACTIONS", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "exit", label: "EXIT", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseAgyModelModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var searchQuery: String?
        var options: [ReaderInteractiveOption] = []
        var slider: ReaderSliderControl?

        var idx = 0
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "Switch Model" || isDividerLine(trimmed) {
                idx += 1
                continue
            }

            if trimmed.hasPrefix("Search:") {
                searchQuery = String(trimmed.dropFirst("Search:".count)).trimmingCharacters(in: .whitespaces)
                idx += 1
                continue
            }

            if trimmed.hasPrefix("Effort") && (trimmed.contains("●") || trimmed.contains("◉") || trimmed.contains("○")) {
                let (parsedSlider, nextIndex) = parseAgyEffortSlider(lines: lines, startIndex: idx)
                slider = parsedSlider
                idx = nextIndex
                continue
            }

            var working = trimmed
            var isSelected = false
            if working.hasPrefix("> ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }

            var badge: String?
            if let range = working.range(of: "(current)") {
                badge = "(current)"
                working.removeSubrange(range)
                working = working.trimmingCharacters(in: .whitespaces)
            }

            if !working.isEmpty {
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "\(working.lowercased())-\(optIdx)",
                    index: optIdx,
                    label: working,
                    detail: nil,
                    badge: badge,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            }
            idx += 1
        }

        return ReaderInteractivePanel(
            kind: .picker,
            title: "Switch Model",
            subtitle: nil,
            searchQuery: searchQuery,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: slider,
            bodyLines: [],
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "back", label: "BACK", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseAgyEffortSlider(lines: [String], startIndex: Int) -> (ReaderSliderControl?, Int) {
        let trackLine = lines[startIndex].trimmingCharacters(in: .whitespaces)
        var markers: [Character] = []
        for ch in trackLine where ch == "●" || ch == "◉" || ch == "○" {
            markers.append(ch)
        }
        let selectedIndex = markers.firstIndex(of: "◉")
            ?? markers.lastIndex(of: "●")
            ?? 0

        var steps: [String] = []
        var description: String?
        var j = startIndex + 1

        if j < lines.count {
            let stepLine = lines[j].trimmingCharacters(in: .whitespaces)
            let tokens = stepLine.split(whereSeparator: \.isWhitespace).map(String.init)
            if tokens.count >= 2 {
                steps = tokens
                j += 1
            }
        }
        if j < lines.count {
            let descLine = lines[j].trimmingCharacters(in: .whitespaces)
            if !descLine.isEmpty && !descLine.hasPrefix("Keyboard:") {
                description = descLine
                j += 1
            }
        }

        guard !steps.isEmpty else { return (nil, j) }
        let clampedIndex = min(max(0, selectedIndex), steps.count - 1)
        return (ReaderSliderControl(label: "Effort", steps: steps, selectedIndex: clampedIndex, description: description), j)
    }

    private static func parseAgyPermissionsModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var subtitle: String?
        var options: [ReaderInteractiveOption] = []
        var bodyLines: [String] = []

        var inOptions = false
        var finishedOptions = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed == "Permission Config Editor" { continue }
            if trimmed.isEmpty {
                if inOptions {
                    finishedOptions = true
                }
                continue
            }

            if !inOptions && !finishedOptions && !trimmed.hasPrefix("> ") && trimmed.hasSuffix(":") {
                subtitle = trimmed
                continue
            }

            if !finishedOptions {
                var working = trimmed
                var isSelected = false
                if working.hasPrefix("> ") {
                    isSelected = true
                    working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                inOptions = true
                let idx = options.count
                options.append(ReaderInteractiveOption(
                    id: "\(working.lowercased())-\(idx)",
                    index: idx,
                    label: working,
                    detail: nil,
                    badge: nil,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            } else {
                bodyLines.append(trimmed)
            }
        }

        return ReaderInteractivePanel(
            kind: .picker,
            title: "Permission Config Editor",
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "save", label: "SAVE", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseAgyConfigModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var searchQuery: String?
        var options: [ReaderInteractiveOption] = []
        var descLines: [String] = []
        var inOptions = false
        var finishedOptions = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed == "Settings" || isDividerLine(trimmed) { continue }
            if trimmed.isEmpty {
                if inOptions {
                    finishedOptions = true
                }
                continue
            }
            if trimmed.hasPrefix("Search:") {
                searchQuery = String(trimmed.dropFirst("Search:".count)).trimmingCharacters(in: .whitespaces)
                continue
            }

            if !finishedOptions {
                var working = trimmed
                var isSelected = false
                if working.hasPrefix("> ") {
                    isSelected = true
                    working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                if let (label, value) = splitTwoColumns(working) {
                    inOptions = true
                    let idx = options.count
                    options.append(ReaderInteractiveOption(
                        id: "\(label.lowercased())-\(idx)",
                        index: idx,
                        label: label,
                        detail: nil,
                        badge: value,
                        status: nil,
                        isSelected: isSelected,
                        shortcutKey: nil
                    ))
                    continue
                }
            }

            finishedOptions = true
            descLines.append(trimmed)
        }

        let bodyLines: [String]
        if descLines.isEmpty {
            bodyLines = []
        } else {
            let joined = descLines.reduce("") { acc, cur in
                acc.isEmpty ? cur : joinReflowed(acc, cur)
            }
            bodyLines = [joined]
        }

        return ReaderInteractivePanel(
            kind: .settings,
            title: "Settings",
            subtitle: nil,
            searchQuery: searchQuery,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "left", label: "← VALUE", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "VALUE →", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "exit", label: "EXIT", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseAgyHelpModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var title = "Antigravity CLI"
        var subtitle: String?
        var tabs: [String] = []
        var metadata: [ReaderKeyValue] = []
        var bodyLines: [String] = []

        var parsedHeader = false
        var currentParagraph = ""

        func flushParagraph() {
            if !currentParagraph.isEmpty {
                bodyLines.append(currentParagraph)
                currentParagraph = ""
            }
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if !parsedHeader && trimmed.hasPrefix("Antigravity CLI") {
                parsedHeader = true
                var headerLine = trimmed
                if let hintRange = headerLine.range(of: #"\s*\([^)]*cycle[^)]*\)\s*$"#, options: [.regularExpression, .caseInsensitive]) {
                    headerLine.removeSubrange(hintRange)
                }
                let cols = splitMultiColumns(headerLine)
                if let first = cols.first {
                    title = first
                    tabs = Array(cols.dropFirst())
                }
                continue
            }

            if trimmed.hasPrefix("Version ") && subtitle == nil {
                flushParagraph()
                subtitle = trimmed
                continue
            }

            if let (key, value) = extractAlignedKeyValue(trimmed) {
                flushParagraph()
                metadata.append(ReaderKeyValue(
                    id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(metadata.count)",
                    key: key,
                    value: value,
                    status: nil
                ))
                continue
            }

            if trimmed.contains("@") && trimmed.contains("(") && trimmed.hasSuffix(")") && metadata.isEmpty {
                flushParagraph()
                metadata.append(ReaderKeyValue(
                    id: "account",
                    key: "Account",
                    value: trimmed,
                    status: nil
                ))
                continue
            }

            if trimmed == "Quick Reference" {
                flushParagraph()
                bodyLines.append(trimmed)
                continue
            }

            if leadingSpaces(raw) >= 2 && trimmed.hasPrefix("/") {
                flushParagraph()
                bodyLines.append(trimmed)
                continue
            }

            currentParagraph = currentParagraph.isEmpty ? trimmed : joinReflowed(currentParagraph, trimmed)
        }
        flushParagraph()

        return ReaderInteractivePanel(
            kind: .viewer,
            title: title,
            subtitle: subtitle,
            searchQuery: nil,
            tabs: tabs,
            metadata: metadata,
            commandPreview: nil,
            options: [],
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "TAB →", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "tab", label: "TAB", keyName: "tab", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ],
            hasCursorNavigation: false
        )
    }

    private static func parseAgySkillsModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var subtitleParts: [String] = []
        var metadata: [ReaderKeyValue] = []
        var options: [ReaderInteractiveOption] = []
        var inCreateSection = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "Skills" { continue }

            if trimmed.range(of: #"^\d+\s+skills?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                subtitleParts.append(trimmed)
                continue
            }

            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.lowercased().contains("of") {
                subtitleParts.append(trimmed)
                continue
            }

            if trimmed == "Create new skills" {
                inCreateSection = true
                continue
            }

            if leadingSpaces(raw) == 0 && (trimmed.contains(" · From ") || trimmed.hasPrefix("Shared skills")) {
                inCreateSection = false
                continue
            }

            if inCreateSection, let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty && !val.isEmpty {
                    metadata.append(ReaderKeyValue(
                        id: "create-\(key.lowercased())",
                        key: key,
                        value: val,
                        status: nil
                    ))
                    continue
                }
            }

            if leadingSpaces(raw) >= 1 || trimmed.hasPrefix("> ") {
                var working = trimmed
                var isSelected = false
                if working.hasPrefix("> ") {
                    isSelected = true
                    working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                }
                if let colon = working.firstIndex(of: ":") {
                    let name = String(working[..<colon]).trimmingCharacters(in: .whitespaces)
                    let desc = String(working[working.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty && !name.contains(" ") {
                        let idx = options.count
                        options.append(ReaderInteractiveOption(
                            id: "\(name.lowercased())-\(idx)",
                            index: idx,
                            label: name,
                            detail: desc.isEmpty ? nil : desc,
                            badge: nil,
                            status: nil,
                            isSelected: isSelected,
                            shortcutKey: nil
                        ))
                    }
                }
            }
        }

        return ReaderInteractivePanel(
            kind: .picker,
            title: "Skills",
            subtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "),
            searchQuery: nil,
            tabs: [],
            metadata: metadata,
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "view", label: "VIEW", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "cancel", label: "CANCEL", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseAgyGenericViewerModal(title: String, lines: [String], footerLine: String) -> ReaderInteractivePanel {
        let cleanTitle = title.hasPrefix("└ ") ? String(title.dropFirst(2)).trimmingCharacters(in: .whitespaces) : title
        var bodyLines: [String] = []
        var skippedTitle = false
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if !skippedTitle && trimmed == title {
                skippedTitle = true
                continue
            }
            bodyLines.append(trimmed)
        }
        return ReaderInteractivePanel(
            kind: .viewer,
            title: cleanTitle,
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: [],
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "pgup", label: "PGUP", keyName: "pageup", isPrimary: false),
                ReaderInteractiveAction(id: "pgdn", label: "PGDN", keyName: "pagedown", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ],
            hasCursorNavigation: false
        )
    }

    private static func parseAgyGenericPickerModal(title: String, lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var options: [ReaderInteractiveOption] = []
        var bodyLines: [String] = []
        var skippedTitle = false
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isDividerLine(trimmed) { continue }
            if !skippedTitle && trimmed == title {
                skippedTitle = true
                continue
            }
            if trimmed.hasPrefix("> ") {
                let label = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                let idx = options.count
                options.append(ReaderInteractiveOption(
                    id: "opt-\(idx)",
                    index: idx,
                    label: label,
                    detail: nil,
                    badge: nil,
                    status: nil,
                    isSelected: true,
                    shortcutKey: nil
                ))
            } else {
                bodyLines.append(trimmed)
            }
        }
        return ReaderInteractivePanel(
            kind: options.isEmpty ? .viewer : .picker,
            title: title,
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: !options.isEmpty
        )
    }

    private static func parseCodexDiffModal(lines: [String]) -> ReaderInteractivePanel {
        var bodyLines: [String] = []
        var footerParts: [String] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("/ D I F F /") { continue }
            if trimmed == "~" { continue }
            if trimmed.hasPrefix("────") && trimmed.contains("%") { continue }
            let lower = trimmed.lowercased()
            if lower.contains("↑/↓ to scroll") || lower == "q close" {
                footerParts.append(trimmed)
                continue
            }
            bodyLines.append(raw)
        }

        let cleanedBody = dedent(bodyLines)
        return ReaderInteractivePanel(
            kind: .viewer,
            title: "Diff",
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: [],
            slider: nil,
            bodyLines: cleanedBody,
            footerHint: footerParts.isEmpty ? "q close" : footerParts.joined(separator: " · "),
            actions: [
                ReaderInteractiveAction(id: "pgup", label: "PGUP", keyName: "pageup", isPrimary: false),
                ReaderInteractiveAction(id: "pgdn", label: "PGDN", keyName: "pagedown", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "q", isPrimary: true),
            ],
            hasCursorNavigation: false
        )
    }

    private static func parseCodexShortcutsModal(lines: [String]) -> ReaderInteractivePanel {
        var rawBody: [String] = []
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let cleaned = trimmed.hasPrefix("›") ? stripBrailleScalars(trimmed) : trimmed
            let lower = cleaned.lowercased()
            if trimmed.isEmpty { continue }
            if lower == "keyboard shortcuts" || lower == "? / esc close" { continue }
            if isCodexIdlePromptLine(cleaned) || isCodexModelStatusBar(cleaned) { continue }
            rawBody.append(raw)
        }

        return ReaderInteractivePanel(
            kind: .viewer,
            title: "Keyboard shortcuts",
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: [],
            slider: nil,
            bodyLines: dedent(rawBody),
            footerHint: "? / esc close",
            actions: [
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ],
            hasCursorNavigation: false
        )
    }

    private static func parseCodexWarningsModal(lines: [String], footerLine: String) -> ReaderInteractivePanel {
        var title = "Warnings"
        var subtitle: String?
        var paragraphs: [String] = []
        var current = ""

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed == footerLine { continue }
            if trimmed.isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current)
                    current = ""
                }
                continue
            }
            if trimmed.hasPrefix("Warnings ·") {
                title = "Warnings"
                subtitle = String(trimmed.dropFirst("Warnings ·".count)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if trimmed == "Warnings" {
                continue
            }
            current = current.isEmpty ? trimmed : joinReflowed(current, trimmed)
        }
        if !current.isEmpty {
            paragraphs.append(current)
        }

        return ReaderInteractivePanel(
            kind: .viewer,
            title: title,
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: [],
            slider: nil,
            bodyLines: paragraphs,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "prev", label: "← PREV", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "next", label: "NEXT →", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "keep", label: "KEEP", keyName: "k", isPrimary: true),
                ReaderInteractiveAction(id: "dismiss", label: "DISMISS", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: false
        )
    }

    private static func extractCodexApprovalModal(
        lines: [String],
        footerIndex: Int,
        footerLine: String
    ) -> (startIndex: Int, panel: ReaderInteractivePanel)? {
        // Scan up past blanks & numbered options, then command preview, Reason, Environment, and question title.
        var scan = footerIndex - 1
        while scan >= 0 && lines[scan].trimmingCharacters(in: .whitespaces).isEmpty {
            scan -= 1
        }
        guard scan >= 0 else { return nil }

        var numberedStart = scan
        var sawOption = false
        while numberedStart >= 0 {
            let t = lines[numberedStart].trimmingCharacters(in: .whitespaces)
            if parseNumberedOptionLine(t) != nil {
                sawOption = true
                numberedStart -= 1
            } else {
                break
            }
        }
        guard sawOption else { return nil }

        var headerStart = numberedStart
        var foundQuestion = false
        var scannedLines = 0
        while headerStart >= 0 && scannedLines < 18 {
            let t = lines[headerStart].trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                headerStart -= 1
                scannedLines += 1
                continue
            }
            if t.hasPrefix("• ") || t.hasPrefix("› ") || t.hasPrefix(">_ ") || isDividerLine(t) {
                headerStart += 1
                break
            }
            let lower = t.lowercased()
            if lower.hasPrefix("would you like") || lower.hasPrefix("do you want") || lower.hasPrefix("allow ") {
                foundQuestion = true
                break
            }
            headerStart -= 1
            scannedLines += 1
        }
        let startIdx = max(0, foundQuestion ? headerStart : (numberedStart + 1))
        let slice = Array(lines[startIdx..<footerIndex])

        var title = "Command Approval"
        var metadata: [ReaderKeyValue] = []
        var commandLines: [String] = []
        var options: [ReaderInteractiveOption] = []
        var bodyLines: [String] = []
        var foundTitle = false

        for raw in slice {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if let parsed = parseNumberedOptionLine(trimmed) {
                var label = parsed.body
                var shortcutKey: String? = parsed.number
                var badge: String?
                if let match = label.range(of: #"\s*\(([a-zA-Z0-9]+)\)\s*$"#, options: .regularExpression) {
                    let paren = String(label[match]).trimmingCharacters(in: .whitespaces)
                    let key = String(paren.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                    shortcutKey = key.lowercased()
                    badge = key.uppercased()
                    label.removeSubrange(match)
                    label = label.trimmingCharacters(in: .whitespaces)
                }
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "approval-\(optIdx)",
                    index: optIdx,
                    label: label,
                    detail: nil,
                    badge: badge,
                    status: nil,
                    isSelected: parsed.isSelected,
                    shortcutKey: shortcutKey
                ))
                continue
            }

            if trimmed.hasPrefix("$ ") {
                commandLines.append(trimmed)
                continue
            }

            if trimmed.hasPrefix("Environment:") || trimmed.hasPrefix("Reason:") || trimmed.hasPrefix("Command:") || trimmed.hasPrefix("Directory:") {
                if let colon = trimmed.firstIndex(of: ":") {
                    let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                    let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    metadata.append(ReaderKeyValue(
                        id: key.lowercased(),
                        key: key,
                        value: val,
                        status: nil
                    ))
                    continue
                }
            }

            if !foundTitle {
                title = trimmed
                foundTitle = true
            } else {
                bodyLines.append(trimmed)
            }
        }

        let panel = ReaderInteractivePanel(
            kind: .approval,
            title: title,
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: metadata,
            commandPreview: commandLines.isEmpty ? nil : commandLines.joined(separator: "\n"),
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "allow", label: "ALLOW", keyName: "y", isPrimary: false),
                ReaderInteractiveAction(id: "confirm", label: "CONFIRM", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "deny", label: "DENY", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
        return (startIdx, panel)
    }

    private static func extractCodexPickerModal(
        lines: [String],
        footerIndex: Int,
        footerLine: String
    ) -> (startIndex: Int, panel: ReaderInteractivePanel)? {
        var scan = footerIndex - 1
        while scan >= 0 {
            let t = lines[scan].trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t == "↓" || t == "↑" {
                scan -= 1
            } else {
                break
            }
        }
        guard scan >= 0 else { return nil }

        // Collect contiguous numbered options backwards.
        var optionLines: [(isSelected: Bool, number: String, body: String)] = []
        var optCursor = scan
        while optCursor >= 0 {
            let t = lines[optCursor].trimmingCharacters(in: .whitespaces)
            if let parsed = parseNumberedOptionLine(t) {
                optionLines.append(parsed)
                optCursor -= 1
            } else {
                break
            }
        }
        guard !optionLines.isEmpty else { return nil }
        optionLines.reverse()

        // Scan upwards for the modal title, optional path subtitle, and optional intro paragraph (like `Folder access`),
        // stopping strictly before history lines (`/status`, `/mcp`, `Weekly limit:`, `Use /mcp verbose`, etc.).
        var startIdx = optCursor + 1
        var preambleParagraphs: [[String]] = []
        var pCursor = optCursor
        var currentPara: [String] = []
        var blankGap = 0

        func isHistoryBoundaryLine(_ trimmed: String) -> Bool {
            let lower = trimmed.lowercased()
            let isSlashCommandEcho = trimmed.range(of: #"^/[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil
            return trimmed.hasPrefix("• ")
                || trimmed.hasPrefix("› ")
                || trimmed.hasPrefix(">_ ")
                || trimmed.hasPrefix("╰")
                || isSlashCommandEcho
                || trimmed.hasPrefix("🔌")
                || isDividerLine(trimmed)
                || lower.hasPrefix("use /mcp verbose")
                || lower.hasPrefix("weekly limit:")
                || lower.hasPrefix("context window:")
                || lower.hasPrefix("worked for ")
        }

        while pCursor >= 0 && preambleParagraphs.count < 2 {
            let t = lines[pCursor].trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                if !currentPara.isEmpty {
                    currentPara.reverse()
                    preambleParagraphs.append(currentPara)
                    currentPara = []
                    // If the paragraph we just collected looks like a standalone short title (not ending with sentence punct), stop!
                    if let firstGroup = preambleParagraphs.last,
                       firstGroup.count == 1,
                       let only = firstGroup.first,
                       only.count <= 48,
                       let lastCh = only.last,
                       !".!?。！？".contains(lastCh) {
                        break
                    }
                }
                blankGap += 1
                if blankGap > 4 { break }
                pCursor -= 1
                continue
            }
            if isHistoryBoundaryLine(t) {
                break
            }
            blankGap = 0
            currentPara.append(t)
            startIdx = pCursor
            pCursor -= 1
        }
        if !currentPara.isEmpty {
            currentPara.reverse()
            preambleParagraphs.append(currentPara)
        }
        preambleParagraphs.reverse()

        var title = "Select Option"
        var subtitle: String?
        var bodyLines: [String] = []

        if let headerGroup = preambleParagraphs.first {
            title = headerGroup.first ?? title
            if headerGroup.count > 1 {
                subtitle = headerGroup.dropFirst().joined(separator: " · ")
            }
            for extra in preambleParagraphs.dropFirst() {
                let reflowed = extra.reduce("") { acc, cur in
                    acc.isEmpty ? cur : joinReflowed(acc, cur)
                }
                if !reflowed.isEmpty {
                    bodyLines.append(reflowed)
                }
            }
        }

        let options: [ReaderInteractiveOption] = optionLines.enumerated().map { idx, item in
            var left: String
            var detail: String?
            if let (col1, col2) = splitTwoColumns(item.body) {
                left = col1
                detail = col2
            } else {
                left = item.body
                detail = nil
            }
            var badge: String?
            if let range = left.range(of: "(current)") {
                badge = "(current)"
                left.removeSubrange(range)
                left = left.trimmingCharacters(in: .whitespaces)
            }
            return ReaderInteractiveOption(
                id: "picker-\(item.number)-\(idx)",
                index: idx,
                label: left,
                detail: detail,
                badge: badge,
                status: nil,
                isSelected: item.isSelected,
                shortcutKey: item.number
            )
        }

        let panel = ReaderInteractivePanel(
            kind: .picker,
            title: title,
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "back", label: "BACK", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
        return (startIdx, panel)
    }

    private static func extractCodexSlashMenuModal(lines: [String]) -> (startIndex: Int, panel: ReaderInteractivePanel)? {
        var idx = lines.count - 1
        while idx >= 0 {
            let t = lines[idx].trimmingCharacters(in: .whitespaces)
            if t.isEmpty || isCodexModelStatusBar(t) {
                idx -= 1
            } else {
                break
            }
        }
        guard idx >= 2 else { return nil }

        let promptTrimmed = stripBrailleScalars(lines[idx].trimmingCharacters(in: .whitespaces))
        guard promptTrimmed.hasPrefix("› /") else { return nil }
        let query = String(promptTrimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        guard !query.contains(" ") else { return nil }

        var scan = idx - 1
        while scan >= 0 && lines[scan].trimmingCharacters(in: .whitespaces).isEmpty {
            scan -= 1
        }
        guard scan >= 0 else { return nil }

        var items: [(isSelected: Bool, command: String, desc: String)] = []
        var startIdx = scan + 1
        while scan >= 0 {
            let t = lines[scan].trimmingCharacters(in: .whitespaces)
            var working = t
            var isSelected = false
            if working.hasPrefix("› ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if working.hasPrefix("/"), let (cmd, desc) = splitTwoColumns(working), !cmd.contains(" ") {
                items.append((isSelected: isSelected, command: cmd, desc: desc))
                startIdx = scan
                scan -= 1
            } else {
                break
            }
        }
        guard items.count >= 2 else { return nil }
        items.reverse()

        let options = items.enumerated().map { optIdx, item in
            ReaderInteractiveOption(
                id: "slash-\(item.command)-\(optIdx)",
                index: optIdx,
                label: item.command,
                detail: item.desc,
                badge: nil,
                status: nil,
                isSelected: item.isSelected,
                shortcutKey: nil
            )
        }
        let panel = ReaderInteractivePanel(
            kind: .picker,
            title: "Slash Commands",
            subtitle: nil,
            searchQuery: query,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: "↑/↓ Navigate · enter Select · esc Cancel",
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "cancel", label: "CANCEL", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
        return (startIdx, panel)
    }

    // MARK: - Live Bottom Modals (Claude Code `v2.1+`)

    private static func isClaudeModalTopRule(_ trimmed: String) -> Bool {
        ClaudeDialogParser.isOverline(trimmed)
    }

    private static func isClaudeDashedRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 6 else { return false }
        var dashCount = 0
        for scalar in trimmed.unicodeScalars {
            if scalar == "\u{254C}" || scalar == "\u{2504}" || scalar == "\u{2508}" {
                dashCount += 1
            } else if scalar != " " {
                return false
            }
        }
        return dashCount >= 6
    }

    private static func isClaudeSearchBoxBorder(_ trimmed: String) -> Bool {
        ((trimmed.hasPrefix("╭") && trimmed.hasSuffix("╮"))
            || (trimmed.hasPrefix("╰") && trimmed.hasSuffix("╯")))
            && isBoxDrawingTableRuleLine(trimmed)
    }

    static func extractClaudeSearchBoxQuery(_ trimmed: String) -> String? {
        var inner: String
        if trimmed.hasPrefix("⌕") {
            inner = trimmed
        } else if trimmed.hasPrefix("│"), trimmed.hasSuffix("│"), trimmed.contains("⌕") {
            inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        } else {
            return nil
        }
        if inner.hasPrefix("⌕") {
            inner = String(inner.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        let lower = inner.lowercased()
        if lower.isEmpty || lower == "type to search" || (lower.hasPrefix("search") && (lower.hasSuffix("…") || lower.hasSuffix("..."))) {
            return ""
        }
        return inner
    }

    static func isClaudeListOverflowHint(_ trimmed: String) -> Bool {
        trimmed.range(of: #"^[↓↑]\s+\d+\s+more$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func extractClaudeColonKV(_ trimmed: String) -> (String, String)? {
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
        let afterColon = trimmed[trimmed.index(after: colon)...]
        guard afterColon.first == " " || afterColon.first == "\t" else { return nil }
        let value = afterColon.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !value.isEmpty, key.count <= 36 else { return nil }
        let keyLower = key.lowercased()
        if keyLower == "http" || keyLower == "https" || keyLower == "learn more" || keyLower == "for more help" || keyLower == "docs" {
            return nil
        }
        return (key, value)
    }

    private static func parseClaudeUsagePercentBar(_ trimmed: String) -> (percent: Double, valueText: String)? {
        guard let regex = try? NSRegularExpression(
            pattern: #"^(?:[█▉▊▋▌▍▎▏▓▒░]+\s+)?(\d+(?:\.\d+)?)%\s+used$"#,
            options: [.caseInsensitive]
        ) else {
            return nil
        }
        let ns = trimmed as NSString
        guard let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        let pctStr = ns.substring(with: match.range(at: 1))
        guard let pct = Double(pctStr) else { return nil }
        return (pct, "\(pctStr)% used")
    }

    private static func extractClaudeOverlineModal(
        lines: [String],
        footerIndex: Int
    ) -> (startIndex: Int, modal: ParsedModal)? {
        // Locate the LAST full-width `▔` (U+2594) divider line above footerIndex.
        var ruleIdx: Int?
        let searchMin = max(0, footerIndex - 80)
        for k in stride(from: footerIndex - 1, through: searchMin, by: -1) {
            if isClaudeModalTopRule(lines[k].trimmingCharacters(in: .whitespaces)) {
                ruleIdx = k
                break
            }
        }
        guard let topRuleIndex = ruleIdx, topRuleIndex + 1 <= footerIndex else { return nil }

        let rawSlice = Array(lines[(topRuleIndex + 1)...footerIndex])
        let nonEmpty = rawSlice.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        // Guard against stale scrolled-up overline above a normal bottom composer box (`─── / ❯ ... / ───`).
        if rawSlice.count >= 3 {
            let tail = rawSlice.suffix(6).map { $0.trimmingCharacters(in: .whitespaces) }
            if tail.contains(where: { $0.hasPrefix("⏵⏵") || $0.hasPrefix("⏸") }) {
                return nil
            }
        }

        // Separate the bottom shortcut footer line if present.
        var footerLine: String?
        var bodySlice = rawSlice
        if let lastRawIdx = bodySlice.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let candidate = bodySlice[lastRawIdx].trimmingCharacters(in: .whitespaces)
            let candLower = candidate.lowercased()
            let looksLikeClaudeFooter = candLower.contains("esc to close")
                || candLower.contains("esc to cancel")
                || candLower.contains("esc to go back")
                || candLower.contains("←/→ to switch")
                || candLower.contains("↑/↓ to navigate")
                || candLower.contains("↓ to navigate")
                || candLower.contains("enter to save")
                || candLower.contains("enter to select")
                || candLower.contains("enter to view")
            if looksLikeClaudeFooter {
                footerLine = candidate
                bodySlice = Array(bodySlice[..<lastRawIdx])
            }
        }

        let bodyNonEmpty = bodySlice.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let firstNonEmpty = bodyNonEmpty.first else { return nil }
        let firstLower = firstNonEmpty.lowercased()

        // 1. Settings (Status / Config / Usage / Stats)
        if firstNonEmpty.hasPrefix("Settings")
            && (firstNonEmpty.contains("Status") || firstNonEmpty.contains("Config") || firstNonEmpty.contains("Usage") || firstNonEmpty.contains("Stats")) {
            let parsed = parseClaudeSettingsModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, parsed)
        }

        // 2. Permissions (Recently blocked / Allow / Ask / Deny / Auto mode / Workspace)
        if firstNonEmpty.hasPrefix("Permissions")
            && (firstNonEmpty.contains("Allow") || firstNonEmpty.contains("Deny") || firstNonEmpty.contains("Recently blocked")) {
            let panel = parseClaudePermissionsModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, .interactive(panel))
        }

        // 3. MCP servers list
        if firstLower == "mcp servers" {
            let panel = parseClaudeMCPListModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, .interactive(panel))
        }

        // 4. MCP server detail (`<name>` + second line `MCP server`)
        if bodyNonEmpty.count >= 2 && bodyNonEmpty[1].lowercased() == "mcp server" {
            let panel = parseClaudeMCPDetailModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, .interactive(panel))
        }

        // 5. Select model
        if firstLower == "select model" {
            let panel = parseClaudeModelModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, .interactive(panel))
        }

        // 6. Help (`Help  General   Commands   Custom commands`)
        if firstNonEmpty.hasPrefix("Help") && (firstNonEmpty.contains("General") || firstNonEmpty.contains("Commands")) {
            let panel = parseClaudeHelpModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, .interactive(panel))
        }

        // 7. Memory
        if firstLower == "memory" {
            let panel = parseClaudeMemoryModal(lines: bodySlice, footerLine: footerLine)
            return (topRuleIndex, .interactive(panel))
        }

        // Fallback: any other cursor list, then a plain viewer
        if let titleRow = bodySlice.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           let list = ClaudeDialogParser.cursorList(
               title: firstNonEmpty, content: Array(bodySlice[(titleRow + 1)...]), footer: footerLine ?? "esc to close"
           ) {
            return (topRuleIndex, .interactive(list))
        }
        if firstNonEmpty.hasPrefix("╭") {
            let page = bodySlice.map { row in
                let inner = row.trimmingCharacters(in: .whitespaces)
                return inner.hasPrefix("│") ? inner.trimmingCharacters(in: CharacterSet(charactersIn: "│ ")) : ""
            }
            let isLetter = page.first { !$0.isEmpty }?.hasPrefix("✉") == true
            let panel = parseAgyGenericViewerModal(
                title: isLetter ? "Letter" : "Claude Code", lines: page.filter { $0 != "✉" }, footerLine: footerLine ?? "esc to close"
            )
            return (topRuleIndex, .interactive(panel))
        }
        let fallback = parseAgyGenericViewerModal(title: firstNonEmpty, lines: bodySlice, footerLine: footerLine ?? "Esc to close")
        return (topRuleIndex, .interactive(fallback))
    }

    private static func parseClaudeSettingsModal(lines: [String], footerLine: String?) -> ParsedModal {
        let nonEmpty = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let bodyOnly = Array(nonEmpty.dropFirst())

        let isConfig = bodyOnly.contains(where: {
            $0.contains("Search settings")
                || ($0.hasPrefix("│") && $0.contains("⌕"))
                || $0.hasPrefix("❯ ")
        })
        if isConfig {
            return .interactive(parseClaudeConfigModal(lines: lines, footerLine: footerLine))
        }

        let isUsage = bodyOnly.contains(where: {
            $0 == "Current session"
                || $0.hasPrefix("Estimated cost:")
                || parseClaudeUsagePercentBar($0) != nil
        })
        if isUsage {
            return .metric(parseClaudeUsageModal(lines: lines, footerLine: footerLine))
        }

        let isStats = bodyOnly.contains(where: {
            $0.hasPrefix("Favorite model:")
                || $0.hasPrefix("Active days:")
                || ($0.hasPrefix("Sessions:") && $0.contains("Longest session:"))
        })
        if isStats {
            return .metric(parseClaudeStatsModal(lines: lines, footerLine: footerLine))
        }

        return .metric(parseClaudeStatusModal(lines: lines, footerLine: footerLine))
    }

    private static func isBareBarBlockLine(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        var hasBlock = false
        for ch in trimmed {
            if "█▉▊▋▌▍▎▏▓▒░".contains(ch) {
                hasBlock = true
            } else if ch != " " {
                return false
            }
        }
        return hasBlock
    }

    /// Current layout, one paragraph per limit: "Current session · 2x · Resets 2:20pm (Asia/Shanghai)", a bar, and
    /// "6% used · 11m of 5h". Returns the rows that are left for the older layout.
    private static func extractClaudeUsageLimits(_ lines: [String]) -> (bars: [ReaderMetricBar], rest: [String]) {
        var bars: [ReaderMetricBar] = []
        var rest: [String] = []
        for paragraph in lines.split(whereSeparator: { $0.allSatisfy(\.isWhitespace) }) {
            let rows = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }
            defer { rest.append("") }
            guard rows.count >= 2, rows[0].contains(" · "),
                  let used = rows.lastIndex(where: { $0.range(of: #"^\d+(?:\.\d+)?% used\b"#, options: .regularExpression) != nil }),
                  let percent = Double(rows[used].prefix { $0.isNumber || $0 == "." }) else {
                rest += paragraph
                continue
            }
            var parts: [String] = []
            for row in rows[..<used] where !row.allSatisfy({ "█▉▊▋▌▍▎▏▓▒░┃│ ".contains($0) }) {
                if let last = parts.last, !row.hasPrefix("Up to") {
                    parts[parts.count - 1] = joinReflowed(last, row)
                } else {
                    parts.append(row)
                }
            }
            let title = parts.joined(separator: " · ").components(separatedBy: " · ")
            let usage = rows[used].components(separatedBy: " · ")
            let detail = Array(usage.dropFirst()) + title.dropFirst()
            bars.append(ReaderMetricBar(
                id: "limit-\(bars.count)", label: title[0], percent: percent, valueText: usage[0],
                detail: detail.isEmpty ? nil : detail.joined(separator: " · ")
            ))
        }
        return (bars, rest)
    }

    private static func parseClaudeUsageModal(lines rawLines: [String], footerLine: String?) -> ReaderMetricPanel {
        var contributors: [ReaderKeyValue] = []
        // Braille artwork above the limits, and the "↓" scroll hint at the right edge, carry no information here.
        let cleaned = rawLines
            .filter { !$0.unicodeScalars.contains { (0x2800...0x28FF).contains($0.value) } }
            .map { $0.replacingOccurrences(of: #"\s{3,}[↓↑]\s*$"#, with: "", options: .regularExpression) }
        let (limits, lines) = extractClaudeUsageLimits(cleaned)
        var bars = limits
        var sessionKVs: [ReaderKeyValue] = []
        var footnoteParagraphs: [String] = []
        var currentFootnote = ""
        var inSessionSection = false
        var skippedHeader = false

        func flushFootnote() {
            if !currentFootnote.isEmpty {
                footnoteParagraphs.append(currentFootnote)
                currentFootnote = ""
            }
        }

        var idx = 0
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushFootnote()
                idx += 1
                continue
            }
            if !skippedHeader && trimmed.hasPrefix("Settings") {
                skippedHeader = true
                idx += 1
                continue
            }

            // "50%  Start fresh when you switch tasks · run /clear" and "Explore      7%"
            if let row = trimmed.range(of: #"^\d+%\s{2,}"#, options: .regularExpression) {
                flushFootnote()
                var text = String(trimmed[row.upperBound...])
                let column = leadingSpaces(lines[idx]) + 3
                idx += 1
                while idx < lines.count, leadingSpaces(lines[idx]) > column, !lines[idx].allSatisfy(\.isWhitespace) {
                    text = joinReflowed(text, lines[idx].trimmingCharacters(in: .whitespaces))
                    idx += 1
                }
                contributors.append(ReaderKeyValue(
                    id: "share-\(contributors.count)", key: trimmed[row].trimmingCharacters(in: .whitespaces), value: text, status: nil
                ))
                continue
            }
            if trimmed.hasSuffix("% of usage") {
                idx += 1
                continue
            }
            if let share = trimmed.range(of: #"\s{2,}\d+%$"#, options: .regularExpression) {
                flushFootnote()
                contributors.append(ReaderKeyValue(
                    id: "share-\(contributors.count)", key: String(trimmed[..<share.lowerBound]),
                    value: trimmed[share].trimmingCharacters(in: .whitespaces), status: nil
                ))
                idx += 1
                continue
            }

            if trimmed == "Session" {
                flushFootnote()
                inSessionSection = true
                idx += 1
                continue
            }

            // Progress bar trio: label (`Current session` / `Current week (all models)`),
            // followed by either `<bar> N% used` on the next line OR (in narrow terminals)
            // a bare bar-block / blank line and then `N% used`, plus optional wrapped `Resets ...` detail.
            if !isBareBarBlockLine(trimmed) && parseClaudeUsagePercentBar(trimmed) == nil {
                var probe = idx + 1
                var skipped = 0
                while probe < lines.count && skipped < 2 {
                    let pt = lines[probe].trimmingCharacters(in: .whitespaces)
                    if pt.isEmpty || isBareBarBlockLine(pt) {
                        probe += 1
                        skipped += 1
                    } else {
                        break
                    }
                }
                if probe < lines.count,
                   let barParsed = parseClaudeUsagePercentBar(lines[probe].trimmingCharacters(in: .whitespaces)) {
                    flushFootnote()
                    inSessionSection = false
                    var detail: String?
                    var nextIdx = probe + 1
                    if nextIdx < lines.count {
                        let detailTrimmed = lines[nextIdx].trimmingCharacters(in: .whitespaces)
                        if detailTrimmed.hasPrefix("Resets ") {
                            var detailText = detailTrimmed
                            nextIdx += 1
                            // Absorb narrow-pane wrapped timezone continuation (e.g. `(Asia/Shanghai)`)
                            if nextIdx < lines.count {
                                let cont = lines[nextIdx].trimmingCharacters(in: .whitespaces)
                                if !cont.isEmpty
                                    && !cont.hasPrefix("Current ")
                                    && !cont.hasPrefix("What's ")
                                    && !cont.hasPrefix("Usage ")
                                    && cont != "Session"
                                    && extractClaudeColonKV(cont) == nil
                                    && parseClaudeUsagePercentBar(cont) == nil
                                    && !isBareBarBlockLine(cont)
                                    && (cont.hasPrefix("(") || cont.hasSuffix(")")) {
                                    detailText = joinReflowed(detailText, cont)
                                    nextIdx += 1
                                }
                            }
                            detail = detailText
                        }
                    }
                    let barID = trimmed.lowercased().replacingOccurrences(of: " ", with: "-") + "-\(bars.count)"
                    bars.append(ReaderMetricBar(
                        id: barID,
                        label: trimmed,
                        percent: barParsed.percent,
                        valueText: barParsed.valueText,
                        detail: detail
                    ))
                    idx = nextIdx
                    continue
                }
            }

            // Skip any orphaned bare bar glyph line
            if isBareBarBlockLine(trimmed) {
                idx += 1
                continue
            }

            if trimmed == "Usage by model:" {
                flushFootnote()
                inSessionSection = true
                idx += 1
                continue
            }

            if let (key, val) = extractClaudeColonKV(trimmed) {
                flushFootnote()
                inSessionSection = true
                sessionKVs.append(ReaderKeyValue(
                    id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(sessionKVs.count)",
                    key: key,
                    value: val,
                    status: nil
                ))
                idx += 1
                continue
            }

            // Skip sub-headings of explanatory notes; keep concise note lines for footnote.
            let lower = trimmed.lowercased()
            if lower == "usage credits"
                || lower == "what's contributing to your usage?"
                || lower.hasPrefix("approximate ·")
                || lower.hasPrefix("last 24h ·")
                || lower.hasPrefix("last 7d ·") {
                flushFootnote()
                inSessionSection = false
                idx += 1
                continue
            }

            // Reflow narrow-pane wrapped KV values inside `Session` (e.g. `0 lines added, 0 lines` + `removed`).
            if inSessionSection, let last = sessionKVs.last {
                sessionKVs[sessionKVs.count - 1] = ReaderKeyValue(
                    id: last.id,
                    key: last.key,
                    value: joinReflowed(last.value, trimmed),
                    status: last.status
                )
                idx += 1
                continue
            }

            currentFootnote = currentFootnote.isEmpty ? trimmed : joinReflowed(currentFootnote, trimmed)
            idx += 1
        }
        flushFootnote()

        var sections: [ReaderMetricSection] = []
        if !bars.isEmpty {
            sections.append(ReaderMetricSection(
                id: "usage",
                title: "USAGE",
                subtitle: nil,
                bars: bars,
                keyValues: []
            ))
        }
        if !contributors.isEmpty {
            sections.append(ReaderMetricSection(
                id: "contributors", title: "LAST 24H", subtitle: nil, bars: [], keyValues: contributors
            ))
        }
        if !sessionKVs.isEmpty {
            sections.append(ReaderMetricSection(
                id: "session",
                title: "SESSION",
                subtitle: nil,
                bars: [],
                keyValues: sessionKVs
            ))
        }

        var modalActions: [ReaderInteractiveAction] = [
            ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
            ReaderInteractiveAction(id: "right", label: "→ TAB", keyName: "right", isPrimary: false),
        ]
        let footerLower = (footerLine ?? "").lowercased()
        if footerLower.contains("d to show day") || footerLower.contains("day") {
            modalActions.append(ReaderInteractiveAction(id: "day", label: "DAY", keyName: "d", isPrimary: false))
        }
        if footerLower.contains("w to show week") || footerLower.contains("week") {
            modalActions.append(ReaderInteractiveAction(id: "week", label: "WEEK", keyName: "w", isPrimary: false))
        }
        modalActions.append(ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true))

        let footnote = footnoteParagraphs.isEmpty ? nil : footnoteParagraphs.joined(separator: " · ")
        return ReaderMetricPanel(
            title: "Settings",
            subtitle: "Usage",
            tabs: ["Status", "Config", "[Usage]", "Stats"],
            sections: sections,
            footnote: footnote,
            modalActions: modalActions
        )
    }

    private static func parseClaudeStatusModal(lines: [String], footerLine: String?) -> ReaderMetricPanel {
        var groups: [[ReaderKeyValue]] = [[]]
        var skippedHeader = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !(groups.last?.isEmpty ?? true) {
                    groups.append([])
                }
                continue
            }
            if !skippedHeader && trimmed.hasPrefix("Settings") {
                skippedHeader = true
                continue
            }
            if let (key, val) = extractClaudeColonKV(trimmed) {
                let kLower = key.lowercased()
                let vLower = val.lowercased()
                let status: ReaderSubagentStatus?
                if kLower == "mcp servers" {
                    status = vLower.contains("need auth") || vLower.contains("error") ? .blocked : .completed
                } else if kLower == "auto mode server" && vLower.hasPrefix("enabled") {
                    status = .completed
                } else {
                    status = nil
                }
                let kv = ReaderKeyValue(
                    id: "\(kLower.replacingOccurrences(of: " ", with: "-"))-\(groups[groups.count - 1].count)",
                    key: key,
                    value: val,
                    status: status
                )
                groups[groups.count - 1].append(kv)
            }
        }

        let nonEmptyGroups = groups.filter { !$0.isEmpty }
        let titles = ["SESSION", "RUNTIME"]
        let sections: [ReaderMetricSection] = nonEmptyGroups.enumerated().map { idx, kvs in
            let secTitle = idx < titles.count ? titles[idx] : "INFO \(idx + 1)"
            return ReaderMetricSection(
                id: secTitle.lowercased().replacingOccurrences(of: " ", with: "-"),
                title: secTitle,
                subtitle: nil,
                bars: [],
                keyValues: kvs
            )
        }

        return ReaderMetricPanel(
            title: "Settings",
            subtitle: "Status",
            tabs: ["[Status]", "Config", "Usage", "Stats"],
            sections: sections,
            footnote: nil,
            modalActions: [
                ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "→ TAB", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ]
        )
    }

    private static func isClaudeStatsHeatmapLine(_ trimmed: String) -> Bool {
        if trimmed.contains("····") || trimmed.contains("···") {
            return true
        }
        if trimmed.hasPrefix("Less ") && trimmed.hasSuffix(" More") && (trimmed.contains("░") || trimmed.contains("▒")) {
            return true
        }
        // Month header row (`Nov Dec Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov`)
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        let months: Set<String> = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        if tokens.count >= 6 && tokens.allSatisfy({ months.contains($0) }) {
            return true
        }
        return false
    }

    private static func parseClaudeStatsModal(lines: [String], footerLine: String?) -> ReaderMetricPanel {
        var kvs: [ReaderKeyValue] = []
        var periodSubtitle: String?
        var footnoteLines: [String] = []
        var skippedHeader = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if !skippedHeader && trimmed.hasPrefix("Settings") {
                skippedHeader = true
                continue
            }
            if isClaudeStatsHeatmapLine(trimmed) { continue }
            if trimmed == "Overview   Models" || (trimmed.hasPrefix("Overview") && trimmed.hasSuffix("Models")) {
                continue
            }
            if trimmed.hasPrefix("All time ·") || trimmed.contains("Last 7 days ·") {
                periodSubtitle = trimmed
                continue
            }

            // Token breakdown summary row (`Input 357.2k · Output 7.6m · Cache read 1.1b · Cache write 20.8m`)
            if trimmed.hasPrefix("Input ") && trimmed.contains("Output ") {
                kvs.append(ReaderKeyValue(
                    id: "tokens-summary-\(kvs.count)",
                    key: "Tokens",
                    value: trimmed,
                    status: nil
                ))
                continue
            }

            // Two-column KV rows (`Favorite model: Opus 5.5        Total tokens: 1.2b`)
            let cols = splitMultiColumns(trimmed)
            var matchedAnyKV = false
            for col in cols {
                if let (key, val) = extractClaudeColonKV(col) {
                    kvs.append(ReaderKeyValue(
                        id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(kvs.count)",
                        key: key,
                        value: val,
                        status: nil
                    ))
                    matchedAnyKV = true
                }
            }
            if matchedAnyKV { continue }

            footnoteLines.append(trimmed)
        }

        let sections: [ReaderMetricSection] = kvs.isEmpty ? [] : [
            ReaderMetricSection(
                id: "stats",
                title: "OVERVIEW",
                subtitle: periodSubtitle,
                bars: [],
                keyValues: kvs
            ),
        ]

        return ReaderMetricPanel(
            title: "Settings",
            subtitle: "Stats",
            tabs: ["Status", "Config", "Usage", "[Stats]"],
            sections: sections,
            footnote: footnoteLines.isEmpty ? nil : footnoteLines.joined(separator: " · "),
            modalActions: [
                ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "→ TAB", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ]
        )
    }

    private static func parseClaudeConfigModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        var searchQuery: String?
        var options: [ReaderInteractiveOption] = []
        var overflowNote: String?
        var skippedHeader = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if !skippedHeader && trimmed.hasPrefix("Settings") {
                skippedHeader = true
                continue
            }
            if isClaudeSearchBoxBorder(trimmed) { continue }
            if let q = extractClaudeSearchBoxQuery(trimmed) {
                searchQuery = q
                continue
            }
            if isClaudeListOverflowHint(trimmed) {
                overflowNote = trimmed
                continue
            }

            var working = trimmed
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }

            if let (label, value) = splitTwoColumns(working) {
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "\(label.lowercased())-\(optIdx)",
                    index: optIdx,
                    label: label,
                    detail: nil,
                    badge: value,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            } else if !isSelected, let last = options.last, last.detail == nil {
                // Inline note underneath an option (e.g. `Thinking can't be turned off for Opus 5.5`)
                options[options.count - 1] = ReaderInteractiveOption(
                    id: last.id,
                    index: last.index,
                    label: last.label,
                    detail: working,
                    badge: last.badge,
                    status: last.status,
                    isSelected: last.isSelected,
                    shortcutKey: last.shortcutKey
                )
            } else if !working.isEmpty {
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "\(working.lowercased())-\(optIdx)",
                    index: optIdx,
                    label: working,
                    detail: nil,
                    badge: nil,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            }
        }

        let hintParts = [overflowNote, footerLine].compactMap { $0 }.filter { !$0.isEmpty }
        return ReaderInteractivePanel(
            kind: .settings,
            title: "Settings",
            subtitle: "Config",
            searchQuery: searchQuery,
            tabs: ["Status", "[Config]", "Usage", "Stats"],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: hintParts.isEmpty ? nil : hintParts.joined(separator: " · "),
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "toggle", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "→ TAB", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseClaudePermissionsModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        var rawTabs = ["Recently blocked", "Allow", "Ask", "Deny", "Auto mode", "Workspace"]
        var subtitle: String?
        var searchQuery: String?
        var options: [ReaderInteractiveOption] = []
        var overflowNote: String?
        var skippedHeader = false
        var sawSearchOrOptions = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if !skippedHeader && trimmed.hasPrefix("Permissions") {
                skippedHeader = true
                let cols = splitMultiColumns(trimmed)
                if cols.count > 1 {
                    rawTabs = Array(cols.dropFirst())
                }
                continue
            }
            if isClaudeSearchBoxBorder(trimmed) {
                sawSearchOrOptions = true
                continue
            }
            if let q = extractClaudeSearchBoxQuery(trimmed) {
                sawSearchOrOptions = true
                searchQuery = q
                continue
            }
            if isClaudeListOverflowHint(trimmed) {
                overflowNote = trimmed
                continue
            }

            if !sawSearchOrOptions && !trimmed.hasPrefix("❯ ") && subtitle == nil {
                subtitle = trimmed
                continue
            }

            sawSearchOrOptions = true
            var working = trimmed
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if !working.isEmpty {
                let optIdx = options.count
                let (label, detail): (String, String?)
                if let (col1, col2) = splitTwoColumns(working) {
                    label = col1
                    detail = col2
                } else {
                    label = working
                    detail = nil
                }
                options.append(ReaderInteractiveOption(
                    id: "perm-\(optIdx)",
                    index: optIdx,
                    label: label,
                    detail: detail,
                    badge: nil,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            }
        }

        // Infer active tab from description text.
        let descLower = (subtitle ?? "").lowercased()
        let activeTabName: String? = {
            if descLower.contains("won't ask") || descLower.contains("will not ask") {
                return "Allow"
            }
            if descLower.contains("blocked") {
                return "Recently blocked"
            }
            if descLower.contains("deny") || descLower.contains("never allow") || descLower.contains("denied") {
                return "Deny"
            }
            if descLower.contains("always ask") || descLower.contains("ask before") || descLower.contains("will ask") {
                return "Ask"
            }
            if descLower.contains("auto mode") {
                return "Auto mode"
            }
            if descLower.contains("workspace") || descLower.contains("directories") {
                return "Workspace"
            }
            return nil
        }()

        let tabs: [String] = rawTabs.map { tab in
            if let active = activeTabName, tab.lowercased() == active.lowercased() {
                return "[\(tab)]"
            }
            return tab
        }

        let hintParts = [overflowNote, footerLine].compactMap { $0 }.filter { !$0.isEmpty }
        return ReaderInteractivePanel(
            kind: .picker,
            title: "Permissions",
            subtitle: subtitle,
            searchQuery: searchQuery,
            tabs: tabs,
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: hintParts.isEmpty ? nil : hintParts.joined(separator: " · "),
            actions: [
                ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "→ TAB", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseClaudeMCPListModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        var subtitle: String?
        var currentGroup: String?
        var options: [ReaderInteractiveOption] = []
        var bodyLines: [String] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.lowercased() == "mcp servers" { continue }

            if subtitle == nil && trimmed.range(of: #"^\d+\s+servers?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                subtitle = trimmed
                continue
            }

            if trimmed.hasPrefix("Learn more:") {
                bodyLines.append(trimmed)
                continue
            }

            var working = trimmed
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }

            if let first = working.first, "✔✓⚠✗✘○●⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏".contains(first) {
                let status: ReaderSubagentStatus
                if first == "✔" || first == "✓" {
                    status = .completed
                } else if first == "⚠" {
                    status = .blocked
                } else if first == "✗" || first == "✘" {
                    status = .failed
                } else if first == "○" {
                    status = .queued
                } else {
                    status = .running
                }

                let afterGlyph = String(working.dropFirst()).trimmingCharacters(in: .whitespaces)
                let label: String
                let badge: String?
                if let (left, right) = splitTwoColumns(afterGlyph) {
                    label = left
                    badge = right
                } else {
                    label = afterGlyph
                    badge = nil
                }

                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "\(label.lowercased())-\(optIdx)",
                    index: optIdx,
                    label: label,
                    detail: currentGroup,
                    badge: badge,
                    status: status,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            } else if !isSelected {
                // Group header (e.g. `User MCPs (/Users/.../.claude.json)`, `claude.ai`, `Built-in MCPs (always available)`)
                if let parenIdx = trimmed.firstIndex(of: "(") {
                    let cleanGroup = String(trimmed[..<parenIdx]).trimmingCharacters(in: .whitespaces)
                    currentGroup = cleanGroup.isEmpty ? trimmed : cleanGroup
                } else {
                    currentGroup = trimmed
                }
            }
        }

        return ReaderInteractivePanel(
            kind: .mcpList,
            title: "MCP Servers",
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "view", label: "VIEW", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseClaudeMCPDetailModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        let nonEmpty = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let title = nonEmpty.first ?? "MCP Server"
        let subtitle = nonEmpty.count > 1 ? nonEmpty[1] : "MCP server"

        var metadata: [ReaderKeyValue] = []
        var options: [ReaderInteractiveOption] = []
        var seenHeaderCount = 0

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if seenHeaderCount < 2 {
                seenHeaderCount += 1
                continue
            }

            if options.isEmpty, let (key, rawVal) = extractClaudeColonKV(trimmed) {
                var val = rawVal
                var status: ReaderSubagentStatus?
                if key.lowercased() == "status" {
                    if val.hasPrefix("✔") || val.hasPrefix("✓") {
                        status = .completed
                        val = String(val.dropFirst()).trimmingCharacters(in: .whitespaces)
                    } else if val.hasPrefix("⚠") {
                        status = .blocked
                        val = String(val.dropFirst()).trimmingCharacters(in: .whitespaces)
                    } else if val.hasPrefix("✗") || val.hasPrefix("✘") {
                        status = .failed
                        val = String(val.dropFirst()).trimmingCharacters(in: .whitespaces)
                    }
                }
                metadata.append(ReaderKeyValue(
                    id: "\(key.lowercased().replacingOccurrences(of: " ", with: "-"))-\(metadata.count)",
                    key: key,
                    value: val,
                    status: status
                ))
                continue
            }

            var working = trimmed
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if !working.isEmpty {
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "mcp-action-\(optIdx)",
                    index: optIdx,
                    label: working,
                    detail: nil,
                    badge: nil,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            }
        }

        return ReaderInteractivePanel(
            kind: .mcpList,
            title: title,
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: metadata,
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "back", label: "BACK", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseClaudeModelModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        var subtitle: String?
        var options: [ReaderInteractiveOption] = []
        var slider: ReaderSliderControl?

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.lowercased() == "select model" { continue }

            // Effort slider (`◐ Medium effort (default) ←/→ to adjust`)
            let lower = trimmed.lowercased()
            if (trimmed.hasPrefix("◐") || trimmed.hasPrefix("◑") || trimmed.hasPrefix("○") || trimmed.hasPrefix("●"))
                && lower.contains("effort") {
                let steps = ["Low", "Medium", "High", "XHigh", "Max"]
                let selectedIndex: Int = {
                    if lower.contains("low effort") { return 0 }
                    if lower.contains("xhigh effort") { return 3 }
                    if lower.contains("high effort") { return 2 }
                    if lower.contains("max effort") { return 4 }
                    return 1
                }()
                let desc = lower.contains("(default)") ? "(default) · ←/→ to adjust" : "←/→ to adjust"
                slider = ReaderSliderControl(
                    label: "Effort",
                    steps: steps,
                    selectedIndex: selectedIndex,
                    description: desc
                )
                continue
            }

            // Numbered model option (`❯ 2.  Opus 5.5 ✔   For complex work...`)
            if let parsed = parseNumberedOptionLine(trimmed) {
                var left: String
                let detail: String?
                if let (col1, col2) = splitTwoColumns(parsed.body) {
                    left = col1
                    detail = col2
                } else {
                    left = parsed.body
                    detail = nil
                }

                var badge: String?
                if left.contains("✔") || left.contains("✓") {
                    badge = "(current)"
                    left = left
                        .replacingOccurrences(of: "✔", with: "")
                        .replacingOccurrences(of: "✓", with: "")
                        .trimmingCharacters(in: .whitespaces)
                }

                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "model-\(parsed.number)-\(optIdx)",
                    index: optIdx,
                    label: left,
                    detail: detail,
                    badge: badge,
                    status: nil,
                    isSelected: parsed.isSelected,
                    shortcutKey: parsed.number
                ))
                continue
            }

            // Expandable row (`▸   More models`)
            var working = trimmed
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if working.hasPrefix("▸") || working.hasPrefix("▾") {
                let normalized = working.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "model-more-\(optIdx)",
                    index: optIdx,
                    label: normalized,
                    detail: nil,
                    badge: nil,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
                continue
            }

            if options.isEmpty && subtitle == nil {
                subtitle = trimmed
            }
        }

        return ReaderInteractivePanel(
            kind: .picker,
            title: "Select model",
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: slider,
            bodyLines: [],
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "session", label: "SESSION", keyName: "s", isPrimary: false),
                ReaderInteractiveAction(id: "save", label: "SAVE", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "cancel", label: "CANCEL", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func parseClaudeHelpModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        var rawTabs = ["General", "Commands", "Custom commands"]
        var contentLines: [String] = []
        var skippedHeader = false

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if !skippedHeader && trimmed.hasPrefix("Help") {
                skippedHeader = true
                let cols = splitMultiColumns(trimmed)
                if cols.count > 1 {
                    rawTabs = Array(cols.dropFirst())
                }
                continue
            }
            if trimmed.isEmpty { continue }
            if extractClaudeSearchBoxQuery(trimmed) != nil { continue }
            contentLines.append(raw.replacingOccurrences(of: "❯", with: " "))
        }

        let joinedLower = contentLines.joined(separator: "\n").lowercased()
        let activeTabName: String = {
            if joinedLower.contains("shortcuts") || joinedLower.contains("claude understands your codebase") {
                return "General"
            }
            if joinedLower.contains("custom commands") {
                return "Custom commands"
            }
            if contentLines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("/") }) {
                return "Commands"
            }
            return rawTabs.first ?? "General"
        }()

        let tabs = rawTabs.map { tab in
            tab.lowercased() == activeTabName.lowercased() ? "[\(tab)]" : tab
        }

        return ReaderInteractivePanel(
            kind: .viewer,
            title: "Help",
            subtitle: nil,
            searchQuery: nil,
            tabs: tabs,
            metadata: [],
            commandPreview: nil,
            options: [],
            slider: nil,
            bodyLines: dedent(contentLines),
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "left", label: "← TAB", keyName: "left", isPrimary: false),
                ReaderInteractiveAction(id: "right", label: "→ TAB", keyName: "right", isPrimary: false),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: true),
            ],
            hasCursorNavigation: false
        )
    }

    private static func parseClaudeMemoryModal(lines: [String], footerLine: String?) -> ReaderInteractivePanel {
        var options: [ReaderInteractiveOption] = []
        var bodyLines: [String] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.lowercased() == "memory" { continue }

            if trimmed.hasPrefix("Learn more:") {
                bodyLines.append(trimmed)
                continue
            }

            var working = trimmed
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                // Auto-memory keeps a dimmed marker of its own; the cursor is always the lowest one.
                options = options.map {
                    ReaderInteractiveOption(
                        id: $0.id, index: $0.index, label: $0.label, detail: $0.detail, badge: $0.badge,
                        status: $0.status, isSelected: false, shortcutKey: $0.shortcutKey
                    )
                }
            } else if working.hasPrefix("for "), let last = options.popLast() {
                options.append(ReaderInteractiveOption(
                    id: last.id, index: last.index, label: last.label, detail: working, badge: last.badge,
                    status: last.status, isSelected: last.isSelected, shortcutKey: last.shortcutKey
                ))
                continue
            }

            var label: String
            var detail: String?
            var badge: String?
            if let (left, right) = splitTwoColumns(working) {
                label = left
                let rightLower = right.lowercased()
                if rightLower == "on" || rightLower == "off" || rightLower == "enabled" || rightLower == "disabled" || right.hasPrefix("@-") {
                    badge = right
                } else {
                    detail = right
                }
            } else {
                label = working
            }

            if label.hasPrefix("L ") {
                label = "↳ " + String(label.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }

            if !label.isEmpty {
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "memory-\(optIdx)",
                    index: optIdx,
                    label: label,
                    detail: detail,
                    badge: badge,
                    status: nil,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            }
        }

        return ReaderInteractivePanel(
            kind: .settings,
            title: "Memory",
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: footerLine,
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "close", label: "CLOSE", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
    }

    private static func extractClaudeApprovalModal(
        lines: [String],
        footerIndex: Int,
        footerLower: String,
        footerLine: String
    ) -> (startIndex: Int, panel: ReaderInteractivePanel, change: ReaderFileChange?)? {
        let isExplicitClaudeApprovalFooter = footerLower.contains("esc to cancel") && footerLower.contains("tab to amend")

        // Also allow matching when `Do you want to proceed?` + `❯ 1. Yes` sit near the bottom even if footer varies.
        var hasProceedQuestion = false
        var hasClaudeSelectedNumbered = false
        let probeStart = max(0, footerIndex - 12)
        for k in probeStart...footerIndex {
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if t.lowercased() == "do you want to proceed?" {
                hasProceedQuestion = true
            }
            if t.hasPrefix("❯ ") && parseNumberedOptionLine(t) != nil {
                hasClaudeSelectedNumbered = true
            }
        }

        guard isExplicitClaudeApprovalFooter || (hasProceedQuestion && hasClaudeSelectedNumbered) else {
            return nil
        }

        // Locate the preceding full-width `───` divider anchoring this approval modal.
        var dividerIdx: Int?
        let scanMin = max(0, footerIndex - 40)
        for k in stride(from: footerIndex - 1, through: scanMin, by: -1) {
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if isDividerLine(t) {
                dividerIdx = k
                break
            }
        }
        guard let startIdx = dividerIdx, startIdx + 1 < footerIndex else { return nil }

        let endExclusive = isExplicitClaudeApprovalFooter ? footerIndex : (footerIndex + 1)
        let slice = Array(lines[(startIdx + 1)..<endExclusive])

        var title = "Bash command"
        var subtitle: String?
        var metadata: [ReaderKeyValue] = []
        var commandLines: [String] = []
        var options: [ReaderInteractiveOption] = []
        var bodyLines: [String] = []

        var foundTitle = false
        var dashedRuleCount = 0

        for raw in slice {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if isClaudeDashedRule(trimmed) {
                dashedRuleCount += 1
                continue
            }
            if dashedRuleCount == 1 {
                commandLines.append(raw)
                continue
            }
            if trimmed.isEmpty { continue }

            // Skip transient approval tip line.
            if trimmed.lowercased().hasPrefix("tip:") {
                continue
            }

            if let parsed = parseNumberedOptionLine(trimmed) {
                let label: String
                let detail: String?
                if let sep = parsed.body.range(of: " · ") {
                    label = String(parsed.body[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let rest = String(parsed.body[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
                    detail = rest.isEmpty ? nil : rest
                } else {
                    label = parsed.body
                    detail = nil
                }
                let optIdx = options.count
                options.append(ReaderInteractiveOption(
                    id: "claude-approval-\(parsed.number)-\(optIdx)",
                    index: optIdx,
                    label: label,
                    detail: detail,
                    badge: parsed.number,
                    status: nil,
                    isSelected: parsed.isSelected,
                    shortcutKey: parsed.number
                ))
                continue
            }

            // Narrow panes wrap long options.
            if let last = options.last, leadingSpaces(raw) >= 4 {
                options[options.count - 1] = ReaderInteractiveOption(
                    id: last.id, index: last.index,
                    label: last.detail == nil ? joinReflowed(last.label, trimmed) : last.label,
                    detail: last.detail.map { joinReflowed($0, trimmed) },
                    badge: last.badge, status: last.status, isSelected: last.isSelected, shortcutKey: last.shortcutKey
                )
                continue
            }

            if dashedRuleCount == 0 {
                if !foundTitle {
                    title = trimmed
                    foundTitle = true
                } else if subtitle == nil {
                    subtitle = trimmed
                }
            } else {
                // After second dashed rule (`This command requires approval`, `Do you want to proceed?`)
                if trimmed.lowercased().hasPrefix("do you want to ") {
                    bodyLines.append(trimmed)
                } else if metadata.isEmpty {
                    metadata.append(ReaderKeyValue(
                        id: "reason",
                        key: "Reason",
                        value: trimmed,
                        status: .blocked
                    ))
                } else {
                    bodyLines.append(trimmed)
                }
            }
        }

        guard !options.isEmpty else { return nil }

        let change = ClaudeTranscriptParser.pendingChange(title: title, path: subtitle, rows: commandLines)
        let commandPreview: String? = {
            guard change == nil else { return nil }
            let cleaned = dedent(commandLines)
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return cleaned.hasPrefix("$ ") ? cleaned : "$ \(cleaned)"
        }()

        let panel = ReaderInteractivePanel(
            kind: .approval,
            title: title,
            subtitle: subtitle,
            searchQuery: nil,
            tabs: [],
            metadata: metadata,
            commandPreview: commandPreview,
            options: options,
            slider: nil,
            bodyLines: bodyLines,
            footerHint: isExplicitClaudeApprovalFooter ? footerLine : nil,
            actions: [
                ReaderInteractiveAction(id: "allow", label: "ALLOW", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "amend", label: "AMEND", keyName: "tab", isPrimary: false),
                ReaderInteractiveAction(id: "cancel", label: "CANCEL", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
        return (startIdx, panel, change)
    }

    private static func extractClaudeSlashMenuModal(lines: [String]) -> (startIndex: Int, panel: ReaderInteractivePanel)? {
        var idx = lines.count - 1
        while idx >= 0 {
            let t = lines[idx].trimmingCharacters(in: .whitespaces)
            let lower = t.lowercased()
            let isModeBar = (t.hasPrefix("⏵⏵") || t.hasPrefix("⏸"))
                && (lower.contains("mode on") || lower.contains("shift+tab to cycle"))
            if t.isEmpty || isModeBar || footerNoiseMarkers.contains(where: { lower.contains($0) }) {
                idx -= 1
            } else {
                break
            }
        }
        guard idx >= 3 else { return nil }

        // Expect bottom composer box: `───` / `❯ /<query>` / `───`
        guard isDividerLine(lines[idx].trimmingCharacters(in: .whitespaces)) else { return nil }
        let promptTrimmed = lines[idx - 1].trimmingCharacters(in: .whitespaces)
        guard promptTrimmed.hasPrefix("❯ /") else { return nil }
        let query = String(promptTrimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !query.contains(" ") else { return nil }
        guard isDividerLine(lines[idx - 2].trimmingCharacters(in: .whitespaces)) else { return nil }

        var scan = idx - 3
        while scan >= 0 && lines[scan].trimmingCharacters(in: .whitespaces).isEmpty {
            scan -= 1
        }
        guard scan >= 0 else { return nil }

        var items: [(isSelected: Bool, command: String, desc: String)] = []
        var startIdx = scan + 1
        while scan >= 0 {
            let t = lines[scan].trimmingCharacters(in: .whitespaces)
            var working = t
            var isSelected = false
            if working.hasPrefix("❯ ") {
                isSelected = true
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if working.hasPrefix("/"), let (cmd, desc) = splitTwoColumns(working), !cmd.contains(" ") {
                items.append((isSelected: isSelected, command: cmd, desc: desc))
                startIdx = scan
                scan -= 1
            } else {
                break
            }
        }

        guard !items.isEmpty else { return nil }
        items.reverse()

        let options = items.enumerated().map { optIdx, item in
            ReaderInteractiveOption(
                id: "claude-slash-\(item.command)-\(optIdx)",
                index: optIdx,
                label: item.command,
                detail: item.desc,
                badge: nil,
                status: nil,
                isSelected: item.isSelected,
                shortcutKey: nil
            )
        }

        let panel = ReaderInteractivePanel(
            kind: .picker,
            title: "Slash Commands",
            subtitle: query,
            searchQuery: query,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: [],
            footerHint: "↑/↓ Navigate · Enter Select · Esc Cancel",
            actions: [
                ReaderInteractiveAction(id: "up", label: "UP", keyName: "up", isPrimary: false),
                ReaderInteractiveAction(id: "down", label: "DOWN", keyName: "down", isPrimary: false),
                ReaderInteractiveAction(id: "select", label: "SELECT", keyName: "enter", isPrimary: true),
                ReaderInteractiveAction(id: "cancel", label: "CANCEL", keyName: "esc", isPrimary: false),
            ],
            hasCursorNavigation: true
        )
        return (startIdx, panel)
    }

    // MARK: - Shared Column / Metric / Option Parsing Utilities

    private static func splitTwoColumns(_ text: String) -> (String, String)? {
        guard let gap = text.range(of: #"\s{2,}"#, options: .regularExpression) else { return nil }
        let left = String(text[..<gap.lowerBound]).trimmingCharacters(in: .whitespaces)
        let right = String(text[gap.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    static func splitMultiColumns(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\s{2,}"#) else {
            return [text]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var result: [String] = []
        var loc = 0
        for m in matches {
            let chunk = ns.substring(with: NSRange(location: loc, length: m.range.location - loc))
                .trimmingCharacters(in: .whitespaces)
            if !chunk.isEmpty { result.append(chunk) }
            loc = m.range.location + m.range.length
        }
        let tail = ns.substring(from: loc).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    private static func splitFirstTokenAndRest(_ text: String) -> (String, String) {
        if let gap = text.range(of: #"\s{2,}"#, options: .regularExpression) {
            let left = String(text[..<gap.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(text[gap.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty { return (left, right) }
        }
        if let space = text.firstIndex(where: \.isWhitespace) {
            let left = String(text[..<space])
            let right = String(text[space...]).trimmingCharacters(in: .whitespaces)
            return (left, right)
        }
        return (text, "")
    }

    private static func extractAlignedKeyValue(_ trimmed: String) -> (String, String)? {
        guard let colonRange = trimmed.range(of: #":\s{2,}"#, options: .regularExpression) else {
            // Also allow `Key: Value` for short known label prefixes when there is a single space.
            if let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                let val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                let knownShortKeys: Set<String> = ["Project Config", "Workspace", "Log File", "Conversation", "Server", "Model", "Directory", "Permissions", "Account", "Session"]
                if knownShortKeys.contains(key), !val.isEmpty {
                    return (key, val)
                }
            }
            return nil
        }
        let key = String(trimmed[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        let value = String(trimmed[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !value.isEmpty, key.count <= 28 else { return nil }
        return (key, value)
    }

    private static func parseBracketedProgressBar(_ trimmed: String) -> (percent: Double?, valueText: String)? {
        guard trimmed.hasPrefix("["),
              let closeIdx = trimmed.firstIndex(of: "]") else {
            return nil
        }
        let inside = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
        guard inside.contains("█") || inside.contains("░") || inside.contains("▓") || inside.contains("▒") else {
            return nil
        }
        let after = String(trimmed[trimmed.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
        let percent = extractFirstDoublePercent(after) ?? extractBarFillPercent(trimmed)
        let valueText = after.isEmpty ? (percent.map { String(format: "%.0f%%", $0) } ?? "") : after
        return (percent, valueText)
    }

    private static func extractFirstDoublePercent(_ text: String) -> Double? {
        guard let range = text.range(of: #"\d+(?:\.\d+)?(?=%)"#, options: .regularExpression) else {
            return nil
        }
        return Double(text[range])
    }

    private static func extractBarFillPercent(_ text: String) -> Double? {
        guard let open = text.firstIndex(of: "["),
              let close = text.firstIndex(of: "]"),
              close > open else {
            return nil
        }
        let inside = text[text.index(after: open)..<close]
        var filled = 0
        var empty = 0
        for ch in inside {
            if ch == "█" || ch == "▓" || ch == "▒" { filled += 1 }
            else if ch == "░" { empty += 1 }
        }
        let total = filled + empty
        guard total > 0 else { return nil }
        return (Double(filled) / Double(total)) * 100.0
    }

    static func parseNumberedOptionLine(_ trimmed: String) -> (isSelected: Bool, number: String, body: String)? {
        var working = trimmed
        var isSelected = false
        if working.hasPrefix("› ") || working.hasPrefix("> ") || working.hasPrefix("❯ ") {
            isSelected = true
            working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        guard let match = working.range(of: #"^(\d{1,2})\.\s+"#, options: .regularExpression) else {
            return nil
        }
        let prefix = String(working[match])
        let number = prefix.prefix(while: \.isNumber)
        let body = String(working[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !number.isEmpty, !body.isEmpty else { return nil }
        return (isSelected, String(number), body)
    }

    fileprivate static func fnv1aHash(_ string: String) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(bitPattern: UInt(truncatingIfNeeded: hash))
    }
}

struct ReaderReconcileResult: Equatable, Sendable {
    let blocks: [ReaderBlock]
    let insertedBlockIDs: Set<Int>
    /// Block IDs strictly at the active tail (after the last unchanged LCS anchor) that were inserted or grew.
    let mutatedTailBlockIDs: Set<Int>
    let didAppendOrGrowTail: Bool
}

/// Preserves SwiftUI `ReaderBlock` identities across live streaming polls:
/// 1. Anchors identical blocks via LCS on structural content (surviving top scrollback trimming).
/// 2. Inside each unmatched gap (especially the active streaming tail), carries over previous IDs
///    onto growing paragraphs, bullets, code blocks, headings, prompts, and ticking status groups
///    so SwiftUI updates views in-place instead of destroying/recreating them every poll.
enum ReaderStreamReconciler {
    static func reconcile(
        previous: [ReaderBlock],
        next: [ReaderBlock],
        suppressedPromptProbe: String? = nil
    ) -> ReaderReconcileResult {
        guard !next.isEmpty else {
            return ReaderReconcileResult(blocks: [], insertedBlockIDs: [], mutatedTailBlockIDs: [], didAppendOrGrowTail: false)
        }
        guard !previous.isEmpty else {
            return ReaderReconcileResult(
                blocks: next,
                insertedBlockIDs: [],
                mutatedTailBlockIDs: [],
                didAppendOrGrowTail: false
            )
        }

        let anchors = computeLCSAnchors(previous: previous, next: next)
        var resolved = next
        var matchedNextIndices = Set<Int>()
        var usedIDs = Set<Int>()

        // 1. Carry over IDs for all exact-content LCS anchors.
        for (prevIdx, nextIdx) in anchors {
            let carriedID = previous[prevIdx].id
            resolved[nextIdx] = next[nextIdx].withID(carriedID)
            matchedNextIndices.insert(nextIdx)
            usedIDs.insert(carriedID)
        }

        // 2. Reconcile unmatched blocks inside each gap between anchors.
        var prevCursor = 0
        var nextCursor = 0
        let gapBounds = anchors + [(previous.count, next.count)]

        for (anchorPrev, anchorNext) in gapBounds {
            if prevCursor < anchorPrev && nextCursor < anchorNext {
                var nextSearchStart = nextCursor
                for pIdx in prevCursor..<anchorPrev {
                    let prevBlock = previous[pIdx]
                    guard !usedIDs.contains(prevBlock.id) else { continue }

                    var foundMatch: Int?
                    for nIdx in nextSearchStart..<anchorNext where !matchedNextIndices.contains(nIdx) {
                        if isContinuation(
                            from: prevBlock,
                            prevIndex: pIdx,
                            prevCount: previous.count,
                            to: next[nIdx],
                            nextIndex: nIdx,
                            nextCount: next.count
                        ) {
                            foundMatch = nIdx
                            break
                        }
                    }

                    if let nIdx = foundMatch {
                        resolved[nIdx] = next[nIdx].withID(prevBlock.id)
                        matchedNextIndices.insert(nIdx)
                        usedIDs.insert(prevBlock.id)
                        nextSearchStart = nIdx + 1
                    }
                }
            }
            prevCursor = anchorPrev + 1
            nextCursor = anchorNext + 1
        }

        // 3. Assign unique IDs to genuinely new blocks and record them for smooth entrance/reveal.
        var insertedIDs = Set<Int>()
        for idx in resolved.indices where !matchedNextIndices.contains(idx) {
            var block = resolved[idx]
            var candidateID = block.id
            var salt = 1
            while usedIDs.contains(candidateID) {
                candidateID = ReaderFormatter.fnv1aHash("\(block.contentKey)#reconcile#\(salt)")
                salt += 1
            }
            if candidateID != block.id {
                block = block.withID(candidateID)
                resolved[idx] = block
            }
            usedIDs.insert(candidateID)

            // Suppress entrance fade when a newly echoed userPrompt replaces the optimistic outgoing bubble.
            if let probe = suppressedPromptProbe, !probe.isEmpty,
               case .userPrompt(_, let text) = block,
               text.contains(probe) {
                continue
            }
            insertedIDs.insert(candidateID)
        }

        let lastAnchorNext = anchors.last?.1 ?? -1
        var mutatedTailIDs = Set<Int>()
        for idx in resolved.indices where idx > lastAnchorNext {
            let blockID = resolved[idx].id
            mutatedTailIDs.insert(blockID)
        }
        let tailInserted = resolved.indices.contains { $0 > lastAnchorNext && !matchedNextIndices.contains($0) }
        let didAppendOrGrowTail = tailInserted || !mutatedTailIDs.isEmpty

        return ReaderReconcileResult(
            blocks: resolved,
            insertedBlockIDs: insertedIDs,
            mutatedTailBlockIDs: mutatedTailIDs,
            didAppendOrGrowTail: didAppendOrGrowTail
        )
    }

    private static func computeLCSAnchors(previous: [ReaderBlock], next: [ReaderBlock]) -> [(Int, Int)] {
        let pKeys = previous.map(\.contentKey)
        let nKeys = next.map(\.contentKey)
        let m = pKeys.count
        let n = nKeys.count
        if m == 0 || n == 0 { return [] }

        // Trim identical prefix & suffix first: during streaming 95%+ of blocks are unchanged,
        // reducing O(m * n) DP to O(1) in the common case.
        var prefix = 0
        let minLen = min(m, n)
        while prefix < minLen && pKeys[prefix] == nKeys[prefix] {
            prefix += 1
        }

        var suffix = 0
        while suffix < (minLen - prefix) && pKeys[m - 1 - suffix] == nKeys[n - 1 - suffix] {
            suffix += 1
        }

        var anchors: [(Int, Int)] = []
        anchors.reserveCapacity(minLen)
        for idx in 0..<prefix {
            anchors.append((idx, idx))
        }

        let midM = m - prefix - suffix
        let midN = n - prefix - suffix
        if midM > 0 && midN > 0 {
            var dp = Array(repeating: Array(repeating: 0, count: midN + 1), count: midM + 1)
            for i in stride(from: midM - 1, through: 0, by: -1) {
                let pk = pKeys[prefix + i]
                for j in stride(from: midN - 1, through: 0, by: -1) {
                    if pk == nKeys[prefix + j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }

            var i = 0
            var j = 0
            while i < midM && j < midN {
                if pKeys[prefix + i] == nKeys[prefix + j] {
                    anchors.append((prefix + i, prefix + j))
                    i += 1
                    j += 1
                } else if dp[i + 1][j] >= dp[i][j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
        }

        for k in stride(from: suffix, through: 1, by: -1) {
            anchors.append((m - k, n - k))
        }
        return anchors
    }

    private static func isContinuation(
        from prev: ReaderBlock,
        prevIndex: Int,
        prevCount: Int,
        to next: ReaderBlock,
        nextIndex: Int,
        nextCount: Int
    ) -> Bool {
        switch (prev, next) {
        case (.paragraph(_, let oldText), .paragraph(_, let newText)):
            return sharesStreamingPrefix(oldText, newText)

        case (.blockquote(_, let oldText), .blockquote(_, let newText)):
            return sharesStreamingPrefix(oldText, newText)

        case (.bulletItem(_, let m1, let i1, let oldText), .bulletItem(_, let m2, let i2, let newText)):
            return m1 == m2 && i1 == i2 && sharesStreamingPrefix(oldText, newText)

        case (.heading(_, let l1, let oldText), .heading(_, let l2, let newText)):
            return l1 == l2 && sharesStreamingPrefix(oldText, newText, minChars: 2)

        case (.userPrompt(_, let oldText), .userPrompt(_, let newText)):
            return sharesStreamingPrefix(oldText, newText)

        case (.codeBlock(_, let oldCode), .codeBlock(_, let newCode)):
            if sharesStreamingPrefix(oldCode, newCode) { return true }
            let oldFirst = oldCode.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            let newFirst = newCode.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            return !oldFirst.isEmpty && oldFirst == newFirst

        case (.fileChange(_, let oldChange), .fileChange(_, let newChange)):
            return oldChange.verb == newChange.verb
                && oldChange.path == newChange.path
                && oldChange.lines.first == newChange.lines.first

        case (.statusGroup(_, let oldSteps), .statusGroup(_, let newSteps)):
            let bothAreTail = (prevIndex == prevCount - 1) && (nextIndex == nextCount - 1)
            if bothAreTail { return true }
            guard let oldFirst = oldSteps.first?.text, let newFirst = newSteps.first?.text else { return false }
            let normOld = normalizeStatusText(oldFirst)
            let normNew = normalizeStatusText(newFirst)
            if !normOld.isEmpty && (normOld == normNew || normNew.hasPrefix(normOld) || normOld.hasPrefix(normNew)) {
                return true
            }
            return false

        case (.table(_, let oldHeaders, _), .table(_, let newHeaders, _)):
            guard oldHeaders.count == newHeaders.count,
                  let oldFirst = oldHeaders.first,
                  let newFirst = newHeaders.first else {
                return false
            }
            if oldHeaders == newHeaders { return true }
            return sharesStreamingPrefix(oldFirst, newFirst, minChars: 2)

        case (.subagentGroup(_, let oldAgents), .subagentGroup(_, let newAgents)):
            let bothAreTail = (prevIndex == prevCount - 1) && (nextIndex == nextCount - 1)
            if bothAreTail { return true }
            guard let oldFirst = oldAgents.first?.name,
                  let newFirst = newAgents.first?.name else {
                return false
            }
            if oldFirst == newFirst || sharesStreamingPrefix(oldFirst, newFirst, minChars: 3) {
                return true
            }
            let oldNames = Set(oldAgents.map(\.name))
            return newAgents.contains { oldNames.contains($0.name) }

        case (.sessionBanner(_, let oldBanner), .sessionBanner(_, let newBanner)):
            return oldBanner.brand == newBanner.brand

        case (.systemEvent(_, let oldEvent), .systemEvent(_, let newEvent)):
            return oldEvent.kind == newEvent.kind && oldEvent.title == newEvent.title

        case (.metricPanel(_, let oldPanel), .metricPanel(_, let newPanel)):
            return oldPanel.title == newPanel.title

        case (.interactivePanel(_, let oldPanel), .interactivePanel(_, let newPanel)):
            return oldPanel.kind == newPanel.kind && oldPanel.title == newPanel.title

        default:
            return false
        }
    }

    private static func sharesStreamingPrefix(_ oldText: String, _ newText: String, minChars: Int = 4) -> Bool {
        let a = oldText.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        let prefixLen = commonPrefixCount(a, b)
        let required = min(minChars, min(a.count, b.count))
        return prefixLen >= max(1, required)
    }

    static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        var i = lhs.startIndex
        var j = rhs.startIndex
        while i < lhs.endIndex && j < rhs.endIndex && lhs[i] == rhs[j] {
            count += 1
            i = lhs.index(after: i)
            j = rhs.index(after: j)
        }
        return count
    }

    private static func normalizeStatusText(_ text: String) -> String {
        var cleaned = text.lowercased()
        // Strip parenthetical live timers like `(3s • esc to interrupt)` and floating durations like `12.4s`.
        if let parenIdx = cleaned.firstIndex(of: "(") {
            cleaned = String(cleaned[..<parenIdx])
        }
        cleaned = cleaned.replacingOccurrences(
            of: #"\b\d+(?:\.\d+)?\s*(?:ms|s|m)\b"#,
            with: "",
            options: .regularExpression
        )
        return cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…")))
    }
}
