import Foundation

/// Claude Code dialogs that replace the prompt box: questions, plan approval, folder trust, sliders and cursor lists.
///
/// They share one layout: a full-width rule at column 0, a title row, content, and a footer that spells out its keys
/// ("↑/↓ to navigate · enter to select · esc to cancel"). The footer is what tells a live dialog from quoted text,
/// and the actions offered on the phone are derived from it.
enum ClaudeDialogParser {
    struct Dialog {
        let startIndex: Int
        let panel: ReaderInteractivePanel
        /// Markdown rows shown above the panel (the plan awaiting approval).
        var document: [String] = []
    }

    // MARK: - Entry points

    /// Narrow panes wrap the footer; every later check expects it on one row.
    static func joiningWrappedFooter(_ lines: [String]) -> [String] {
        guard let last = lines.lastIndex(where: { !isBlank($0) }), last > 0, !isFooter(lines[last]) || !startsFooter(lines[last]) else {
            return lines
        }
        var joined = trim(lines[last])
        for start in stride(from: last - 1, through: max(0, last - 2), by: -1) {
            guard !isBlank(lines[start]), indent(lines[start]) >= 1 else { return lines }
            joined = trim(lines[start]) + " " + joined
            if isFooter(joined), startsFooter(joined) {
                return Array(lines[..<start]) + ["  " + joined]
            }
        }
        return lines
    }

    static func parse(_ lines: [String]) -> Dialog? {
        guard let footerIndex = lines.lastIndex(where: { !isBlank($0) }), isFooter(lines[footerIndex]) else { return nil }
        let footer = trim(lines[footerIndex])
        var top: Int?
        for row in stride(from: footerIndex - 1, through: max(0, footerIndex - 120), by: -1)
        where ClaudeScreen.isPlainRule(lines[row]) || isOverline(lines[row]) {
            top = row
            break
        }
        guard let top, top + 1 < footerIndex else { return nil }
        let body = Array(lines[(top + 1)..<footerIndex])
        guard let titleRow = body.firstIndex(where: { !isBlank($0) }) else { return nil }
        let title = trim(body[titleRow])
        let content = Array(body[(titleRow + 1)...])

        if title == "Ask" || title.hasPrefix("Ask  ") {
            return question(header: title, content: content, footer: footer).map { Dialog(startIndex: top, panel: $0) }
        }
        if title == "Ready to code?" {
            return planApproval(content: content, footer: footer).map {
                Dialog(startIndex: top, panel: $0.panel, document: $0.plan)
            }
        }
        if title == "Trust this folder?" {
            return cursorList(title: title, content: content, footer: footer, kind: .approval)
                .map { Dialog(startIndex: top, panel: $0) }
        }
        if title == "Effort" {
            return effort(content: content, footer: footer).map { Dialog(startIndex: top, panel: $0) }
        }
        return nil
    }

    // MARK: - Questions

    private static func question(header: String, content: [String], footer: String) -> ReaderInteractivePanel? {
        let tabs = Array(ReaderFormatter.splitMultiColumns(header).dropFirst())
        let numbered = numberedOptions(content)
        guard !numbered.options.isEmpty else { return nil }
        let isReview = numbered.options.first?.label.hasPrefix("Submit") == true
        var metadata: [ReaderKeyValue] = []
        var prompt: [String] = []
        for row in numbered.lead.map(trim) where !row.isEmpty {
            if isReview, let colon = row.range(of: #":\s{1,}"#, options: .regularExpression) {
                metadata.append(ReaderKeyValue(
                    id: "answer-\(metadata.count)", key: String(row[..<colon.lowerBound]),
                    value: String(row[colon.upperBound...]), status: nil
                ))
            } else if isReview, let last = metadata.popLast() {
                metadata.append(ReaderKeyValue(
                    id: last.id, key: last.key, value: ReaderFormatter.joinReflowed(last.value, row), status: nil
                ))
            } else {
                prompt.append(row)
            }
        }
        let isMultiSelect = numbered.options.contains { $0.badge != nil }
        var actions: [ReaderInteractiveAction] = []
        if tabs.count > 1 { actions.append(action("left", "PREV")) }
        if tabs.count > 1, !isReview { actions.append(action("right", "NEXT", isPrimary: isMultiSelect)) }
        if isMultiSelect, tabs.count <= 1 { actions.append(action("right", "SUBMIT", isPrimary: true)) }
        actions.append(action("esc", "CANCEL"))
        return ReaderInteractivePanel(
            kind: .question,
            title: isReview ? "Review answers" : (isMultiSelect ? "Pick any" : "Pick one"),
            subtitle: prompt.isEmpty ? nil : prompt.reduce("", ReaderFormatter.joinReflowed),
            searchQuery: nil,
            tabs: tabs,
            metadata: metadata,
            commandPreview: nil,
            options: numbered.options,
            slider: nil,
            bodyLines: [],
            footerHint: footer,
            actions: actions,
            hasCursorNavigation: true
        )
    }

