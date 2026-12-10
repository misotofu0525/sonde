import Foundation

/// Deterministic reducer transforming canonical `sonded` v2 `EdgeSessionEvent` streams into
/// existing Sonde TE `ReaderBlock` arrays with stable IDs and zero TUI scraping heuristics.
struct StructuredSessionReducer: Sendable {
    private enum TimelineItem: Equatable, Sendable {
        case user(itemId: String, text: String, attachments: [EdgePromptAttachment])
        case thinking(itemId: String, text: String)
        case assistant(itemId: String, markdown: String)
        case toolCall(EdgeToolCallEvent)
        case approval(EdgeApprovalRequest)
        case evidence(id: String, bundle: EdgeEvidenceBundle)
        case turnNotice(id: String, kind: ReaderSystemEventKind, title: String, detail: String?)
    }

    private var items: [TimelineItem] = []
    private var userIndexByItemId: [String: Int] = [:]
    private var thinkingIndexByItemId: [String: Int] = [:]
    private var assistantIndexByItemId: [String: Int] = [:]
    private var toolIndexByCallId: [String: Int] = [:]
    private var approvalIndexById: [String: Int] = [:]
    private var previousBlocks: [ReaderBlock] = []

    private(set) var lastSeq: UInt64 = 0
    private(set) var title: String?
    private(set) var status: EdgeSessionStatus = .idle
    private(set) var model: String?
    private(set) var mode: String?
    private(set) var skipPermissions: Bool = false
    private(set) var usage: EdgeSessionUsage?
    private(set) var configOptions: [EdgeConfigOption] = []
    private(set) var commands: [EdgeSlashCommand] = []
    private(set) var pendingApprovals: [EdgeApprovalRequest] = []

    var isWorking: Bool {
        status == .working
    }

    mutating func reset() {
        items.removeAll()
        userIndexByItemId.removeAll()
        thinkingIndexByItemId.removeAll()
        assistantIndexByItemId.removeAll()
        toolIndexByCallId.removeAll()
        approvalIndexById.removeAll()
        previousBlocks.removeAll()
        lastSeq = 0
        pendingApprovals.removeAll()
    }

    mutating func hydrate(detail: EdgeSessionDetail, events: [EdgeSessionEvent], snapshotSeq: UInt64, truncated: Bool) {
        if truncated {
            reset()
        }
        applyDetailMetadata(detail)
        for ev in events {
            _ = apply(ev)
        }
        if snapshotSeq > lastSeq {
            lastSeq = snapshotSeq
        }
    }

    mutating func applyDetailMetadata(_ detail: EdgeSessionDetail) {
        if let t = detail.summary.title, !t.isEmpty { title = t }
        status = detail.summary.status
        if let m = detail.summary.model, !m.isEmpty { model = m }
        if let md = detail.summary.mode, !md.isEmpty { mode = md }
        skipPermissions = detail.summary.skipPermissions
        if let u = detail.summary.usage { usage = u }
        if !detail.configOptions.isEmpty {
            configOptions = detail.configOptions
            if let sp = detail.configOptions.first(where: { $0.id == EdgeConfigOption.skipPermissionsID }) {
                skipPermissions = sp.isTruthyValue
            }
        }
        if !detail.commands.isEmpty { commands = detail.commands }
        if !detail.summary.pendingApprovals.isEmpty {
            for ap in detail.summary.pendingApprovals {
                upsertApproval(ap)
            }
        }
    }

