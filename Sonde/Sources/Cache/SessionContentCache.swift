import Foundation

struct SessionCacheKey: Hashable, Codable, Sendable {
    let machineID: UUID
    let paneID: String

    var diskKey: ProtectedDiskStore.Key { .init(scope: machineID, name: paneID) }
}

/// Raw pane text is what gets persisted: blocks are derived again by whatever formatter version is running.
struct CachedSessionRecord: Codable, Equatable, Sendable {
    /// Agent session (or terminal) the text belongs to; a different one in the same pane invalidates the record.
    var identity: String?
    var rawText: String
    var checksum: String?
    var lineWindow: Int
    var stateSeq: Int?
    var capturedAt: Date
}

/// Reading position and expanded cards of one session. Memory only.
@MainActor
final class ReaderViewState {
    struct Anchor: Equatable {
        let blockID: Int
        /// Distance from the visible top edge to the block's top.
        let offset: CGFloat
    }

    var anchor: Anchor?
    var isNearBottom = true
    var expandedSections: [Int: Set<String>] = [:]
}

enum SessionPreviewKind: String, Codable, Equatable, Sendable {
    case attention
    case command
    case prose
}

/// Compact preview of what a session is doing or last finished, surfaced on home cards and the multitasking deck.
struct SessionPreviewSummary: Codable, Equatable, Sendable {
    var topicPrompt: String?
    var lastUserPrompt: String?
    var latestActivity: String?
    var latestAssistantText: String?
    var previewSnippets: [String]
    var previewKind: SessionPreviewKind
    var sessionIdentity: String?
    var capturedAt: Date
    var stateSeq: Int?

    init(
        topicPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        latestActivity: String? = nil,
        latestAssistantText: String? = nil,
        previewSnippets: [String] = [],
        previewKind: SessionPreviewKind = .prose,
        sessionIdentity: String? = nil,
        capturedAt: Date,
        stateSeq: Int? = nil
    ) {
        self.topicPrompt = topicPrompt
        self.lastUserPrompt = lastUserPrompt
        self.latestActivity = latestActivity
        self.latestAssistantText = latestAssistantText
        self.previewSnippets = previewSnippets
        self.previewKind = previewKind
        self.sessionIdentity = sessionIdentity
        self.capturedAt = capturedAt
        self.stateSeq = stateSeq
    }

    func resolvedPreview(status: HerdrAgentStatus, agentMessage: String?) -> String? {
        let cleanMsg = Self.compactLine(agentMessage)
        switch status {
        case .blocked:
            if let cleanMsg { return cleanMsg }
            if let latestActivity { return latestActivity }
            if let latestAssistantText { return latestAssistantText }
            return lastUserPrompt.map { "你：\($0)" }
        case .working:
            if let latestActivity { return latestActivity }
            if let cleanMsg { return cleanMsg }
            if let latestAssistantText { return latestAssistantText }
            return lastUserPrompt.map { "你：\($0)" }
        case .done, .idle, .unknown:
            if let cleanMsg { return cleanMsg }
            if let latestAssistantText { return latestAssistantText }
            if let latestActivity { return latestActivity }
            return lastUserPrompt.map { "你：\($0)" }
        }
    }

    /// Preserves previously discovered topic/prompt when a shallow `--source visible` peek
    /// no longer includes the scrolled-off user prompt from the same conversation.
    func mergingStickyTopic(from previous: SessionPreviewSummary?) -> SessionPreviewSummary {
        guard let previous else { return self }
        if let lhs = sessionIdentity, let rhs = previous.sessionIdentity, lhs != rhs {
            return self
        }
        var copy = self
        if copy.topicPrompt == nil {
            copy.topicPrompt = previous.topicPrompt
        }
        if copy.lastUserPrompt == nil {
            copy.lastUserPrompt = previous.lastUserPrompt
        }
        return copy
    }