    // MARK: - Plan approval

    private static func planApproval(content: [String], footer: String) -> (panel: ReaderInteractivePanel, plan: [String])? {
        let rules = content.indices.filter { isInnerRule(content[$0]) }
        guard let first = rules.first, let last = rules.last, last > first else { return nil }
        // The plan's lower edge is a second dashed rule or the solid rule above the options, whichever comes first.
        let planEnd = rules[1]
        let numbered = numberedOptions(Array(content[(last + 1)...]))
        guard !numbered.options.isEmpty else { return nil }
        let panel = ReaderInteractivePanel(
            kind: .approval,
            title: "Ready to code?",
            subtitle: numbered.lead.map(trim).first { !$0.isEmpty },
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: numbered.options,
            slider: nil,
            bodyLines: [],
            footerHint: footer,
            actions: [action("esc", "CANCEL")],
            hasCursorNavigation: true
        )
        return (panel, Array(content[(first + 1)..<planEnd]))
    }

    // MARK: - Effort slider

    private static func effort(content: [String], footer: String) -> ReaderInteractivePanel? {
        guard let track = content.firstIndex(where: { $0.contains("▲") }), track + 1 < content.count,
              let pointer = content[track].firstIndex(of: "▲") else { return nil }
        let pointerColumn = content[track].distance(from: content[track].startIndex, to: pointer)
        let labels = tokens(content[track + 1])
        guard labels.count >= 2, let selected = labels.indices.min(by: {
            abs(labels[$0].center - Double(pointerColumn)) < abs(labels[$1].center - Double(pointerColumn))
        }) else { return nil }
        return ReaderInteractivePanel(
            kind: .settings,
            title: "Effort",
            subtitle: nil,
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: [],
            slider: ReaderSliderControl(
                label: "Effort", steps: labels.map(\.text), selectedIndex: selected, description: "Faster ← → Smarter"
            ),
            bodyLines: content[(track + 2)...].map(trim).filter { !$0.isEmpty },
            footerHint: footer,
            actions: actions(from: footer).filter { $0.keyName != "left" && $0.keyName != "right" },
            hasCursorNavigation: false
        )
    }

    private static func tokens(_ row: String) -> [(text: String, center: Double)] {
        var result: [(String, Double)] = []
        var start: Int?
        let cells = Array(row) + [" "]
        for (column, cell) in cells.enumerated() {
            if cell != " " {
                start = start ?? column
            } else if let begin = start {
                result.append((String(cells[begin..<column]), Double(begin + column - 1) / 2))
                start = nil
            }
        }
        return result
    }

    // MARK: - Cursor lists (/theme, /skills, /hooks, /resume, …)