    /// Applies one ordered event. Returns `true` if the event was new (`seq > lastSeq` or `seq == 0`).
    @discardableResult
    mutating func apply(_ event: EdgeSessionEvent) -> Bool {
        if event.seq > 0 {
            if event.seq <= lastSeq {
                return false
            }
            lastSeq = event.seq
        }

        switch event.payload {
        case .userMessage(let itemId, let text, let attachments):
            if let idx = userIndexByItemId[itemId], case .user(_, let existing, let existingAtts) = items[idx] {
                let mergedAtts = attachments.isEmpty ? existingAtts : attachments
                items[idx] = .user(itemId: itemId, text: existing + text, attachments: mergedAtts)
            } else {
                userIndexByItemId[itemId] = items.count
                items.append(.user(itemId: itemId, text: text, attachments: attachments))
            }

        case .thinkingDelta(let itemId, let delta):
            guard !delta.isEmpty else { return true }
            if let idx = thinkingIndexByItemId[itemId], case .thinking(_, let existing) = items[idx] {
                items[idx] = .thinking(itemId: itemId, text: existing + delta)
            } else {
                thinkingIndexByItemId[itemId] = items.count
                items.append(.thinking(itemId: itemId, text: delta))
            }

        case .thinking(let itemId, let text):
            guard !text.isEmpty else { return true }
            if let idx = thinkingIndexByItemId[itemId] {
                items[idx] = .thinking(itemId: itemId, text: text)
            } else {
                thinkingIndexByItemId[itemId] = items.count
                items.append(.thinking(itemId: itemId, text: text))
            }

        case .assistantDelta(let itemId, let delta):
            guard !delta.isEmpty else { return true }
            if let idx = assistantIndexByItemId[itemId], case .assistant(_, let existing) = items[idx] {
                items[idx] = .assistant(itemId: itemId, markdown: existing + delta)
            } else {
                assistantIndexByItemId[itemId] = items.count
                items.append(.assistant(itemId: itemId, markdown: delta))
            }

        case .assistantMessage(let itemId, let text):
            guard !text.isEmpty else { return true }
            if let idx = assistantIndexByItemId[itemId] {
                items[idx] = .assistant(itemId: itemId, markdown: text)
            } else {
                assistantIndexByItemId[itemId] = items.count
                items.append(.assistant(itemId: itemId, markdown: text))
            }

        case .toolCall(let tc):
            if let idx = toolIndexByCallId[tc.callId], case .toolCall(let prev) = items[idx] {
                let merged = EdgeToolCallEvent(
                    callId: tc.callId,
                    kind: tc.kind ?? prev.kind,
                    name: tc.name ?? prev.name,
                    title: (tc.title?.isEmpty == false ? tc.title : prev.title),
                    status: tc.status,
                    input: (tc.input?.isEmpty == false ? tc.input : prev.input),
                    output: (tc.output?.isEmpty == false ? tc.output : prev.output),
                    locations: tc.locations.isEmpty ? prev.locations : tc.locations,
                    diff: tc.diff ?? prev.diff
                )
                items[idx] = .toolCall(merged)
            } else {
                toolIndexByCallId[tc.callId] = items.count
                items.append(.toolCall(tc))
            }

        case .approvalRequested(let req):
            upsertApproval(req)
            status = .blocked

        case .approvalResolved(let approvalId, _, _):
            removeApproval(approvalId)
            if pendingApprovals.isEmpty && status == .blocked {
                status = .working
            }

        case .usageUpdated(let u):
            usage = EdgeSessionUsage(
                usedTokens: u.usedTokens ?? usage?.usedTokens,
                contextWindow: u.contextWindow ?? usage?.contextWindow,
                inputTokens: u.inputTokens ?? usage?.inputTokens,
                outputTokens: u.outputTokens ?? usage?.outputTokens,
                cachedTokens: u.cachedTokens ?? usage?.cachedTokens,
                thoughtTokens: u.thoughtTokens ?? usage?.thoughtTokens
            )

        case .sessionMeta(let meta):
            if let t = meta.title, !t.isEmpty { title = t }
            if let st = meta.status {
                if pendingApprovals.isEmpty || st == .blocked {
                    status = st
                }
            }
            if let m = meta.model, !m.isEmpty { model = m }
            if let md = meta.mode, !md.isEmpty { mode = md }
            if let sp = meta.skipPermissions { skipPermissions = sp }
            if let opts = meta.configOptions, !opts.isEmpty {
                configOptions = opts
                for o in opts {
                    if o.category == "model", !o.currentValue.isEmpty { model = o.currentValue }
                    if o.category == "mode", !o.currentValue.isEmpty { mode = o.currentValue }
                    if o.id == EdgeConfigOption.skipPermissionsID { skipPermissions = o.isTruthyValue }
                }
            }
            if let cmds = meta.commands, !cmds.isEmpty {
                commands = cmds
            }

        case .turnCompleted(let stopReason, let errMsg, let turnUsage):
            clearAllApprovals()
            if let u = turnUsage {
                usage = EdgeSessionUsage(
                    usedTokens: u.usedTokens ?? usage?.usedTokens,
                    contextWindow: u.contextWindow ?? usage?.contextWindow,
                    inputTokens: u.inputTokens ?? usage?.inputTokens,
                    outputTokens: u.outputTokens ?? usage?.outputTokens,
                    cachedTokens: u.cachedTokens ?? usage?.cachedTokens,
                    thoughtTokens: u.thoughtTokens ?? usage?.thoughtTokens
                )
            }
            switch stopReason {
            case "error":
                status = .error
                items.append(.turnNotice(
                    id: "err-\(event.seq)",
                    kind: .callout,
                    title: "Turn failed",
                    detail: errMsg?.isEmpty == false ? errMsg : "Unknown error"
                ))
            case "cancelled":
                status = .idle
                items.append(.turnNotice(
                    id: "cancel-\(event.seq)",
                    kind: .commandReceipt,
                    title: "已中断当前轮次",
                    detail: nil
                ))
            default:
                status = .done
            }

        case .evidenceAttached(let bundle):
            items.append(.evidence(id: "ev-\(event.seq)", bundle: bundle))

        case .unknown:
            break
        }

        return true
    }