    static func extract(
        from blocks: [ReaderBlock],
        capturedAt: Date,
        stateSeq: Int? = nil,
        sessionIdentity: String? = nil
    ) -> SessionPreviewSummary {
        var lastPrompt: String?
        var latestActivity: String?
        var latestAssistant: String?
        var detectedKind: SessionPreviewKind = .prose
        var snippets: [String] = []

        for block in blocks.reversed() {
            if lastPrompt == nil, case .userPrompt(_, let text) = block {
                lastPrompt = compactLine(text)
            }
            if latestActivity == nil {
                if let text = activityText(from: block) {
                    latestActivity = text
                    detectedKind = kindForBlock(block)
                }
            }
            if latestAssistant == nil {
                latestAssistant = assistantText(from: block)
            }
            if snippets.count < 4, let line = snippetLine(from: block) {
                if snippets.last != line {
                    snippets.append(line)
                }
            }
            if lastPrompt != nil && latestActivity != nil && latestAssistant != nil && snippets.count >= 4 {
                break
            }
        }

        let topic = extractTopicPrompt(from: blocks)

        return SessionPreviewSummary(
            topicPrompt: topic,
            lastUserPrompt: lastPrompt,
            latestActivity: latestActivity,
            latestAssistantText: latestAssistant,
            previewSnippets: Array(snippets.reversed()),
            previewKind: detectedKind,
            sessionIdentity: sessionIdentity,
            capturedAt: capturedAt,
            stateSeq: stateSeq
        )
    }

    /// Picks the most recent substantive user prompt as a crisp task title, skipping trivial acks and slash commands.
    static func extractTopicPrompt(from blocks: [ReaderBlock]) -> String? {
        var fallbackPrompt: String?
        for block in blocks.reversed() {
            guard case .userPrompt(_, let rawText) = block else { continue }
            guard let cleaned = cleanPromptForTitle(rawText) else { continue }
            if fallbackPrompt == nil {
                fallbackPrompt = cleaned
            }
            if !isTrivialAckPrompt(cleaned) {
                return truncateTitle(cleaned, maxLength: 30)
            }
        }
        return fallbackPrompt.map { truncateTitle($0, maxLength: 30) }
    }