    /// Options are the rows that share the cursor row's text column. Nil when the dialog has no cursor.
    static func cursorList(
        title rawTitle: String, content: [String], footer: String, kind: ReaderInteractivePanelKind = .picker
    ) -> ReaderInteractivePanel? {
        guard let cursor = content.first(where: { trim($0).hasPrefix("❯ ") }) else { return nil }
        // "❯ ✔ Light mode" is aligned with "    Dark mode": a check mark sits left of the label column.
        let afterCursor = cursor.drop { $0 == " " }.dropFirst()
        let markColumn = indent(cursor) + 1 + afterCursor.prefix { $0 == " " }.count
        let cursorHasMark = isMarked(trim(String(afterCursor)))
        let labelColumn = cursorHasMark ? markColumn + 2 : markColumn
        // /hooks prints its group names in the option column; only bracketed rows take the cursor.
        let isHooks = rawTitle == "Hooks"

        var options: [ReaderInteractiveOption] = []
        var lead: [String] = []
        var rest: [String] = []
        var searchQuery: String?
        var isPastOptions = false
        for raw in content {
            let row = trim(raw)
            if row.isEmpty { continue }
            if isInnerRule(raw) {
                // Dashed rules frame a preview below the list; solid ones only divide it.
                if !options.isEmpty, row.hasPrefix("╌") { isPastOptions = true }
                continue
            }
            if row.hasPrefix("──── ") { continue }
            if let query = ReaderFormatter.extractClaudeSearchBoxQuery(row) {
                searchQuery = query
                continue
            }
            let isSelected = row.hasPrefix("❯ ")
            let isOption = !isPastOptions && !ReaderFormatter.isClaudeListOverflowHint(row) && !row.hasPrefix("─")
                && (isSelected || indent(raw) == labelColumn || (indent(raw) == labelColumn - 2 && isMarked(row)))
                && (!isHooks || isSelected || row.hasPrefix("["))
            if isOption {
                var text = isSelected ? trim(String(row.dropFirst(2))) : row
                var badge: String?
                var status: ReaderSubagentStatus?
                if let mark = text.first, let known = marks[mark], text.dropFirst().first == " " {
                    text = trim(String(text.dropFirst(2)))
                    badge = known.badge
                    status = known.status
                }
                let columns = ReaderFormatter.splitMultiColumns(text)
                options.append(ReaderInteractiveOption(
                    id: "cursor-\(options.count)-\(columns.first ?? "")",
                    index: options.count,
                    label: columns.first ?? text,
                    detail: columns.count > 1 ? columns.dropFirst().joined(separator: " · ") : nil,
                    badge: badge,
                    status: status,
                    isSelected: isSelected,
                    shortcutKey: nil
                ))
            } else if !isPastOptions, indent(raw) > labelColumn, let last = options.popLast() {
                options.append(appending(row, to: last))
            } else if options.isEmpty {
                lead.append(row)
            } else {
                rest.append(row)
            }
        }
        guard !options.isEmpty else { return nil }

        let headerColumns = ReaderFormatter.splitMultiColumns(rawTitle)
        let subtitle = lead.reduce("", ReaderFormatter.joinReflowed)
        return ReaderInteractivePanel(
            kind: kind,
            title: headerColumns.first ?? rawTitle,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            searchQuery: searchQuery,
            tabs: [],
            metadata: [],
            commandPreview: nil,
            options: options,
            slider: nil,
            bodyLines: rest,
            footerHint: footer,
            actions: actions(from: footer),
            hasCursorNavigation: true
        )
    }

    private static func isMarked(_ row: String) -> Bool {
        row.first.map { marks[$0] != nil } == true && row.dropFirst().first == " "
    }

    private static let marks: [Character: (badge: String?, status: ReaderSubagentStatus?)] = [
        "✔": ("✔", .completed), "✓": ("✔", .completed), "✘": ("OFF", .failed), "✗": ("OFF", .failed),
        "◯": ("OFF", .queued), "○": ("OFF", .queued),
    ]

    // MARK: - Shared pieces