    // MARK: - Block Projection

    mutating func renderBlocks() -> [ReaderBlock] {
        var rawBlocks: [ReaderBlock] = []
        var nextTempID = 0
        func nextID() -> Int {
            defer { nextTempID += 1 }
            return nextTempID
        }

        var pendingSteps: [ReaderStatusStep] = []
        func flushSteps() {
            guard !pendingSteps.isEmpty else { return }
            rawBlocks.append(.statusGroup(id: nextID(), steps: pendingSteps))
            pendingSteps.removeAll(keepingCapacity: true)
        }

        for item in items {
            switch item {
            case .user(_, let text, let attachments):
                flushSteps()
                var display = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !attachments.isEmpty {
                    let names = attachments.map { URL(fileURLWithPath: $0.path).lastPathComponent }.joined(separator: ", ")
                    display = display.isEmpty ? "[\(names)]" : "\(display)\n\n[\(names)]"
                }
                if !display.isEmpty {
                    rawBlocks.append(.userPrompt(id: nextID(), text: display))
                }

            case .thinking(_, let text):
                let collapsed = Self.summarizeThinking(text)
                if !collapsed.isEmpty {
                    pendingSteps.append(ReaderStatusStep(
                        id: pendingSteps.count,
                        icon: status == .working ? "ellipsis.circle" : "circle.fill",
                        text: "Thought · \(collapsed)"
                    ))
                }

            case .toolCall(let tc):
                if let diff = tc.diff {
                    flushSteps()
                    rawBlocks.append(.fileChange(id: nextID(), change: Self.makeFileChange(from: diff, verb: tc.kind == "edit" ? "EDIT" : "DIFF")))
                } else {
                    let icon: String = switch tc.status.lowercased() {
                    case "completed", "done", "success": "circle.fill"
                    case "failed", "error": "xmark.circle.fill"
                    case "pending": "exclamationmark.triangle.fill"
                    default: "ellipsis.circle"
                    }
                    let summary = Self.formatToolStep(tc)
                    pendingSteps.append(ReaderStatusStep(id: pendingSteps.count, icon: icon, text: summary))
                    if let output = Self.compactToolOutput(tc.output), !output.isEmpty {
                        pendingSteps.append(ReaderStatusStep(
                            id: pendingSteps.count,
                            icon: ClaudeTranscriptParser.subResultIcon,
                            text: output
                        ))
                    }
                }

            case .assistant(_, let markdown):
                flushSteps()
                let parsed = Self.parseMarkdownBlocks(markdown, nextID: nextID)
                rawBlocks.append(contentsOf: parsed)

            case .approval(let req):
                flushSteps()
                if let diff = req.diff {
                    rawBlocks.append(.fileChange(id: nextID(), change: Self.makeFileChange(from: diff, verb: "DIFF")))
                }
                rawBlocks.append(.interactivePanel(id: nextID(), panel: Self.makeApprovalPanel(req)))

            case .evidence(_, let bundle):
                flushSteps()
                rawBlocks.append(Self.makeEvidenceBlock(bundle, nextID: nextID))

            case .turnNotice(_, let kind, let title, let detail):
                flushSteps()
                rawBlocks.append(.systemEvent(id: nextID(), event: ReaderSystemEvent(kind: kind, title: title, detail: detail)))
            }
        }

        if status == .working && pendingApprovals.isEmpty {
            let alreadyHasActiveStep = pendingSteps.contains(where: { $0.icon == "ellipsis.circle" })
            if !alreadyHasActiveStep {
                pendingSteps.append(ReaderStatusStep(id: pendingSteps.count, icon: "ellipsis.circle", text: "Working…"))
            }
        }
        flushSteps()

        let reconciled = previousBlocks.isEmpty
            ? rawBlocks
            : ReaderStreamReconciler.reconcile(previous: previousBlocks, next: rawBlocks).blocks
        previousBlocks = reconciled
        return reconciled
    }