    private static func cleanPromptForTitle(_ raw: String) -> String? {
        var line = compactLine(raw, maxLength: 140) ?? ""
        guard !line.isEmpty else { return nil }
        // Strip leading attachment markers like `[Image #1]` or `[File #2]`.
        while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
            let tag = line[line.startIndex...close].lowercased()
            if tag.contains("image") || tag.contains("file") || tag.contains("pasted") {
                line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        guard !line.isEmpty else { return nil }
        // Skip bare CLI slash commands (`/model`, `/status`, `/clear`, etc.)
        if line.hasPrefix("/") {
            let tokens = line.split(whereSeparator: \.isWhitespace)
            if tokens.count <= 2 { return nil }
        }
        return line
    }

    private static func isTrivialAckPrompt(_ text: String) -> Bool {
        let stripped = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?.，,~～…"))
            .lowercased()
        if stripped.isEmpty { return true }
        let trivialSet: Set<String> = [
            "好", "好的", "好啊", "好呀", "行", "可以", "没问题", "同意", "确认", "确定",
            "继续", "开始", "开干", "开干吧", "开始吧", "继续吧", "做吧", "写吧", "改吧",
            "收到", "嗯", "嗯嗯", "谢谢", "感谢", "是", "对", "是的", "否", "不", "不要", "取消",
            "ok", "okay", "yes", "yep", "yeah", "y", "no", "n", "go", "continue", "proceed",
            "approved", "approve", "lgtm", "thanks", "thx", "done", "ship it", "do it",
            "1", "2", "3", "4"
        ]
        if trivialSet.contains(stripped) { return true }
        // Very short 1–3 ASCII/digit replies without meaningful words
        if stripped.count <= 2 { return true }
        return false
    }

    private static func truncateTitle(_ text: String, maxLength: Int) -> String {
        if text.count <= maxLength { return text }
        let prefix = String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "…"
    }

    private static func kindForBlock(_ block: ReaderBlock) -> SessionPreviewKind {
        switch block {
        case .interactivePanel: .attention
        case .statusGroup, .fileChange, .codeBlock, .subagentGroup: .command
        default: .prose
        }
    }

    private static func snippetLine(from block: ReaderBlock) -> String? {
        switch block {
        case .interactivePanel(_, let panel):
            let question = panel.kind == .question ? compactLine(panel.subtitle, maxLength: 88) : nil
            let head = question ?? compactLine(panel.title, maxLength: 88) ?? compactLine(panel.subtitle, maxLength: 88)
            return head.map { "● 等待确认：\($0)" }
        case .statusGroup(_, let steps):
            let headline = steps.last { $0.icon != ClaudeTranscriptParser.subResultIcon } ?? steps.last
            return compactLine(headline?.text, maxLength: 88).map { "▸ \($0)" }
        case .fileChange(_, let change):
            let name = change.path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "文件"
            return "✎ \(name) (+\(change.addedCount) −\(change.removedCount))"
        case .codeBlock(_, let code):
            let first = compactLine(code, maxLength: 76)
            return first.map { "[CODE] \($0)" }
        case .paragraph(_, let text):
            return compactLine(text, maxLength: 96)
        case .blockquote(_, let text):
            return compactLine(text, maxLength: 96)
        case .bulletItem(_, _, _, let text):
            return compactLine(text, maxLength: 96).map { "• \($0)" }
        case .heading(_, _, let text):
            return compactLine(text, maxLength: 84)
        case .systemEvent(_, let event):
            return compactLine(event.title, maxLength: 88) ?? compactLine(event.detail, maxLength: 88)
        default:
            return nil
        }
    }

    private static func activityText(from block: ReaderBlock) -> String? {
        switch block {
        case .interactivePanel(_, let panel):
            let question = panel.kind == .question ? compactLine(panel.subtitle) : nil
            let head = question ?? compactLine(panel.title) ?? compactLine(panel.subtitle)
            return head.map { "等待确认 · \($0)" } ?? "等待确认操作"
        case .statusGroup(_, let steps):
            let headline = steps.last { $0.icon != ClaudeTranscriptParser.subResultIcon && $0.icon != "xmark.circle.fill" } ?? steps.last
            return compactLine(headline?.text)
        case .fileChange(_, let change):
            let name = change.path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "文件"
            return "修改 \(name) (+\(change.addedCount) −\(change.removedCount))"
        case .subagentGroup(_, let agents):
            if let active = agents.last {
                return compactLine("子任务 · \(active.name)")
            }
            return nil
        case .paragraph(_, let text):
            return compactLine(text)
        case .blockquote(_, let text):
            return compactLine(text)
        case .bulletItem(_, _, _, let text):
            return compactLine(text)
        case .heading(_, _, let text):
            return compactLine(text)
        case .systemEvent(_, let event):
            return compactLine(event.title) ?? compactLine(event.detail)
        default:
            return nil
        }
    }

    private static func assistantText(from block: ReaderBlock) -> String? {
        switch block {
        case .paragraph(_, let text):
            return compactLine(text)
        case .blockquote(_, let text):
            return compactLine(text)
        case .bulletItem(_, _, _, let text):
            return compactLine(text)
        case .heading(_, _, let text):
            return compactLine(text)
        case .fileChange(_, let change):
            let name = change.path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "文件"
            return "修改 \(name) (+\(change.addedCount) −\(change.removedCount))"
        case .systemEvent(_, let event):
            return compactLine(event.detail) ?? compactLine(event.title)
        default:
            return nil
        }
    }

    static func compactLine(_ raw: String?, maxLength: Int = 110) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !collapsed.isEmpty else { return nil }
        let stripped = collapsed
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        if stripped.count <= maxLength { return stripped }
        return String(stripped.prefix(maxLength - 1)) + "…"
    }
}

enum SessionRelativeAge {
    static func label(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}

/// Session content, tier 1 (memory) over tier 2 (`ProtectedDiskStore`).
@MainActor
@Observable
final class SessionContentCache {
    final class Entry {
        var record: CachedSessionRecord
        var blocks: [ReaderBlock]

        init(record: CachedSessionRecord, blocks: [ReaderBlock]) {
            self.record = record
            self.blocks = blocks
        }
    }

    static let persistDefaultsKey = "sonde.persistSessions"
    private static let recentsDefaultsKey = "sonde.recentSessions"
    private static let summariesFileName = "summaries_cache.json"
    private static let memoryLimit = 8
    private static let maxPersistedCharacters = 1_500_000

