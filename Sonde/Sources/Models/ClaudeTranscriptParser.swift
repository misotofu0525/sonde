import Foundation

/// One rendered line of a Claude Code Edit/Write result.
struct ReaderDiffLine: Equatable, Hashable, Sendable {
    enum Kind: String, Equatable, Hashable, Sendable {
        case context
        case added
        case removed
        /// Hunk separator (Claude prints a bare "...").
        case gap
    }

    let kind: Kind
    let number: Int?
    let text: String
}

struct ReaderFileChange: Equatable, Hashable, Sendable {
    /// "EDIT" (diff), "WRITE" (new file preview) or "DIFF" (header already scrolled off the buffer).
    let verb: String
    let path: String?
    let addedCount: Int
    let removedCount: Int
    let lines: [ReaderDiffLine]
    /// Lines Claude itself elided ("… +66 lines").
    let hiddenLineCount: Int

    var unifiedText: String {
        var out: [String] = []
        if let path { out.append(path) }
        for line in lines {
            switch line.kind {
            case .added: out.append("+" + line.text)
            case .removed: out.append("-" + line.text)
            case .context: out.append(verb == "WRITE" ? line.text : " " + line.text)
            case .gap: out.append("…")
            }
        }
        if hiddenLineCount > 0 { out.append("… +\(hiddenLineCount) lines") }
        return out.joined(separator: "\n")
    }
}

/// Column-structured parser for Claude Code transcripts.
///
/// Claude lays its transcript out by column, which is far more reliable than guessing from line prefixes:
/// - column 0: event glyph ("⏺" message/tool, "❯" prompt, "✻" turn summary, spinner glyphs)
/// - column 2: assistant prose, collapsed tool summaries ("Read 1 file, ran 2 shell commands"), "⎿" results
/// - column 4+: wrapped tool arguments; column 5+: everything belonging to the result above it
enum ClaudeTranscriptParser {
    enum Item: Equatable {
        case step(icon: String, text: String)
        case change(ReaderFileChange)
    }

    static let subResultIcon = "arrow.turn.down.right"
    private static let activeIcon = "ellipsis.circle"
    private static let doneIcon = "circle.fill"
    private static let errorIcon = "xmark.circle.fill"
    private static let warnIcon = "exclamationmark.triangle.fill"
    private static let maxOutputLines = 6

    /// Parses consecutive tool events starting at startIndex. isBufferStart enables recovery of
    /// tool output whose header already scrolled off the top of a fullscreen TUI viewport.
    static func parseToolRun(lines: [String], startIndex: Int, isBufferStart: Bool) -> (items: [Item], nextIndex: Int)? {
        var items: [Item] = []
        var i = startIndex

        if isBufferStart, let orphan = parseOrphanResult(lines: lines, startIndex: startIndex) {
            items.append(contentsOf: orphan.items)
            i = orphan.nextIndex
        } else if let first = parseEvent(lines: lines, at: startIndex) {
            items.append(contentsOf: first.items)
            i = first.nextIndex
        } else {
            return nil
        }

        while true {
            var probe = i
            while probe < lines.count, isBlank(lines[probe]) { probe += 1 }
            guard probe < lines.count, let next = parseEvent(lines: lines, at: probe) else { break }
            items.append(contentsOf: next.items)
            i = next.nextIndex
        }
        return (items, i)
    }

    /// True for tool rows Claude prints in the assistant column without a bullet (collapsed summaries, blinking labels).
    static func isToolRow(lines: [String], at index: Int) -> Bool {
        parseEvent(lines: lines, at: index) != nil
    }

    /// While a dialog waits for a decision, the last row above it names the step it belongs to. Its bullet blinks and
    /// it may have no result yet, so it is spelled out as a running tool here.
    static func markingPendingStep(_ lines: [String]) -> [String] {
        guard let end = lines.lastIndex(where: { !isBlank($0) }), !isResultLine(lines[end]) else { return lines }
        var start = end
        while start > 0, !isBlank(lines[start - 1]) { start -= 1 }
        let isBulleted = lines[start].hasPrefix("⏺ ")
        guard start > 0, end - start < 3, isBulleted || indent(lines[start]) == 2,
              lines[start...end].dropFirst().allSatisfy({ indent($0) == 2 }),
              let last = lines[end].trimmingCharacters(in: .whitespaces).last, !"。.：:！!？?，,）".contains(last) else { return lines }
        var out = Array(lines[...end])
        if !isBulleted { out[start] = "⏺ " + out[start].dropFirst(2) }
        return out + ["  ⎿ "]
    }