    /// "❯ 1. [✔] Label" rows with their deeper-indented descriptions and wrapped tails.
    static func numberedOptions(_ rows: [String]) -> (lead: [String], options: [ReaderInteractiveOption]) {
        var lead: [String] = []
        var options: [ReaderInteractiveOption] = []
        var numberColumn = 0
        for raw in rows {
            let row = trim(raw)
            if row.isEmpty { continue }
            if let parsed = ReaderFormatter.parseNumberedOptionLine(row), Int(parsed.number) == options.count + 1 {
                numberColumn = indent(raw) + (row.hasPrefix("❯") ? 2 : 0)
                var label = parsed.body
                var badge: String?
                if let box = label.range(of: #"^\[[ ✔✓xX]\]\s+"#, options: .regularExpression) {
                    badge = label[box].contains("[ ]") ? "☐" : "☑"
                    label = String(label[box.upperBound...])
                }
                var detail: String?
                if let separator = label.range(of: " · ") {
                    detail = String(label[separator.upperBound...])
                    label = String(label[..<separator.lowerBound])
                }
                options.append(ReaderInteractiveOption(
                    id: "numbered-\(parsed.number)",
                    index: options.count,
                    label: label,
                    detail: detail,
                    badge: badge,
                    status: nil,
                    isSelected: parsed.isSelected,
                    shortcutKey: parsed.number
                ))
            } else if options.isEmpty {
                lead.append(raw)
            } else if indent(raw) > numberColumn, !row.hasPrefix("❯"), row != "Next", row != "Submit",
                      let last = options.popLast() {
                options.append(appending(row, to: last))
            }
        }
        return (lead, options)
    }

    private static func appending(_ row: String, to option: ReaderInteractiveOption) -> ReaderInteractiveOption {
        ReaderInteractiveOption(
            id: option.id, index: option.index, label: option.label,
            detail: option.detail.map { ReaderFormatter.joinReflowed($0, row) } ?? row,
            badge: option.badge, status: option.status, isSelected: option.isSelected, shortcutKey: option.shortcutKey
        )
    }

    /// Turns "enter to save · s to use this session only · esc to cancel" into keycaps.
    static func actions(from footer: String) -> [ReaderInteractiveAction] {
        var result: [ReaderInteractiveAction] = []
        func add(_ key: String, _ label: String, isPrimary: Bool = false) {
            guard !result.contains(where: { $0.keyName == key }) else { return }
            result.append(action(key, label, isPrimary: isPrimary))
        }
        for part in footer.components(separatedBy: " · ") {
            guard let separator = part.range(of: " to ") else { continue }
            let key = trim(String(part[..<separator.lowerBound])).lowercased()
            let verb = trim(String(part[separator.upperBound...]))
            let word = verb.split(separator: " ").first.map { $0.uppercased() } ?? ""
            switch key {
            case "↑/↓", "↑↓": add("up", "UP"); add("down", "DOWN")
            case "↓": add("down", "DOWN")
            case "←/→", "←→": add("left", "←"); add("right", "→")
            case "enter": add("enter", word, isPrimary: true)
            case "space": add("space", word)
            case "tab": add("tab", word)
            case "esc": add("esc", word)
            default:
                if key.count == 1, key.first?.isLetter == true { add(key, verb.contains("this session") ? "SESSION" : word) }
            }
        }
        return result
    }

    private static func action(_ key: String, _ label: String, isPrimary: Bool = false) -> ReaderInteractiveAction {
        ReaderInteractiveAction(id: key, label: label, keyName: key, isPrimary: isPrimary)
    }

    private static func isFooter(_ line: String) -> Bool {
        let lower = line.lowercased()
        return indent(line) >= 0 && (lower.contains("esc to ") || lower.contains("enter to "))
            && !lower.contains("esc to interrupt")
    }

    private static func startsFooter(_ line: String) -> Bool {
        trim(line).range(
            of: #"^(?:[↑↓←→/]+|enter|esc|space|tab|[a-z]|(?:ctrl|shift|opt)\+\S+) to "#, options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// "▔▔▔▔" or, right after another dialog closed, "▔▔▔ Theme picker dismissed ▔".
    static func isOverline(_ line: String) -> Bool {
        line.range(of: #"^\s*▔{10,}(?: \S.{0,80} ▔+)?\s*$"#, options: .regularExpression) != nil
    }

    private static func isInnerRule(_ line: String) -> Bool {
        let row = trim(line)
        return row.count >= 6 && row.allSatisfy { "─╌┄┈".contains($0) }
    }

    private static func indent(_ line: String) -> Int { ReaderFormatter.leadingSpaces(line) }
    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces) }
}