    /// Lightweight per-session summaries observed by `InboxView` and the channel drawer.
    private(set) var summaries: [SessionCacheKey: SessionPreviewSummary] = [:]

    @ObservationIgnored private let disk: ProtectedDiskStore
    @ObservationIgnored private let summariesDirectory: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var entries: [SessionCacheKey: Entry] = [:]
    @ObservationIgnored private var usage: [SessionCacheKey] = []
    @ObservationIgnored private var viewStates: [SessionCacheKey: (identity: String?, state: ReaderViewState)] = [:]
    @ObservationIgnored private var pendingWrites: [SessionCacheKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingSummarySaveTask: Task<Void, Never>?
    /// Session currently on screen; its controller is the only writer.
    @ObservationIgnored private(set) var activeKey: SessionCacheKey?

    init(disk: ProtectedDiskStore, summariesDirectory: URL? = nil, defaults: UserDefaults = .standard) {
        self.disk = disk
        self.summariesDirectory = summariesDirectory
        self.defaults = defaults
        loadPersistedSummaries()
    }

    var isPersistenceEnabled: Bool {
        defaults.object(forKey: Self.persistDefaultsKey) as? Bool ?? true
    }

    /// Most recently opened sessions, newest first.
    var recentKeys: [SessionCacheKey] {
        guard let data = defaults.data(forKey: Self.recentsDefaultsKey) else { return [] }
        return (try? JSONDecoder().decode([SessionCacheKey].self, from: data)) ?? []
    }

    func markClosed(_ key: SessionCacheKey) {
        if activeKey == key { activeKey = nil }
    }

    func markOpened(_ key: SessionCacheKey) {
        activeKey = key
        let next = Array(([key] + recentKeys.filter { $0 != key }).prefix(6))
        defaults.set(try? JSONEncoder().encode(next), forKey: Self.recentsDefaultsKey)
    }

    // MARK: - Read

    func memoryEntry(for key: SessionCacheKey, identity: String?) -> Entry? {
        guard let entry = entries[key] else { return nil }
        guard Self.matches(entry.record.identity, identity) else {
            evict(key)
            return nil
        }
        touch(key)
        return entry
    }

    /// Falls through to disk and decodes + formats off the main thread.
    func load(_ key: SessionCacheKey, identity: String?) async -> Entry? {
        if let entry = memoryEntry(for: key, identity: identity) { return entry }
        guard isPersistenceEnabled,
              let data = await disk.data(for: key.diskKey) else { return nil }
        let decoded: CachedSessionRecord? = await Task.detached(priority: .userInitiated) {
            try? JSONDecoder().decode(CachedSessionRecord.self, from: data)
        }.value
        guard let record = decoded else { return nil }
        guard Self.matches(record.identity, identity) else {
            await disk.remove(key.diskKey)
            return nil
        }
        let raw = record.rawText
        let blocks = await Task.detached(priority: .userInitiated) { ReaderFormatter.format(raw) }.value
        // A live read may have landed while we were formatting.
        if let entry = entries[key] { return entry }
        return insert(record: record, blocks: blocks, for: key)
    }

    /// Brings recent sessions into memory at launch so opening one has content on its first frame. Whose
    /// conversation it is gets checked when the session is opened.
    func warmRecents() async {
        for key in recentKeys { _ = await load(key, identity: nil) }
    }

    // MARK: - Write

    /// Updates memory now; disk follows after a short quiet period because streaming changes every poll.
    func store(
        _ record: CachedSessionRecord,
        blocks: [ReaderBlock],
        precomputedSummary: SessionPreviewSummary? = nil,
        for key: SessionCacheKey,
        persistAfter delay: Duration = .seconds(4)
    ) {
        if let entry = entries[key] {
            entry.record = record
            entry.blocks = blocks
            touch(key)
        } else {
            _ = insert(record: record, blocks: blocks, precomputedSummary: precomputedSummary, for: key)
        }
        let extracted = precomputedSummary ?? SessionPreviewSummary.extract(
            from: blocks,
            capturedAt: record.capturedAt,
            stateSeq: record.stateSeq,
            sessionIdentity: record.identity
        )
        let mergedSummary = extracted.mergingStickyTopic(from: summaries[key])
        if summaries[key] != mergedSummary {
            summaries[key] = mergedSummary
            scheduleSummariesSave()
        }
        guard isPersistenceEnabled else { return }
        guard pendingWrites[key] == nil else { return }
        pendingWrites[key] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.persist(key)
        }
    }

