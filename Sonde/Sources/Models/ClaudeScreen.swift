import Foundation

/// Cleans a Claude Code screen before it is stitched onto history or parsed.
///
/// The fullscreen TUI paints things over and beside the transcript that are not part of it: falling snow on the
/// start screen, a plan panel in a right-hand column, and status rows below the prompt box. All of them change the
/// text of otherwise identical rows, so they must go before rows are compared or classified.
enum ClaudeScreen {
    /// Marks rows that came from the right-hand plan panel. Private-use scalar: never appears in real output.
    static let sideRowMarker = "\u{E001}"

    /// Idempotent, and returns text of other CLIs untouched.
    static func flatten(_ raw: String) -> String {
        let hasSnow = raw.contains(snowHint)
        let hasPanel = raw.contains("✕") && raw.contains("│")
        guard hasSnow || hasPanel || raw.contains("❯") else { return raw }
        var lines = raw.components(separatedBy: "\n")
        if hasSnow { lines = strippingSnow(lines) }
        if hasPanel { lines = movingSidePanelBelow(lines) }
        return joiningWrappedStatusRows(lines).joined(separator: "\n")
    }

    // MARK: - Snow

    static let snowHint = "/snow to turn off"
    private static let starFlakes: Set<Character> = ["*", "✻", "✽", "❄", "❅", "❆"]

    /// Snow only falls on the start screen, i.e. above its own "/snow to turn off" hint.
    static func strippingSnow(_ lines: [String]) -> [String] {
        guard let hint = lines.lastIndex(where: isSnowHint) else { return lines }
        var out = lines
        for index in 0...hint {
            out[index] = isSnowHint(lines[index]) ? "" : removingFlakes(lines[index])
        }
        return out
    }

    private static func isSnowHint(_ line: String) -> Bool {
        guard line.contains(snowHint) else { return false }
        return removingFlakes(line).trimmingCharacters(in: .whitespaces) == snowHint
    }