    /// Plain text concatenation used by `LinkDetector` and `ImagePathDetector` so native v2 sessions
    /// automatically surface `localhost` WebView previews and clickable file/image artifacts.
    var plainTextForDetection: String {
        var parts: [String] = []
        for item in items {
            switch item {
            case .user(_, let text, let atts):
                if !text.isEmpty { parts.append(text) }
                for a in atts { parts.append(a.path) }
            case .assistant(_, let md):
                parts.append(md)
            case .toolCall(let tc):
                if let out = tc.output, !out.isEmpty { parts.append(out) }
                for loc in tc.locations { parts.append(loc) }
                if let diff = tc.diff { parts.append(diff.path) }
            case .evidence(_, let bundle):
                parts.append(contentsOf: bundle.previewURLs)
                parts.append(contentsOf: bundle.artifacts.map(\.path))
            case .thinking, .approval, .turnNotice:
                break
            }
        }
        return parts.joined(separator: "\n")
    }

    // MARK: - Approval Helpers

    private mutating func upsertApproval(_ req: EdgeApprovalRequest) {
        if let idx = pendingApprovals.firstIndex(where: { $0.approvalId == req.approvalId }) {
            pendingApprovals[idx] = req
        } else {
            pendingApprovals.append(req)
        }
        if let idx = approvalIndexById[req.approvalId], idx < items.count {
            items[idx] = .approval(req)
        } else {
            approvalIndexById[req.approvalId] = items.count
            items.append(.approval(req))
        }
    }

    private mutating func removeApproval(_ approvalId: String) {
        pendingApprovals.removeAll(where: { $0.approvalId == approvalId })
        if let idx = approvalIndexById.removeValue(forKey: approvalId), idx < items.count {
            items.remove(at: idx)
            rebuildIndices()
        }
    }