    /// "⏺ Answered Claude's questions:" followed by "· question → answer" rows.
    static func parseAnswers(lines: [String], startIndex: Int) -> (event: ReaderSystemEvent, nextIndex: Int)? {
        let header = lines[startIndex].trimmingCharacters(in: .whitespaces)
        guard header.hasPrefix("⏺ "), header.contains("Claude's questions"),
              startIndex + 1 < lines.count, isResultLine(lines[startIndex + 1]) else { return nil }
        let (rest, next) = collectResult(lines: lines, startIndex: startIndex + 1)
        var answers: [String] = []
        for row in [resultBody(lines[startIndex + 1])] + rest.map({ $0.trimmingCharacters(in: .whitespaces) }) where !row.isEmpty {
            if row.hasPrefix("· ") {
                answers.append("• " + row.dropFirst(2))
            } else if let last = answers.popLast() {
                answers.append(ReaderFormatter.joinReflowed(last, row))
            } else {
                answers.append(row)
            }
        }
        var title = String(header.dropFirst(2))
        if title.hasSuffix(":") { title.removeLast() }
        return (ReaderSystemEvent(kind: .commandReceipt, title: title, detail: answers.joined(separator: "\n")), next)
    }

    /// The edit an approval dialog is asking about.
    static func pendingChange(title: String, path: String?, rows: [String]) -> ReaderFileChange? {
        let lower = title.lowercased()
        guard lower.hasSuffix(" file"), let path else { return nil }
        let isPreview = lower.hasPrefix("create") || lower.hasPrefix("write")
        let body = rows.filter { !isBlank($0) }.map { "    " + $0 }
        let (lines, hidden) = parseDiffRows(body, isPreview: isPreview)
        guard !lines.isEmpty else { return nil }
        return ReaderFileChange(
            verb: isPreview ? "WRITE" : "EDIT",
            path: path,
            addedCount: isPreview ? lines.count + hidden : lines.count { $0.kind == .added },
            removedCount: lines.count { $0.kind == .removed },
            lines: lines,
            hiddenLineCount: hidden
        )
    }