    private static func isBraille(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x2800...0x28FF).contains($0.value) }
    }

    private static func removingFlakes(_ line: String) -> String {
        var cells = Array(line)
        var changed = false
        for index in cells.indices where isBraille(cells[index]) {
            cells[index] = " "
            changed = true
        }
        // "*" and "✻" also start real rows ("✻ Worked for 3s"), so only free-floating ones are flakes.
        for index in cells.indices where starFlakes.contains(cells[index]) {
            let left = cells[..<index].reversed().prefix { $0 == " " }.count
            let right = cells[(index + 1)...].prefix { $0 == " " }.count
            let isAtEnd = index + 1 + right == cells.count
            let isFree = (left == index || left >= 1) && (isAtEnd || right >= 2)
            guard isFree || (left >= 3 && right >= 1) else { continue }
            cells[index] = " "
            changed = true
        }
        guard changed else { return line }
        while cells.last == " " { cells.removeLast() }
        return String(cells)
    }

    // MARK: - Right-hand plan panel

    /// "transcript │ plan" becomes the transcript at its real width, followed by the marked plan rows.
    static func movingSidePanelBelow(_ lines: [String]) -> [String] {
        guard let top = lines.lastIndex(where: { line in
            line.hasSuffix("✕") && line.dropLast().reversed().first { $0 != " " } == "│"
        }), let bar = lines[top].lastIndex(of: "│") else { return lines }
        let column = ReaderFormatter.tableDisplayWidth(String(lines[top][..<bar]))
        guard column >= 20 else { return lines }

        var transcript: [String] = []
        var panel: [String] = []
        var end = top
        while end < lines.count, let (left, right) = split(lines[end], atColumn: column) {
            transcript.append(left)
            if end > top { panel.append(right) }
            end += 1
        }
        // Every row down to the prompt box carries the separator; a table or a stray "│" does not.
        guard transcript.count >= 6, end == lines.count || isRule(lines[end]) else { return lines }

        let below = lines[end...].map { isPlainRule($0) ? String(repeating: "─", count: column) : $0 }
        while panel.last?.isEmpty == true { panel.removeLast() }
        return Array(lines[..<top]) + transcript + below + panel.map { sideRowMarker + $0 }
    }

    private static func split(_ line: String, atColumn column: Int) -> (left: String, right: String)? {
        var width = 0
        var index = line.startIndex
        while index < line.endIndex, width < column {
            width += ReaderFormatter.tableDisplayWidth(String(line[index]))
            index = line.index(after: index)
        }
        guard width == column, index < line.endIndex, line[index] == "│" else { return nil }
        return (trimmingEnd(line[..<index]), trimmingEnd(line[line.index(after: index)...]))
    }

    static func separatingSidePanel(_ lines: [String]) -> (transcript: [String], panel: [String]) {
        guard lines.contains(where: { $0.hasPrefix(sideRowMarker) }) else { return (lines, []) }
        return (
            lines.filter { !$0.hasPrefix(sideRowMarker) },
            lines.filter { $0.hasPrefix(sideRowMarker) }.map { String($0.dropFirst()) }
        )
    }

    // MARK: - Prompt box

    /// The input box at the bottom: rule, "❯ …", rule. The upper rule can carry the session name.
    /// Everything from its upper rule down is chrome, whatever Claude decides to print there.
    static func promptBox(_ lines: [String]) -> (top: Int, bottom: Int)? {
        var bottom = lines.count - 1
        let floor = max(0, lines.count - 40)
        while bottom > floor {
            let line = lines[bottom]
            if line.hasPrefix("⏺") || line.hasPrefix("⎿") || line.hasPrefix("❯") { return nil }
            if isPlainRule(line) { break }
            bottom -= 1
        }
        guard bottom > floor else { return nil }
        for row in stride(from: bottom - 1, through: max(1, bottom - 16), by: -1) {
            if lines[row].hasPrefix("❯") {
                return isRule(lines[row - 1]) ? (row - 1, bottom) : nil
            }
            if isRule(lines[row]) { return nil }
        }
        return nil
    }

    static func isPlainRule(_ line: String) -> Bool {
        let row = trimmingEnd(line[...])
        return row.count >= 20 && row.allSatisfy { $0 == "─" }
    }

    static func isRule(_ line: String) -> Bool {
        isPlainRule(line) || line.range(of: #"^─{4,} \S.{0,80} ─+\s*$"#, options: .regularExpression) != nil
    }

    /// Background agents listed under the prompt box ("◯ Explore  Read calc.py   2s · ↓ 20.2k tokens").
    static func agentRoster(_ lines: [String]) -> [ReaderSubagentItem] {
        guard let box = promptBox(lines) else { return [] }
        var items: [ReaderSubagentItem] = []
        var sawMain = false
        for line in lines[(box.bottom + 1)...] {
            let row = line.trimmingCharacters(in: .whitespaces)
            guard let glyph = row.first, "⏺◯○●◉✔✓✘✗".contains(glyph), row.dropFirst().first == " " else { continue }
            let columns = ReaderFormatter.splitMultiColumns(String(row.dropFirst(2)))
            if columns.first == "main" {
                sawMain = true
                continue
            }
            guard columns.count >= 2 else { continue }
            let status: ReaderSubagentStatus = "✔✓".contains(glyph) ? .completed : ("✘✗".contains(glyph) ? .failed : .running)
            items.append(ReaderSubagentItem(
                id: "roster-\(items.count)-\(columns[1])",
                name: columns[1],
                role: columns[0],
                status: status,
                summary: columns.count > 2 ? columns[2...].joined(separator: " · ") : nil,
                steps: []
            ))
        }
        return sawMain ? items : []
    }

    // MARK: - Narrow panes

    /// Status rows ("✢ Cooking… (label · 17s", "✻ Worked for 7s · done · 1 shell still") wrap to column 0 or 2.
    private static func joiningWrappedStatusRows(_ rawLines: [String]) -> [String] {
        let lines = joiningWrappedSpinners(rawLines)
        guard let width = lines.lazy.filter({ isPlainRule($0) || ClaudeDialogParser.isOverline($0) }).map(\.count).max(), width < 110 else { return lines }
        var out: [String] = []
        for line in lines {
            if let last = out.last, let glyph = last.first, "·✢✳✶✻✽∗*".contains(glyph),
               !line.isEmpty, ReaderFormatter.leadingSpaces(line) <= 2,
               ReaderFormatter.tableDisplayWidth(last) >= width - 24, ReaderFormatter.tableDisplayWidth(last) <= width,
               isOpenStatusRow(last), let first = line.trimmingCharacters(in: .whitespaces).first, !"⏺❯⎿─▔".contains(first) {
                out[out.count - 1] = last + " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                out.append(line)
            }
        }
        return out
    }

    /// The spinner's parenthesis wraps as a unit, so its first row can be as short as "✻ Symbioting… (". The closing
    /// parenthesis says where it ends.
    private static func joiningWrappedSpinners(_ lines: [String]) -> [String] {
        func isUnclosed(_ row: String) -> Bool { row.count { $0 == "(" } > row.count { $0 == ")" } }
        var out: [String] = []
        var index = 0
        while index < lines.count {
            var row = lines[index]
            var next = index + 1
            let opensHere = row.range(of: #"^[·✢✳✶✻✽∗*] \S.*… \("#, options: .regularExpression) != nil && isUnclosed(row)
            let opensBelow = row.range(of: #"^[·✢✳✶✻✽∗*] \S+…$"#, options: .regularExpression) != nil
                && next < lines.count && lines[next].trimmingCharacters(in: .whitespaces).hasPrefix("(")
            if opensHere || opensBelow {
                while next < lines.count, next - index <= 5, next == index + 1 && opensBelow || isUnclosed(row) {
                    let part = lines[next].trimmingCharacters(in: .whitespaces)
                    guard let first = part.first, !"⏺❯⎿─▔".contains(first), ReaderFormatter.leadingSpaces(lines[next]) <= 2 else { break }
                    row += (row.hasSuffix("(") ? "" : " ") + part
                    next += 1
                }
                if !isUnclosed(row), row.hasSuffix(")") {
                    out.append(row)
                    index = next
                    continue
                }
            }
            out.append(lines[index])
            index += 1
        }
        return out
    }

    private static func isOpenStatusRow(_ row: String) -> Bool {
        let opened = row.count { $0 == "(" } > row.count { $0 == ")" }
        return (row.contains("… (") && opened)
            || row.range(of: #"^✻ \S+ for (?:\d+[hms] ?)+· "#, options: .regularExpression) != nil
    }

    private static func trimmingEnd(_ text: Substring) -> String {
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        return String(text)
    }
}