    private mutating func clearAllApprovals() {
        guard !pendingApprovals.isEmpty || !approvalIndexById.isEmpty else { return }
        pendingApprovals.removeAll()
        approvalIndexById.removeAll()
        items.removeAll { item in
            if case .approval = item { return true }
            return false
        }
        rebuildIndices()
    }

    private mutating func rebuildIndices() {
        userIndexByItemId.removeAll()
        thinkingIndexByItemId.removeAll()
        assistantIndexByItemId.removeAll()
        toolIndexByCallId.removeAll()
        approvalIndexById.removeAll()
        for (i, item) in items.enumerated() {
            switch item {
            case .user(let id, _, _): userIndexByItemId[id] = i
            case .thinking(let id, _): thinkingIndexByItemId[id] = i
            case .assistant(let id, _): assistantIndexByItemId[id] = i
            case .toolCall(let tc): toolIndexByCallId[tc.callId] = i
            case .approval(let ap): approvalIndexById[ap.approvalId] = i
            case .evidence, .turnNotice: break
            }
        }
    }

    // MARK: - Native Diff, Approval Panel, Evidence & Markdown Conversion

    static func makeFileChange(from diff: EdgeDiffContent, verb: String) -> ReaderFileChange {
        let oldLines = (diff.oldText ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = (diff.newText ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        let hasOld = !(diff.oldText ?? "").isEmpty
        let hasNew = !(diff.newText ?? "").isEmpty

        var resultLines: [ReaderDiffLine] = []
        var added = 0
        var removed = 0

        if !hasOld && hasNew {
            for (idx, line) in newLines.enumerated() {
                resultLines.append(ReaderDiffLine(kind: .added, number: idx + 1, text: line))
                added += 1
            }
        } else if hasOld && !hasNew {
            for (idx, line) in oldLines.enumerated() {
                resultLines.append(ReaderDiffLine(kind: .removed, number: idx + 1, text: line))
                removed += 1
            }
        } else {
            // Compute clean common prefix / suffix trim so focused edits show crisp context + removed + added lines.
            var prefix = 0
            while prefix < oldLines.count && prefix < newLines.count && oldLines[prefix] == newLines[prefix] {
                prefix += 1
            }
            var oldEnd = oldLines.count
            var newEnd = newLines.count
            while oldEnd > prefix && newEnd > prefix && oldLines[oldEnd - 1] == newLines[newEnd - 1] {
                oldEnd -= 1
                newEnd -= 1
            }

            let ctxStart = max(0, prefix - 2)
            if ctxStart > 0 {
                resultLines.append(ReaderDiffLine(kind: .gap, number: nil, text: "…"))
            }
            for i in ctxStart..<prefix {
                resultLines.append(ReaderDiffLine(kind: .context, number: i + 1, text: oldLines[i]))
            }
            for i in prefix..<oldEnd {
                resultLines.append(ReaderDiffLine(kind: .removed, number: i + 1, text: oldLines[i]))
                removed += 1
            }
            for i in prefix..<newEnd {
                resultLines.append(ReaderDiffLine(kind: .added, number: i + 1, text: newLines[i]))
                added += 1
            }
            let ctxEnd = min(newLines.count, newEnd + 2)
            for i in newEnd..<ctxEnd {
                resultLines.append(ReaderDiffLine(kind: .context, number: i + 1, text: newLines[i]))
            }
            if ctxEnd < newLines.count {
                resultLines.append(ReaderDiffLine(kind: .gap, number: nil, text: "…"))
            }
        }

        let maxVisible = 60
        let hidden = max(0, resultLines.count - maxVisible)
        let visible = hidden > 0 ? Array(resultLines.prefix(maxVisible)) : resultLines
        return ReaderFileChange(
            verb: hasOld ? verb : "WRITE",
            path: diff.path,
            addedCount: added,
            removedCount: removed,
            lines: visible,
            hiddenLineCount: hidden
        )
    }

    static func makeApprovalPanel(_ req: EdgeApprovalRequest) -> ReaderInteractivePanel {
        let actions: [ReaderInteractiveAction] = req.options.enumerated().map { idx, opt in
            let isAllow = (opt.kind ?? "").lowercased().contains("allow")
                || opt.id.lowercased() == "allow"
                || opt.id.lowercased() == "accept"
            return ReaderInteractiveAction(
                id: "\(req.approvalId):\(opt.id):\(idx)",
                label: opt.label.uppercased(),
                keyName: EdgeV2ApprovalKey.encode(approvalId: req.approvalId, optionId: opt.id),
                isPrimary: isAllow
            )
        }
        var bodyLines: [String] = []
        if let detail = req.detail, !detail.isEmpty {
            bodyLines.append(detail)
        }
        return ReaderInteractivePanel(
            kind: .approval,
            title: req.title,
            subtitle: req.kind?.uppercased(),
            searchQuery: nil,
            tabs: [],
            metadata: [],
            commandPreview: req.commandPreview,
            options: [],
            slider: nil,
            bodyLines: bodyLines,
            footerHint: "SONDE NATIVE APPROVAL",
            actions: actions,
            hasCursorNavigation: false
        )
    }

    private static func makeEvidenceBlock(_ bundle: EdgeEvidenceBundle, nextID: () -> Int) -> ReaderBlock {
        var kvs: [ReaderKeyValue] = []
        for check in bundle.checks {
            kvs.append(ReaderKeyValue(
                id: "chk:\(check.name)",
                key: check.name,
                value: check.summary ?? (check.passed ? "PASS" : "FAIL"),
                status: check.passed ? .completed : .failed
            ))
        }
        if let diffSum = bundle.diffSummary, !diffSum.isEmpty {
            kvs.append(ReaderKeyValue(id: "diff", key: "DIFF", value: diffSum, status: nil))
        }
        for url in bundle.previewURLs {
            kvs.append(ReaderKeyValue(id: "url:\(url)", key: "PREVIEW", value: url, status: .completed))
        }
        let section = ReaderMetricSection(id: "evidence", title: nil, subtitle: nil, bars: [], keyValues: kvs)
        let panel = ReaderMetricPanel(
            title: bundle.title,
            subtitle: bundle.status.uppercased(),
            tabs: [],
            sections: [section],
            footnote: bundle.artifacts.isEmpty ? nil : "\(bundle.artifacts.count) artifact(s) attached",
            modalActions: []
        )
        return .metricPanel(id: nextID(), panel: panel)
    }

    private static func summarizeThinking(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let singleLine = trimmed
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        if singleLine.count <= 110 { return singleLine }
        return String(singleLine.prefix(108)) + "…"
    }

    private static func formatToolStep(_ tc: EdgeToolCallEvent) -> String {
        let title = tc.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = tc.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = !title.isEmpty ? title : (!name.isEmpty ? name : "Tool")
        if let kind = tc.kind, !kind.isEmpty, !label.lowercased().hasPrefix(kind.lowercased()) {
            return "\(kind.uppercased()) · \(label)"
        }
        return label
    }

    private static func compactToolOutput(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let preview = lines.prefix(3).joined(separator: "\n")
        if lines.count > 3 {
            return preview + "\n… (+\(lines.count - 3) lines)"
        }
        return preview
    }

    // MARK: - Deterministic Pure Markdown Block Parser (No TUI Scraping)

    static func parseMarkdownBlocks(_ markdown: String, nextID: () -> Int) -> [ReaderBlock] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [ReaderBlock] = []
        var i = 0

        var paragraphLines: [String] = []
        func flushParagraph() {
            let joined = paragraphLines
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphLines.removeAll(keepingCapacity: true)
            if !joined.isEmpty {
                blocks.append(.paragraph(id: nextID(), text: joined))
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Blank line terminates paragraph
            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // 2. Fenced code block (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let fenceChar = trimmed.first!
                let fencePrefix = String(repeating: fenceChar, count: 3)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fencePrefix) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(id: nextID(), text: codeLines.joined(separator: "\n")))
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let (level, headingText) = parseATXHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(id: nextID(), level: level, text: headingText))
                i += 1
                continue
            }