    /// Stores a lightweight summary (e.g. from a fast visible-screen peek) without overwriting full cached history,
    /// preserving any previously captured `topicPrompt` for the same conversation.
    func storeSummary(_ summary: SessionPreviewSummary, for key: SessionCacheKey) {
        let merged = summary.mergingStickyTopic(from: summaries[key])
        guard summaries[key] != merged else { return }
        summaries[key] = merged
        scheduleSummariesSave()
    }

    /// Loads summaries from disk for home-screen sessions not yet in memory (zero network).
    func warmSummaries(for keys: [(key: SessionCacheKey, identity: String?)]) async {
        guard isPersistenceEnabled else { return }
        for item in keys {
            if summaries[item.key] != nil { continue }
            if let entry = memoryEntry(for: item.key, identity: item.identity) {
                summaries[item.key] = SessionPreviewSummary.extract(
                    from: entry.blocks,
                    capturedAt: entry.record.capturedAt,
                    stateSeq: entry.record.stateSeq,
                    sessionIdentity: entry.record.identity
                )
                continue
            }
            guard let data = await disk.data(for: item.key.diskKey),
                  let record = try? JSONDecoder().decode(CachedSessionRecord.self, from: data),
                  Self.matches(record.identity, item.identity) else { continue }
            let raw = record.rawText
            let capturedAt = record.capturedAt
            let stateSeq = record.stateSeq
            let identity = record.identity
            let summary = await Task.detached(priority: .utility) {
                SessionPreviewSummary.extract(
                    from: ReaderFormatter.format(raw),
                    capturedAt: capturedAt,
                    stateSeq: stateSeq,
                    sessionIdentity: identity
                )
            }.value
            if summaries[item.key] == nil {
                summaries[item.key] = summary
            }
        }
    }

    /// Reading position for a conversation; a new conversation in the same pane starts fresh.
    func viewState(for key: SessionCacheKey, identity: String?) -> ReaderViewState {
        if let existing = viewStates[key], Self.matches(existing.identity, identity) { return existing.state }
        let state = ReaderViewState()
        viewStates[key] = (identity, state)
        return state
    }

    func flush() async {
        for key in Array(pendingWrites.keys) { await persist(key) }
        savePersistedSummariesNow()
    }

    func removeMachine(_ machineID: UUID) async {
        for key in Array(entries.keys) where key.machineID == machineID { evict(key) }
        summaries = summaries.filter { $0.key.machineID != machineID }
        viewStates = viewStates.filter { $0.key.machineID != machineID }
        let recents = recentKeys.filter { $0.machineID != machineID }
        defaults.set(try? JSONEncoder().encode(recents), forKey: Self.recentsDefaultsKey)
        savePersistedSummariesNow()
        await disk.removeScope(machineID)
    }

    func removeAll() async {
        for key in Array(entries.keys) { evict(key) }
        summaries.removeAll()
        viewStates.removeAll()
        deletePersistedSummaries()
        await disk.removeAll()
    }

    /// Turning persistence off must also delete what is already on disk.
    func removePersisted() async {
        for (key, task) in pendingWrites {
            task.cancel()
            pendingWrites[key] = nil
        }
        deletePersistedSummaries()
        await disk.removeAll()
    }

    func diskBytes() async -> Int { await disk.totalBytes() }

    // MARK: - Summary Persistence (Frame-0 Cold Launch)

    private struct PersistedSummaryEntry: Codable {
        let key: SessionCacheKey
        let summary: SessionPreviewSummary
    }