    /// "Symbioting… (Verify connection · 5m 36s · ↓ 1k tokens)" as what is going on and for how long. On one phone row
    /// the elapsed time would otherwise be cut off, and it is what shows that the agent is still alive.
    static func spinnerHeadline(_ text: String) -> (title: String, elapsed: String)? {
        guard let open = text.range(of: "… ("), text.hasSuffix(")") else { return nil }
        let parts = text[open.upperBound...].dropLast().components(separatedBy: " · ")
        guard let index = parts.firstIndex(where: { matches($0, #"^\d+[hms](?: \d+[hms])*$"#) }) else { return nil }
        let label = parts[..<index].joined(separator: " · ")
        return (label.isEmpty ? text[..<open.lowerBound] + "…" : label, parts[index])
    }

    /// Live spinner row ("✢ Improvising… (26m 1s · ↓ 30.1k tokens)").
    static func spinnerText(_ line: String) -> String? {
        guard let glyph = line.first, "·✢✳✶✻✽∗*".contains(glyph) else { return nil }
        let rest = line.dropFirst()
        guard rest.first == " " else { return nil }
        let body = rest.trimmingCharacters(in: .whitespaces)
        let single = #"^[A-Z][\p{L}'-]+…(?:\s*\(.*\))?$"#
        let timed = #"^\S.*…\s*\(.*(?:\d+[smh]\b|tokens).*\)$"#
        guard matches(body, single) || matches(body, timed) else { return nil }
        return body
    }

    /// "· summary" is a transcript annotation, not prose.
    static func strippingSummaryMarker(_ text: String) -> String {
        let marker = " · summary"
        guard text.hasSuffix(marker) else { return text }
        return String(text.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
    }

    static func parseRecap(lines: [String], startIndex: Int) -> (event: ReaderSystemEvent, nextIndex: Int)? {
        let first = lines[startIndex]
        guard first.hasPrefix("※ recap:") else { return nil }
        var text = String(first.dropFirst("※ recap:".count)).trimmingCharacters(in: .whitespaces)
        var i = startIndex + 1
        while i < lines.count, !isBlank(lines[i]), indent(lines[i]) == 2, !isResultLine(lines[i]) {
            text = ReaderFormatter.joinReflowed(text, lines[i].trimmingCharacters(in: .whitespaces))
            i += 1
        }
        text = text.replacingOccurrences(
            of: #"\s*\((?:disable|turn off) recaps in /config\)\s*$"#, with: "", options: .regularExpression
        )
        return (ReaderSystemEvent(kind: .callout, title: "Recap", detail: text), i)
    }

    /// Result rows that only make sense on the desktop, or duplicate what the prompt already shows.
    static func isNoiseResult(_ text: String) -> Bool {
        text.hasPrefix("(another command ran in this repository")
            || text.hasPrefix("(files that changed while this command ran")
            || matches(text, #"^\[Image #\d+\]$"#)
    }

    // MARK: - Events

    private static func parseEvent(lines: [String], at index: Int) -> (items: [Item], nextIndex: Int)? {
        let line = lines[index]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let column = indent(line)

        if column == 0, let spinner = spinnerText(line) {
            let results = parseResults(lines: lines, startIndex: index + 1, tool: nil, path: nil)
            return ([.step(icon: activeIcon, text: spinner)] + results.items, results.nextIndex)
        }

        if column == 0, trimmed.hasPrefix("› Message from @") {
            return ([.step(icon: doneIcon, text: clean(String(trimmed.dropFirst(2))))], index + 1)
        }

        // The bullet blinks while a tool runs; on the off frame only its column is left.
        if column == 2, index == 0 || isBlank(lines[index - 1]), matches(trimmed, #"^(?:Running |[A-Z][A-Za-z]*(?: [A-Z][A-Za-z]*)?\()"#) {
            var probe = index + 1
            while probe < lines.count, !isBlank(lines[probe]), indent(lines[probe]) >= 4, !isResultLine(lines[probe]) { probe += 1 }
            if probe < lines.count, isResultLine(lines[probe]) {
                return parseToolHeader(lines: lines, at: index, body: trimmed)
            }
        }

        if column <= 1, trimmed.hasPrefix("⏺ ") {
            let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            // Tool calls wrap to column 4, labels to column 2.
            let isWrappedLabel = !body.contains("(") && index + 1 < lines.count && !isBlank(lines[index + 1])
                && indent(lines[index + 1]) == 2 && !isResultLine(lines[index + 1])
            if isWrappedLabel, let label = parseLabel(lines: lines, at: index, body: body) { return label }
            return parseToolHeader(lines: lines, at: index, body: body) ?? parseLabel(lines: lines, at: index, body: body)
        }

        if column == 0, matches(trimmed, #"^✻ Waiting for \d+ background \w+ to finish$"#) {
            let isOver = lines[(index + 1)...].contains { $0.hasPrefix("⏺ ") || $0.hasPrefix("❯ ") }
            return ([.step(icon: isOver ? doneIcon : activeIcon, text: String(trimmed.dropFirst(2)))], index + 1)
        }

        if (1...3).contains(column), index == 0 || isBlank(lines[index - 1]) {
            // Narrow panes wrap the summary row itself.
            var next = index
            var rows: [String] = []
            while next < lines.count, next - index < 4, !isBlank(lines[next]),
                  indent(lines[next]) == column, !isResultLine(lines[next]) {
                rows.append(lines[next].trimmingCharacters(in: .whitespaces))
                next += 1
            }
            let summary = rows.joined(separator: " ")
            let endsCleanly = next >= lines.count || isBlank(lines[next]) || isResultLine(lines[next])
                || indent(lines[next]) == 0
            if endsCleanly, isCollapsedSummary(summary) {
                let results = parseResults(lines: lines, startIndex: next, tool: nil, path: nil)
                let isActive = summary.hasSuffix("…")
                let failed = matches(summary, #"· \d+ failed$"#) || summary.hasPrefix("Did not run ")
                let icon = isActive ? activeIcon : (failed ? warnIcon : doneIcon)
                return ([.step(icon: icon, text: clean(summary))] + results.items, results.nextIndex)
            }
        }

        if column == 2, index == 0 || isBlank(lines[index - 1]), let label = parseLabel(lines: lines, at: index, body: trimmed) {
            return label
        }

        // Restored-context receipts arrive in stacks; a lone one stays a receipt chip.
        var receipts: [String] = []
        var end = index
        while end < lines.count, let receipt = contextReceipt(lines: lines, at: end) {
            receipts.append(receipt.text)
            end = receipt.nextIndex
        }
        guard receipts.count > 1 else { return nil }
        return ([.step(icon: doneIcon, text: "Restored context · \(receipts.count) items")]
            + receipts.map { .step(icon: subResultIcon, text: $0) }, end)
    }

    /// Code Mode names a running step in plain words ("⏺ Fixing add, running calc.py · 4s"). Prose never has a result
    /// hanging directly below it or an elapsed time at its end, so either one identifies a label.
    private static func parseLabel(lines: [String], at index: Int, body: String) -> (items: [Item], nextIndex: Int)? {
        var next = index + 1
        var text = body
        while next < lines.count, next - index < 4, !isBlank(lines[next]), indent(lines[next]) == 2, !isResultLine(lines[next]) {
            text += " " + lines[next].trimmingCharacters(in: .whitespaces)
            next += 1
        }
        guard text.count <= 200, !text.hasSuffix(":"), next >= lines.count || isBlank(lines[next]) || isResultLine(lines[next]) else {
            return nil
        }
        let elapsed = #" · (?:\d+[hms] ?)+$"#
        let hasResult = next < lines.count && isResultLine(lines[next])
        let isLive = text == "Working…" || matches(text, elapsed) || (text.hasSuffix("…") && isCollapsedSummary(text))
        guard hasResult || isLive else { return nil }
        let results = parseResults(lines: lines, startIndex: next, tool: nil, path: nil)
        let label = clean(text.replacingOccurrences(of: elapsed, with: "", options: .regularExpression))
        let isSettled = matches(label, #"^[A-Z][a-z]+ed\b"#)
        return ([.step(icon: isSettled ? doneIcon : activeIcon, text: label)] + results.items, results.nextIndex)
    }

    private static let noticePattern =
        #"^(?:Background (?:shell )?command|Task "|Agent ".*" (?:finished|completed|failed|stopped|was)\b)"#

    private static func parseToolHeader(lines: [String], at index: Int, body: String) -> (items: [Item], nextIndex: Int)? {
        var next = index + 1
        var continuation: [String] = []
        let isNotice = matches(body, noticePattern)
        let wrapColumn = isNotice ? 2 : 4
        while next < lines.count, !isBlank(lines[next]), indent(lines[next]) >= wrapColumn, !isResultLine(lines[next]) {
            continuation.append(lines[next].trimmingCharacters(in: .whitespaces))
            next += 1
        }
        let hasResult = next < lines.count && isResultLine(lines[next])
        guard isToolHeader(body, hasResult: hasResult, isWrapped: !continuation.isEmpty) else { return nil }

        let tool = body.firstIndex(of: "(").map { String(body[..<$0]) }
        let isFileTool = tool.map { ["Write", "Update", "Edit", "MultiEdit", "Read", "NotebookEdit"].contains($0) } ?? false
        var header = body
        for part in continuation {
            header += (isFileTool ? "" : " ") + part
        }
        let path: String? = isFileTool ? parenthesizedArgument(header) : nil
        let results = parseResults(lines: lines, startIndex: next, tool: tool, path: path)

        // The diff card already names the tool and file; a separate step would just repeat it.
        let hasChange = results.items.contains { if case .change = $0 { true } else { false } }
        if hasChange { return (results.items, results.nextIndex) }

        let text = clean(header)
        let failed = header.hasSuffix(" failed.")
        let icon = text.hasPrefix("Running ") ? activeIcon : (failed ? errorIcon : doneIcon)
        return ([.step(icon: icon, text: text)] + results.items, results.nextIndex)
    }

    private static func isToolHeader(_ body: String, hasResult: Bool, isWrapped: Bool) -> Bool {
        if matches(body, noticePattern) { return true }
        if ReaderFormatter.isClaudeToolCallBody(body) { return true }
        if matches(body, #"^[A-Z][A-Za-z]*(?: [A-Z][A-Za-z]*)?\("#) {
            return hasResult || isWrapped || body.hasSuffix(")") || body.hasSuffix("…")
        }
        // Argument-less tools ("Stop Task") are only recognizable by the result hanging below them.
        return hasResult && matches(body, #"^[A-Z][a-z]+(?: [A-Z][a-z]+){1,2}$"#)
    }

    private static let summaryVerbs = "ran|running|read|reading|searched|searching|listed|listing|called|calling|edited|editing|wrote|writing|created|creating|updated|updating|deleted|deleting|fetched|fetching|committed|committing|pushed|pushing|pulled|pulling|merged|merging|loaded|loading|recalled|recalling|saved|saving|viewed|viewing|queried|querying|stopped|stopping|made|making|did not run"

    /// "Searched for 1 pattern, read 3 files, ran 1 shell command, searched memories · 1 failed"
    static func isCollapsedSummary(_ trimmed: String) -> Bool {
        guard trimmed.count <= 200, trimmed.first?.isUppercase == true, trimmed.allSatisfy({ $0.isASCII || $0 == "·" || $0 == "…" }) else {
            return false
        }
        var body = trimmed
        for pattern in [#"\s*\((?:ctrl|esc)[^)]*\)$"#, #" · \d+ failed$"#, #"…$"#] {
            body = body.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        guard !body.isEmpty, !body.hasSuffix("."), !body.hasSuffix(":") else { return false }
        let clauses = body.components(separatedBy: ", ")
        let clausePattern = "^(?i:\(summaryVerbs))(?: [^.;]+)$"
        guard clauses.allSatisfy({ matches($0, clausePattern) }) else { return false }
        // Counts, MCP calls and commit hashes are what separates a summary row from an English sentence.
        return clauses.contains {
            matches($0, #"(?i)^(?:did not run|[a-z]+(?: for)?) \d+ [a-z]+(?: [a-z]+)?(?: [+−-]\d+)*$"#)
                || matches($0, #"(?i)^call(?:ed|ing) \S+(?: \d+ times)?$"#)
                || matches($0, #"(?i)^(?:committed|pushed|pulled|merged)\b.*\b[0-9a-f]{7,40}\b"#)
        }
    }

    // MARK: - Results

    private static func parseResults(
        lines: [String], startIndex: Int, tool: String?, path: String?
    ) -> (items: [Item], nextIndex: Int) {
        var items: [Item] = []
        var i = startIndex
        while i < lines.count, isResultLine(lines[i]) {
            let (body, next) = collectResult(lines: lines, startIndex: i)
            items.append(contentsOf: interpret(first: resultBody(lines[i]), rest: body, tool: tool, path: path))
            i = next
        }
        return (items, i)
    }

    /// Rows at column 5+ belong to the result, including blank rows with more output below them.
    private static func collectResult(lines: [String], startIndex: Int) -> (body: [String], nextIndex: Int) {
        var body: [String] = []
        var i = startIndex + 1
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) {
                var probe = i
                while probe < lines.count, isBlank(lines[probe]) { probe += 1 }
                guard probe - i <= 2, probe < lines.count,
                      (5..<24).contains(indent(lines[probe])), !isResultLine(lines[probe]) else { break }
                body.append(contentsOf: lines[i..<probe])
                i = probe
                continue
            }
            guard indent(line) >= 5, !isResultLine(line) else { break }
            body.append(line)
            i += 1
        }
        return (body, i)
    }

    private static func interpret(first: String, rest: [String], tool: String?, path: String?) -> [Item] {
        guard !isNoiseResult(first) else { return [] }

        if let change = parseChange(first: first, rest: rest, tool: tool, path: path) {
            return [.change(change)]
        }

        if let glyph = first.first, todoIcons[glyph] != nil {
            return ([first] + rest.map { $0.trimmingCharacters(in: .whitespaces) }).compactMap { row -> Item? in
                guard let head = row.first else { return nil }
                guard let icon = todoIcons[head] else { return .step(icon: subResultIcon, text: row) }
                return .step(icon: icon, text: String(row.dropFirst()).trimmingCharacters(in: .whitespaces))
            }
        }

        // Live command preview: "$ cd … && cat" wrapped over several rows.
        if first.hasPrefix("$ ") {
            let command = ([first] + rest.map { $0.trimmingCharacters(in: .whitespaces) }).joined(separator: " ")
            return [.step(icon: subResultIcon, text: clean(command))]
        }

        var rows = [first] + dedent(rest)
        rows = rows.filter { row in
            let t = row.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.unicodeScalars.allSatisfy { (0x2500...0x257F).contains($0.value) || $0 == " " }
        }
        var elided = 0
        if let last = rows.last, let hidden = hiddenLineCount(last) {
            elided = hidden
            rows.removeLast()
        }
        if rows.count > maxOutputLines {
            elided += rows.count - maxOutputLines
            rows = Array(rows.prefix(maxOutputLines))
        }
        guard !rows.isEmpty else { return [] }
        rows[0] = clean(rows[0])
        rows = rows.map { $0.count > 180 ? $0.prefix(180) + "…" : $0 }
        if elided > 0 { rows.append("… +\(elided) lines") }
        let text = rows.joined(separator: "\n")
            .replacingOccurrences(of: #"\s*\((?:↓ to manage[^)]*|ctrl\+o to\s+expand)\)"#, with: "", options: .regularExpression)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return [.step(icon: isErrorResult(first) ? errorIcon : subResultIcon, text: text)]
    }

    private static let todoIcons: [Character: String] = [
        "◻": "circle", "☐": "circle", "◼": activeIcon, "▪": activeIcon,
        "✔": "checkmark.circle.fill", "✓": "checkmark.circle.fill", "☒": "checkmark.circle.fill",
    ]

    private static func isErrorResult(_ text: String) -> Bool {
        matches(text, #"^(?:Error\b|ShellError\b|Interrupted\b|Blocked by\b|Exit code [1-9]|Failed\b)"#)
    }

    /// What Claude reloads after compacting ("⎿  Referenced file ../../a.swift"). Narrow panes break the path anywhere,
    /// so the rows are glued back together before the receipt is read.
    static func contextReceipt(lines: [String], at index: Int) -> (text: String, nextIndex: Int)? {
        guard isResultLine(lines[index]) else { return nil }
        let first = resultBody(lines[index])
        guard let verb = ["Referenced file", "Listed directory", "Skills restored", "Read"].first(where: {
            first == $0 || first.hasPrefix($0 + " ")
        }) else { return nil }
        let (rest, next) = collectResult(lines: lines, startIndex: index)
        let rows = ([String(first.dropFirst(verb.count))] + rest).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !rows.isEmpty, rows.count <= 8 else { return nil }

        switch verb {
        case "Skills restored":
            return ("\(verb) \(rows.joined(separator: " "))", next)
        case "Read":
            // "Read 42 lines" and other plain results are not receipts.
            let glued = rows.joined()
            guard let path = capture(glued, #"^(\S+?) ?\(\d+ ?lines?\)$"#), let count = capture(glued, #"\((\d+) ?lines?\)$"#) else { return nil }
            return ("Read \(shortPath(path)) (\(count) \(count == "1" ? "line" : "lines"))", next)
        default:
            return ("\(verb == "Referenced file" ? "Referenced" : "Listed") \(shortPath(rows.joined()))", next)
        }
    }

    /// A phone row fits the end of a path, which is also the part that tells files apart.
    private static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard path.count > 32, parts.count > 2 else { return path }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }

    // MARK: - Diffs

    private static func parseChange(first: String, rest: [String], tool: String?, path: String?) -> ReaderFileChange? {
        guard matches(first, #"^(?:Added|Removed|Wrote|Created|Updated|Edited)\b"#) else { return nil }
        let isPreview = first.hasPrefix("Wrote")
        guard let bodyStart = rest.firstIndex(where: { parseNumberedRow($0, isPreview: isPreview) != nil }) else { return nil }
        let header = ([first] + rest[..<bodyStart].map { $0.trimmingCharacters(in: .whitespaces) }).joined(separator: " ")
        let (rows, hidden) = parseDiffRows(Array(rest[bodyStart...]), isPreview: isPreview)

        // Narrow panes elide the middle of the header path; the result row still spells it out in full.
        let reported = capture(header, #"^Wrote \d+ lines? to (.+)$"#)?.replacingOccurrences(of: " ", with: "")
            ?? capture(header, #"^(?:Created|Updated|Edited) (\S+)"#)
        let resolvedPath = path?.contains("…") == true ? (reported ?? path) : (path ?? reported)
        let added: Int
        if isPreview {
            added = capture(header, #"^Wrote (\d+) "#).flatMap { Int($0) } ?? rows.count
        } else {
            added = capture(header, #"Added (\d+) "#).flatMap { Int($0) }
                ?? capture(header, #"\s\+(\d+)"#).flatMap { Int($0) }
                ?? rows.count { $0.kind == .added }
        }
        let removed = capture(header, #"[Rr]emoved (\d+) "#).flatMap { Int($0) }
            ?? (isPreview ? 0 : rows.count { $0.kind == .removed })
        let isWrite = isPreview || first.hasPrefix("Created")
        return ReaderFileChange(
            verb: isWrite ? "WRITE" : "EDIT",
            path: resolvedPath,
            addedCount: added,
            removedCount: removed,
            lines: rows,
            hiddenLineCount: hidden
        )
    }

    /// Output whose "⏺ Tool(...)" header scrolled off: column-5 rows at the very top of the buffer.
    private static func parseOrphanResult(lines: [String], startIndex: Int) -> (items: [Item], nextIndex: Int)? {
        guard (5..<24).contains(indent(lines[startIndex])), !isResultLine(lines[startIndex]),
              lines[startIndex...].contains(where: { $0.hasPrefix("⏺ ") || $0.hasPrefix("❯") || spinnerText($0) != nil }) else { return nil }
        let (rest, next) = collectResult(lines: lines, startIndex: startIndex)
        let body = [lines[startIndex]] + rest

        let numbered = body.filter { parseNumberedRow($0, isPreview: false) != nil }.count
        if numbered >= 2, let start = body.firstIndex(where: { parseNumberedRow($0, isPreview: false) != nil }) {
            let (rows, hidden) = parseDiffRows(Array(body[start...]), isPreview: false)
            let change = ReaderFileChange(
                verb: "DIFF",
                path: nil,
                addedCount: rows.count { $0.kind == .added },
                removedCount: rows.count { $0.kind == .removed },
                lines: rows,
                hiddenLineCount: hidden
            )
            return ([.change(change)], next)
        }
        let first = body[0].trimmingCharacters(in: .whitespaces)
        let items = interpret(first: first, rest: rest, tool: nil, path: nil)
        return items.isEmpty ? nil : (items, next)
    }

    private static func parseDiffRows(_ body: [String], isPreview: Bool) -> (rows: [ReaderDiffLine], hidden: Int) {
        var rows: [ReaderDiffLine] = []
        var hidden = 0
        var codeColumn = 0
        var gutterColumn: Int?
        var previousRaw = ""
        let wrapWidth = body.map(ReaderFormatter.tableDisplayWidth).max() ?? 0
        for raw in body {
            defer { previousRaw = raw }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let count = hiddenLineCount(trimmed) {
                hidden += count
                continue
            }
            if trimmed == "..." || trimmed == "…" {
                rows.append(ReaderDiffLine(kind: .gap, number: nil, text: ""))
                continue
            }
            // Line numbers are right-aligned, so a wrapped tail that happens to start with a digit
            // sits in a different column than every real row.
            if let parsed = parseNumberedRow(raw, isPreview: isPreview),
               gutterColumn == nil || gutterColumn == parsed.codeColumn {
                rows.append(parsed.line)
                codeColumn = parsed.codeColumn
                gutterColumn = parsed.codeColumn
                continue
            }
            // Hard-wrapped tail of the previous row; added/removed wraps repeat the marker.
            guard let last = rows.last, last.kind != .gap else { continue }
            let marker: Character? = last.kind == .added ? "+" : (last.kind == .removed ? "-" : nil)
            var tail = String(raw.dropFirst(min(max(0, codeColumn - 1), indent(raw))))
            if let marker, tail.first == marker {
                tail.removeFirst()
            } else {
                tail = String(raw.dropFirst(min(codeColumn, indent(raw))))
            }
            // Terminals trim trailing blanks, so a row one or two cells short of the wrap width broke at a space.
            let lost = wrapWidth - ReaderFormatter.tableDisplayWidth(previousRaw)
            // A wide character needs two cells, so one free cell before it proves nothing.
            let blanks = lost + 1 - ReaderFormatter.tableDisplayWidth(String(tail.prefix(1)))
            let pad = (1...2).contains(lost) ? String(repeating: " ", count: max(0, blanks)) : ""
            rows[rows.count - 1] = ReaderDiffLine(kind: last.kind, number: last.number, text: last.text + pad + tail)
        }
        while rows.last?.kind == .gap { rows.removeLast() }
        return (rows, hidden)
    }

    /// Diff row: number, space, marker column (" ", "+", "-"), code. Write previews have no marker column.
    private static func parseNumberedRow(_ raw: String, isPreview: Bool) -> (line: ReaderDiffLine, codeColumn: Int)? {
        let lead = indent(raw)
        guard lead >= 2 else { return nil }
        let content = raw.dropFirst(lead)
        let digits = content.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 7, let number = Int(digits) else { return nil }
        let afterDigits = content.dropFirst(digits.count)
        let gutter = lead + digits.count
        if afterDigits.isEmpty {
            return (ReaderDiffLine(kind: .context, number: number, text: ""), gutter + (isPreview ? 1 : 2))
        }
        guard afterDigits.first == " " else { return nil }
        let rest = afterDigits.dropFirst()
        if isPreview {
            return (ReaderDiffLine(kind: .context, number: number, text: String(rest)), gutter + 1)
        }
        guard let marker = rest.first else {
            return (ReaderDiffLine(kind: .context, number: number, text: ""), gutter + 2)
        }
        let kind: ReaderDiffLine.Kind
        switch marker {
        case "+": kind = .added
        case "-": kind = .removed
        case " ": kind = .context
        default: return nil
        }
        return (ReaderDiffLine(kind: kind, number: number, text: String(rest.dropFirst())), gutter + 2)
    }

    private static func hiddenLineCount(_ row: String) -> Int? {
        capture(row.trimmingCharacters(in: .whitespaces), #"^… \+(\d+) lines?(?: \(.*\))?$"#).flatMap { Int($0) }
    }

    // MARK: - Line helpers

    private static func indent(_ line: String) -> Int { ReaderFormatter.leadingSpaces(line) }
    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
    private static func clean(_ text: String) -> String { ReaderFormatter.cleanStatusStepText(text) }

    private static func isResultLine(_ line: String) -> Bool {
        let column = indent(line)
        return (1...4).contains(column) && line.dropFirst(column).first == "⎿"
    }

    private static func resultBody(_ line: String) -> String {
        String(line.trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    private static func parenthesizedArgument(_ header: String) -> String? {
        guard let open = header.firstIndex(of: "(") else { return nil }
        let inner = header[header.index(after: open)...]
        let end = inner.lastIndex(of: ")") ?? inner.endIndex
        let path = inner[..<end].trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : path
    }

    private static func dedent(_ rows: [String]) -> [String] {
        let base = rows.filter { !isBlank($0) }.map(indent).min() ?? 0
        return rows.map { String($0.dropFirst(min(base, indent($0)))) }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func capture(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