            // 4. Horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider(id: nextID()))
                i += 1
                continue
            }

            // 5. GFM Pipe Table (header row + separator row `| --- | --- |` + body rows)
            if i + 1 < lines.count,
               let headers = parsePipeTableRow(trimmed),
               isPipeTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces), expectedColumns: headers.count) {
                flushParagraph()
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, let cells = parsePipeTableRow(rowLine) else { break }
                    var padded = cells
                    while padded.count < headers.count { padded.append("") }
                    if padded.count > headers.count { padded = Array(padded.prefix(headers.count)) }
                    rows.append(padded)
                    i += 1
                }
                blocks.append(.table(id: nextID(), headers: headers, rows: rows))
                continue
            }

            // 6. Blockquote (`> ...`)
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let ql = lines[i].trimmingCharacters(in: .whitespaces)
                    guard ql.hasPrefix(">") else { break }
                    var body = String(ql.dropFirst())
                    if body.hasPrefix(" ") { body.removeFirst() }
                    quoteLines.append(body)
                    i += 1
                }
                let qText = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !qText.isEmpty {
                    blocks.append(.blockquote(id: nextID(), text: qText))
                }
                continue
            }

            // 7. Unordered / ordered list item
            if let (indent, marker, text) = parseListItem(line) {
                flushParagraph()
                blocks.append(.bulletItem(id: nextID(), marker: marker, indentLevel: indent, text: text))
                i += 1
                continue
            }

            // 8. Normal paragraph line
            paragraphLines.append(line)
            i += 1
        }
        flushParagraph()

        return blocks
    }

    private static func parseATXHeading(_ trimmed: String) -> (Int, String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes), trimmed.count > hashes else { return nil }
        let after = trimmed.dropFirst(hashes)
        guard after.first == " " || after.first == "\t" else { return nil }
        let text = after.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes, text)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " && $0 != "\t" }
        guard stripped.count >= 3, let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parsePipeTableRow(_ trimmed: String) -> [String]? {
        guard trimmed.contains("|") else { return nil }
        var body = trimmed
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") && !body.hasSuffix("\\|") { body.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in body {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells.count >= 2 ? cells : nil
    }

    private static func isPipeTableSeparator(_ trimmed: String, expectedColumns: Int) -> Bool {
        guard let cells = parsePipeTableRow(trimmed), cells.count >= 2 else { return false }
        guard abs(cells.count - expectedColumns) <= 1 else { return false }
        return cells.allSatisfy { cell in
            let s = cell.trimmingCharacters(in: .whitespaces)
            guard s.count >= 1 else { return false }
            let core = s.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return core.count >= 1 && core.allSatisfy { $0 == "-" }
        }
    }

    private static func parseListItem(_ line: String) -> (indentLevel: Int, marker: String, text: String)? {
        var spaces = 0
        for ch in line {
            if ch == " " { spaces += 1 }
            else if ch == "\t" { spaces += 2 }
            else { break }
        }
        let rest = String(line.dropFirst(line.prefix(while: { $0 == " " || $0 == "\t" }).count))
        let indent = min(3, spaces / 2)

        for bullet in ["- ", "* ", "+ "] {
            if rest.hasPrefix(bullet) {
                let text = String(rest.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    return (indent, "•", text)
                }
            }
        }

        // Ordered list `1. foo` or `1) foo`
        let digits = rest.prefix(while: { $0.isNumber })
        if !digits.isEmpty && digits.count <= 3 {
            let afterDigits = rest.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                let text = String(afterDigits.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    return (indent, "\(digits).", text)
                }
            }
        }
        return nil
    }
}