    private var summariesCacheURL: URL {
        let dir: URL
        if let summariesDirectory {
            dir = summariesDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = base.appendingPathComponent("Sonde", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(Self.summariesFileName)
    }

    private func loadPersistedSummaries() {
        guard isPersistenceEnabled,
              let data = try? Data(contentsOf: summariesCacheURL),
              let entries = try? JSONDecoder().decode([PersistedSummaryEntry].self, from: data) else {
            return
        }
        for item in entries {
            summaries[item.key] = item.summary
        }
    }

    private func scheduleSummariesSave() {
        guard isPersistenceEnabled else { return }
        pendingSummarySaveTask?.cancel()
        pendingSummarySaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.savePersistedSummariesAsync()
        }
    }

    private func savePersistedSummariesAsync() {
        pendingSummarySaveTask?.cancel()
        pendingSummarySaveTask = nil
        guard isPersistenceEnabled else {
            deletePersistedSummaries()
            return
        }
        let payload = summaries.map { PersistedSummaryEntry(key: $0.key, summary: $0.value) }
        let url = summariesCacheURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    private func savePersistedSummariesNow() {
        pendingSummarySaveTask?.cancel()
        pendingSummarySaveTask = nil
        guard isPersistenceEnabled else {
            deletePersistedSummaries()
            return
        }
        let payload = summaries.map { PersistedSummaryEntry(key: $0.key, summary: $0.value) }
        let url = summariesCacheURL
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func deletePersistedSummaries() {
        pendingSummarySaveTask?.cancel()
        pendingSummarySaveTask = nil
        try? FileManager.default.removeItem(at: summariesCacheURL)
    }

    // MARK: - Private

    private static func matches(_ cached: String?, _ current: String?) -> Bool {
        guard let cached, let current else { return true }
        return cached == current
    }

    private func insert(
        record: CachedSessionRecord,
        blocks: [ReaderBlock],
        precomputedSummary: SessionPreviewSummary? = nil,
        for key: SessionCacheKey
    ) -> Entry {
        let entry = Entry(record: record, blocks: blocks)
        entries[key] = entry
        let extracted = precomputedSummary ?? SessionPreviewSummary.extract(
            from: blocks,
            capturedAt: record.capturedAt,
            stateSeq: record.stateSeq,
            sessionIdentity: record.identity
        )
        summaries[key] = extracted.mergingStickyTopic(from: summaries[key])
        touch(key)
        while usage.count > Self.memoryLimit, let oldest = usage.last {
            // Never drop text that has not reached disk yet.
            if pendingWrites[oldest] != nil, let record = entries[oldest]?.record {
                pendingWrites[oldest]?.cancel()
                pendingWrites[oldest] = nil
                Task { await self.write(record, for: oldest) }
            }
            entries[oldest] = nil
            usage.removeLast()
        }
        return entry
    }

    private func touch(_ key: SessionCacheKey) {
        usage.removeAll { $0 == key }
        usage.insert(key, at: 0)
    }

    private func evict(_ key: SessionCacheKey) {
        pendingWrites[key]?.cancel()
        pendingWrites[key] = nil
        entries[key] = nil
        usage.removeAll { $0 == key }
    }

    private func persist(_ key: SessionCacheKey) async {
        pendingWrites[key]?.cancel()
        pendingWrites[key] = nil
        guard let record = entries[key]?.record else { return }
        await write(record, for: key)
    }

    private func write(_ record: CachedSessionRecord, for key: SessionCacheKey) async {
        guard isPersistenceEnabled, record.rawText.count <= Self.maxPersistedCharacters,
              let data = try? JSONEncoder().encode(record) else { return }
        await disk.store(data, for: key.diskKey)
    }
}

/// What may be shown before live content arrives.
enum CachedSessionPresentation {
    /// Drops anything that claims the agent is waiting or working right now: approval panels and live modals
    /// could be answered by mistake, and a frozen spinner is simply false.
    static func blocks(from blocks: [ReaderBlock]) -> [ReaderBlock] {
        var result = blocks.filter { block in
            switch block {
            case .interactivePanel: false
            case .metricPanel(_, let panel): panel.modalActions.isEmpty
            default: true
            }
        }
        if case .statusGroup(let id, let steps)? = result.last {
            let settled = steps.filter { $0.icon != "ellipsis.circle" }
            result.removeLast()
            if !settled.isEmpty { result.append(.statusGroup(id: id, steps: settled)) }
        }
        return result
    }

    /// True when the agent is showing something a blind prompt could answer by accident.
    static func isAwaitingChoice(_ blocks: [ReaderBlock]) -> Bool {
        if case .interactivePanel? = blocks.last { return true }
        return false
    }
}
