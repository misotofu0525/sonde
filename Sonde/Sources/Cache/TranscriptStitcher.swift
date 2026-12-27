import Foundation

/// Joins a short live read onto history we already hold.
///
/// A fullscreen agent only exposes one screen while it works; herdr can collect its older history again once it
/// is idle. Without stitching the Reader would shrink to ~50 lines whenever the agent starts working.
enum TranscriptStitcher {
    private static let anchorLength = 5
    private static let anchorSearch = 30
    static let gapLine = "⋯ 中间有一段输出太快没读到，Agent 空闲后会补全"

    /// - Parameter isWorking: the agent is mid-turn, so a screen that shares nothing with the history means
    ///   output scrolled past between two polls. An idle screen without overlap is a new conversation.
    static func merge(previous: String, next: String, isWorking: Bool, maxLines: Int) -> String {
        // Snow and side panels redraw every frame; compared raw, no two reads of the same screen would ever overlap.
        let next = ClaudeScreen.flatten(next)
        let old = ClaudeScreen.separatingSidePanel(lines(ClaudeScreen.flatten(previous))).transcript
        let new = lines(next)
        guard !old.isEmpty, !new.isEmpty else { return next }

        if let join = findJoin(old: old, new: new) ?? findReflowedJoin(old: old, new: new) {
            // Rows before the anchor come from history: the top of a fullscreen view can be a pinned prompt.
            guard join.old > join.new else { return next }
            return tail(Array(old[..<join.old]) + new[join.new...], maxLines)
        }
        guard isWorking else { return next }
        var body = ReaderFormatter.strippingBottomChrome(old)
        // A frozen spinner above the gap would claim the agent is still on that step; its tips and todos go with it.
        if let spinner = body.indices.suffix(14).last(where: { ClaudeTranscriptParser.spinnerText(body[$0]) != nil }),
           body[(spinner + 1)...].allSatisfy({ $0.isEmpty || $0.hasPrefix("  ") }) {
            body.removeSubrange(spinner...)
        }
        while body.last?.isEmpty == true { body.removeLast() }
        guard !body.isEmpty else { return next }
        if body.last != gapLine { body += ["", gapLine, ""] }
        // The screen can start inside a diff or a command's output whose header is part of what was missed.
        let orphans = new.prefix { $0.isEmpty || $0.hasPrefix("     ") }
        return tail(body + new.dropFirst(orphans.count), maxLines)
    }

    /// Position of the same run of distinctive rows in both texts, as close to the top of the new text as possible.
    private static func findJoin(old: [String], new: [String]) -> (old: Int, new: Int)? {
        guard new.count >= anchorLength, old.count >= anchorLength else { return nil }
        for start in 0...min(anchorSearch, new.count - anchorLength) {
            let anchor = Array(new[start..<(start + anchorLength)])
            guard anchor.count(where: isDistinctive) >= 3 else { continue }
            // Latest occurrence: repeated output must join at its most recent copy.
            for index in stride(from: old.count - anchorLength, through: 0, by: -1)
            where old[index] == anchor[0] && Array(old[index..<(index + anchorLength)]) == anchor {
                return (index, start)
            }
        }
        return nil
    }

    /// The same message wrapped at another width (the pane was resized or a side panel opened): compare without spaces.
    private static func findReflowedJoin(old: [String], new: [String]) -> (old: Int, new: Int)? {
        func message(_ rows: [String], at start: Int) -> String? {
            guard rows[start].hasPrefix("⏺ ") else { return nil }
            let end = rows[(start + 1)...].firstIndex { $0.isEmpty } ?? rows.count
            let text = rows[start..<end].joined().filter { !$0.isWhitespace }
            return text.count >= 24 ? text : nil
        }
        for start in new.indices {
            guard let wanted = message(new, at: start) else { continue }
            if let index = old.indices.last(where: { message(old, at: $0) == wanted }) { return (index, start) }
        }
        return nil
    }

    private static func isDistinctive(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 6 && Set(trimmed).count >= 4
    }

    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { line in
            var line = line
            while line.last?.isWhitespace == true { line.removeLast() }
            return line
        }
    }

    private static func tail(_ lines: [String], _ limit: Int) -> String {
        lines.suffix(limit).joined(separator: "\n")
    }
}
