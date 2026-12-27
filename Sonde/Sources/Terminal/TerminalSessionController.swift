@preconcurrency import Citadel
import Foundation
import NIO
@preconcurrency import NIOSSH
import os
import SwiftTerm
import UIKit

final class SendableTTYWriter: @unchecked Sendable {
    let raw: TTYStdinWriter
    init(_ raw: TTYStdinWriter) { self.raw = raw }
}

enum SessionDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case reader
    case terminal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .reader: "阅读"
        case .terminal: "终端"
        }
    }
}

enum TerminalSessionTarget: Hashable, Sendable {
    case herdrAgent(machine: MachineProfile, agent: HerdrAgent, workspaceLabel: String)
    case herdrPane(machine: MachineProfile, pane: HerdrPane, workspaceLabel: String)
    case edgeSession(machine: MachineProfile, session: EdgeSessionSummary)
    case plainShell(machine: MachineProfile, initialDirectory: String?)

    var machine: MachineProfile {
        switch self {
        case .herdrAgent(let machine, _, _),
             .herdrPane(let machine, _, _),
             .edgeSession(let machine, _),
             .plainShell(let machine, _):
            return machine
        }
    }

    var title: String {
        switch self {
        case .herdrAgent(_, let agent, let ws):
            return agent.smartTitle(workspaceLabel: ws)
        case .herdrPane(_, let pane, _):
            return pane.label ?? pane.paneId
        case .edgeSession(_, let session):
            return session.displayTitle
        case .plainShell(let machine, _):
            return "\(machine.name) Shell"
        }
    }

    var subtitle: String {
        switch self {
        case .herdrAgent(let machine, _, let ws):
            return "\(machine.name) · \(ws)"
        case .herdrPane(let machine, _, let ws):
            return "\(machine.name) · \(ws)"
        case .edgeSession(let machine, let session):
            if let project = session.projectName {
                return "\(machine.name) · \(project)"
            }
            return "\(machine.name) · \(session.providerShortLabel)"
        case .plainShell(_, let dir):
            return dir ?? "~"
        }
    }

    var effectiveCwd: String? {
        switch self {
        case .herdrAgent(_, let agent, _):
            return agent.effectiveCwd
        case .herdrPane(_, let pane, _):
            return pane.effectiveCwd
        case .edgeSession(_, let session):
            return session.cwd
        case .plainShell(_, let dir):
            return dir
        }
    }

    var herdrPaneId: String? {
        switch self {
        case .herdrAgent(_, let agent, _):
            return agent.paneId
        case .herdrPane(_, let pane, _):
            return pane.paneId
        case .edgeSession, .plainShell:
            return nil
        }
    }

    var edgeSession: EdgeSessionSummary? {
        if case .edgeSession(_, let session) = self { return session }
        return nil
    }

    var isNativeV2: Bool {
        edgeSession != nil
    }

    var supportsReaderMode: Bool {
        herdrPaneId != nil || edgeSession != nil
    }

    var supportsTerminalMode: Bool {
        if let edgeSession {
            return edgeSession.capabilities.ptyAttach
        }
        return true
    }

    /// Stable across status changes and relaunches, unlike the target itself.
    var cacheKey: SessionCacheKey {
        if let edgeSession {
            return SessionCacheKey(machineID: machine.id, paneID: edgeSession.id)
        }
        return SessionCacheKey(machineID: machine.id, paneID: herdrPaneId ?? "shell")
    }

    var sessionIdentity: String? {
        switch self {
        case .herdrAgent(_, let agent, _): agent.sessionIdentity
        case .herdrPane(_, let pane, _): pane.terminalId.map { "pane:\($0)" }
        case .edgeSession(_, let session): session.id
        case .plainShell: nil
        }
    }

    fileprivate var stateSeq: Int? {
        if case .herdrAgent(_, let agent, _) = self { return agent.stateChangeSeq }
        return nil
    }

    /// Resolved CLI profile for agent-specific slash commands; `nil` for plain shells.
    var agentCLIProfile: AgentCLIProfile? {
        switch self {
        case .herdrAgent(_, let agent, _):
            return AgentCLIProfile.detect(from: agent.agent)
        case .herdrPane(_, let pane, _):
            let detected = AgentCLIProfile.detect(from: pane.label)
            return detected == .generic ? nil : detected
        case .edgeSession(_, let session):
            return AgentCLIProfile.detect(from: session.provider)
        case .plainShell:
            return nil
        }
    }
}

enum TerminalConnectionPhase: Equatable, Sendable {
    case idle
    case connecting
    case live
    case ended(String?)
}

/// Thread-safe byte coalescer so high-frequency SSH chunks are fed to SwiftTerm at ~60fps max.
private final class PTYByteBufferCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private var scheduled = false

    func enqueue(_ bytes: [UInt8], flush: @escaping @Sendable ([UInt8]) -> Void) {
        lock.lock()
        pending.append(contentsOf: bytes)
        let shouldSchedule = !scheduled
        if shouldSchedule {
            scheduled = true
        }
        lock.unlock()

        guard shouldSchedule else { return }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let batch = self.pending
            self.pending.removeAll(keepingCapacity: true)
            self.scheduled = false
            self.lock.unlock()
            if !batch.isEmpty {
                flush(batch)
            }
        }
    }

    func reset() {
        lock.lock()
        pending.removeAll()
        scheduled = false
        lock.unlock()
    }
}

/// Where the blocks on screen came from.
enum SessionContentState: Equatable, Sendable {
    case empty
    /// Last known content; the live pane may look different by now.
    case cached(Date)
    case live
}

@MainActor
@Observable
final class TerminalSessionController {
    private(set) var target: TerminalSessionTarget
    private let connectionManager: SSHConnectionManager

    var displayMode: SessionDisplayMode
    private(set) var phase: TerminalConnectionPhase = .idle
    private(set) var readerText: String = ""
    /// What is on screen. Trails `latestBlocks` while new output is flowing in.
    private(set) var readerBlocks: [ReaderBlock] = []
    /// Everything the agent has shown so far.
    @ObservationIgnored private var latestBlocks: [ReaderBlock] = []
    /// New blocks waiting for their turn to appear.
    @ObservationIgnored private var queuedBlockIDs: Set<Int> = []
    @ObservationIgnored private var revealTask: Task<Void, Never>?
    private(set) var isLoadingReader = false
    private(set) var readerError: String?
    private(set) var consecutivePollFailures: Int = 0
    private(set) var isReconnecting = false
    private(set) var lastPollFailureReason: String?
    private(set) var lastReaderRefresh: Date?
    private(set) var detectedLinks: [DetectedLink] = []
    private(set) var detectedFiles: [DetectedRemoteFile] = []
    private(set) var contentState: SessionContentState = .empty
    private(set) var isUploadingImage = false
    let attachments: AttachmentQueue
    /// Text that could not be delivered, handed back to the composer.
    @ObservationIgnored var onRestoreDraft: ((String) -> Void)?
    /// Reading position and expanded cards, shared with the table for the lifetime of the process.
    @ObservationIgnored let viewState: ReaderViewState
    @ObservationIgnored private let caches: SondeCaches
    /// Everything known about the pane (stitched), plus the checksum of the screen it was read from.
    @ObservationIgnored private var knownRemote: (text: String, checksum: String?)?
    private(set) var outgoing = OutgoingQueue()
    /// Everything sent and not echoed yet; the table keeps one row for it.
    var pendingOutgoingText: String? {
        outgoing.isEmpty ? nil : outgoing.messages.map(\.text).joined(separator: "\n")
    }
    private(set) var isSendingMessage = false
    private(set) var isSendingKeySequence = false
    /// Block IDs genuinely introduced at the live tail in the latest poll (cleared immediately after reveal).
    private(set) var insertedBlockIDs: Set<Int> = []
    /// Block IDs at the very bottom tail currently eligible for smooth live ink-wave reveal (never middle blocks or catch-up dumps).
    private(set) var liveRevealBlockIDs: Set<Int> = []
    /// Monotonic media-time deadline after which no view may start a fresh streaming reveal (prevents scroll-in replay).
    private(set) var liveRevealDeadline: CFTimeInterval = 0
    /// Increments only when visible streaming output grows or appends at the tail.
    private(set) var streamRevision: Int = 0
    /// Increments when earlier scrollback history is expanded or history header state changes (never triggers tail auto-scroll).
    private(set) var historyRevision: Int = 0
    private(set) var readerLineWindow: Int = 320
    private(set) var loadedRawLineCount: Int = 0
    private(set) var hasReachedHistoryStart = false
    private(set) var isLoadingOlderHistory = false
    private(set) var isAgentActivelyStreaming = false
    private(set) var v2SessionDetail: EdgeSessionDetail?
    private(set) var v2Usage: EdgeSessionUsage?
    private(set) var v2ConfigOptions: [EdgeConfigOption] = []
    private(set) var v2Commands: [EdgeSlashCommand] = []
    private(set) var v2ModeLabel: String?
    private(set) var v2SkipPermissions: Bool = false
    var bannerMessage: String?

    static let readerLineWindowSteps = [320, 700, 1200, 2000]

    var hasReachedHistoryCap: Bool {
        !hasReachedHistoryStart && Self.nextReaderLineWindow(after: readerLineWindow) == nil
    }

    static func nextReaderLineWindow(after current: Int) -> Int? {
        readerLineWindowSteps.first(where: { $0 > current })
    }

    /// Fullscreen agents answer with exactly their viewport while working.
    static func looksLikeSingleScreen(_ lines: Int?) -> Bool {
        guard let lines else { return false }
        return lines <= 80
    }

    nonisolated static func rawLineCount(in raw: String) -> Int {
        guard !raw.isEmpty else { return 0 }
        var slice = Substring(raw)
        if slice.last == "\n" {
            slice = slice.dropLast()
        }
        guard !slice.isEmpty else { return 0 }
        var count = 1
        for ch in slice where ch == "\n" {
            count += 1
        }
        return count
    }

    static func reachedHistoryStart(
        requestedLines: Int,
        loadedLines: Int,
        previousLoadedLines: Int?,
        previousFirstContentKey: String?,
        currentFirstContentKey: String?
    ) -> Bool {
        if loadedLines < max(1, requestedLines - 10) {
            return true
        }
        if let previousLoadedLines,
           loadedLines <= previousLoadedLines,
           previousFirstContentKey == currentFirstContentKey {
            return true
        }
        return false
    }

    weak var terminalView: TerminalView?

    private final class MachineBox: @unchecked Sendable {
        var machine: MachineProfile
        init(_ machine: MachineProfile) { self.machine = machine }
    }

    @ObservationIgnored private let machineBox: MachineBox
    private var writer: SendableTTYWriter?
    @ObservationIgnored private var activeEdgeSubscription: (client: SondeEdgeClient, paneId: String)?
    @ObservationIgnored private var activeV2Subscription: (client: SondeEdgeClient, sessionId: String)?
    @ObservationIgnored private var v2Reducer = StructuredSessionReducer()
    @ObservationIgnored private var v2PendingEvents: [EdgeSessionEvent] = []
    private var v2FlushTask: Task<Void, Never>?
    @ObservationIgnored private var lastEdgeRawText: (text: String, checksum: String)?
    @ObservationIgnored private var activeEdgePTY: (client: SondeEdgeClient, ptyId: String)?
    private var edgeApplyTask: Task<Void, Never>?
    private var edgeBackfillTask: Task<Void, Never>?
    private var backfilledText: String?
    private var backfillCount = 0
    private var streamTask: Task<Void, Never>?
    private var readerPollTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var liveRevealClearTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?
    private var pendingActionTask: Task<Void, Never>?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var sendsInFlight = 0
    private var adoptTask: Task<Void, Never>?
    private var terminalIdleReapTask: Task<Void, Never>?
    private var lastBackgroundAt: Date?
    private var hasCompletedInitialReaderLoad = false
    private var hasStrippedCachedContent = false
    private var lastDisappearedAt: Date?
    private var isRefreshInFlight = false
    private var pendingRefreshRequested = false
    private var shouldSuppressNextReveal = false
    private var lastPollCompletedAt: Date = .distantPast
    private var lastPollDate: Date? { lastPollCompletedAt == .distantPast ? nil : lastPollCompletedAt }
    private var hasReceivedLiveContent = false
    private var lastReaderChangeAt: Date = .distantPast
    private let coalescer = PTYByteBufferCoalescer()
    private var rollingOutput = ""
    private var lastCols = 80
    private var lastRows = 32

    private static let maxScanChars = 16_000

    init(target: TerminalSessionTarget, connectionManager: SSHConnectionManager, caches: SondeCaches = .shared) {
        self.target = target
        self.connectionManager = connectionManager
        self.caches = caches
        let box = MachineBox(target.machine)
        self.machineBox = box
        viewState = caches.sessions.viewState(for: target.cacheKey, identity: target.sessionIdentity)
        attachments = AttachmentQueue(key: target.cacheKey, drafts: caches.drafts) { url, filename, progress in
            try await connectionManager.uploadFile(url, filename: filename, to: box.machine, progress: progress)
        }
        self.v2ModeLabel = target.edgeSession?.mode
        self.v2SkipPermissions = target.edgeSession?.skipPermissions ?? false
        // Default to smooth native Reader view for Herdr agents/panes; plain shell uses Terminal directly.
        self.displayMode = target.supportsReaderMode ? .reader : .terminal
        // Memory tier is synchronous, so a revisited session has content on its very first frame.
        if target.supportsReaderMode,
           let entry = caches.sessions.memoryEntry(for: target.cacheKey, identity: target.sessionIdentity) {
            adopt(entry)
        }
    }

    // MARK: - Cached Content

    var savedDraftText: String { caches.drafts.draft(for: target.cacheKey).text }

    func saveDraft(_ text: String) {
        latestDraftText = text
        // An emptied composer during a send is not a discarded draft yet.
        guard pendingSubmission == nil || !text.isEmpty else { return }
        // A lone "/" only opens the command tray.
        caches.drafts.setText(text == "/" ? "" : text, for: target.cacheKey)
    }

    @ObservationIgnored private var latestDraftText = ""

    func updateTarget(_ newTarget: TerminalSessionTarget) {
        self.target = newTarget
        self.machineBox.machine = newTarget.machine
    }

    private func adopt(_ entry: SessionContentCache.Entry) {
        guard contentState == .empty, readerBlocks.isEmpty else { return }
        let sanitized = CachedSessionPresentation.blocks(from: entry.blocks)
        hasStrippedCachedContent = (sanitized != entry.blocks)
        readerText = entry.record.rawText
        showAll(sanitized)
        readerLineWindow = max(readerLineWindow, entry.record.lineWindow)
        loadedRawLineCount = Self.rawLineCount(in: entry.record.rawText)
        lastReaderRefresh = entry.record.capturedAt
        contentState = .cached(entry.record.capturedAt)
        knownRemote = (entry.record.rawText, entry.record.checksum)
        historyRevision &+= 1
        scheduleBackgroundDetection(for: entry.record.rawText)
    }

    private func adoptPersistedContentIfNeeded() {
        guard target.supportsReaderMode, contentState == .empty else { return }
        adoptTask?.cancel()
        adoptTask = Task { [weak self] in
            guard let self else { return }
            if let entry = await self.caches.sessions.load(self.target.cacheKey, identity: self.target.sessionIdentity),
               !Task.isCancelled {
                self.adopt(entry)
            }
        }
    }

    private func storeLiveContent(
        _ raw: String,
        checksum: String?,
        window: Int,
        at date: Date,
        precomputedSummary: SessionPreviewSummary? = nil
    ) {
        caches.sessions.store(
            CachedSessionRecord(
                identity: target.sessionIdentity, rawText: raw, checksum: checksum, lineWindow: window,
                stateSeq: target.stateSeq, capturedAt: date
            ),
            blocks: readerBlocks,
            precomputedSummary: precomputedSummary,
            for: target.cacheKey
        )
    }

    /// Nothing to show yet and no reason to believe the pane is empty.
    var isAwaitingFirstContent: Bool {
        target.supportsReaderMode && contentState == .empty && readerBlocks.isEmpty && readerError == nil
    }

    var activeTransport: ActiveTransport {
        connectionManager.runtime(for: target.machine.id).activeTransport
    }

    var canSendEmergencyStop: Bool {
        if target.isNativeV2 {
            return isAgentActivelyStreaming || v2Reducer.isWorking
        }
        guard displayMode == .reader, target.herdrPaneId != nil else { return false }
        if isAgentActivelyStreaming { return true }
        if case .herdrAgent(_, let agent, _) = target, agent.agentStatus == .working { return true }
        return false
    }

    /// Reader input must never act on something the user cannot see yet.
    private var isBlindInput: Bool {
        guard displayMode == .reader, case .cached = contentState else { return false }
        return true
    }

    func onAppear() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedDemo") {
            seedDemoReaderIfNeeded()
            return
        }
        #endif
        terminalIdleReapTask?.cancel()
        terminalIdleReapTask = nil
        caches.sessions.markOpened(target.cacheKey)
        // If this pooled controller was away for >15s, mark stale until the immediate live poll lands.
        if let leftAt = lastDisappearedAt, Date().timeIntervalSince(leftAt) > 15,
           contentState == .live, let last = lastPollDate ?? lastReaderRefresh {
            contentState = .cached(last)
            shouldSuppressNextReveal = true
        }
        lastDisappearedAt = nil
        attachments.resume()
        if displayMode == .reader && target.supportsReaderMode {
            adoptPersistedContentIfNeeded()
            startReaderPolling()
        } else {
            attachTerminalIfNeeded()
        }
    }

    /// Called when navigating away or switching tabs inside the pool.
    /// Keeps an active TERM PTY warm for up to 3 minutes so quick round-trips don't tear down live shells.
    func onDisappear() {
        lastDisappearedAt = Date()
        stopReaderPolling()
        adoptTask?.cancel()
        adoptTask = nil
        pendingActionTask?.cancel()
        pendingActionTask = nil
        finishReveal()
        clearLiveRevealState()
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        bannerMessage = nil
        caches.sessions.markClosed(target.cacheKey)

        if phase == .live {
            terminalIdleReapTask?.cancel()
            terminalIdleReapTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                guard !Task.isCancelled, let self, self.lastDisappearedAt != nil else { return }
                self.stopTerminalSession()
            }
        } else {
            stopTerminalSession()
        }
        Task { await caches.flush() }
    }

    /// Full release invoked when evicted from `SessionControllerPool` or when the parent machine is deleted.
    func teardown() {
        terminalIdleReapTask?.cancel()
        terminalIdleReapTask = nil
        onRestoreDraft = nil
        onDisappear()
        stopTerminalSession()
    }

    func handleEnterBackground() {
        lastBackgroundAt = Date()
        shouldSuppressNextReveal = true
        stopReaderPolling()
        pendingActionTask?.cancel()
        pendingActionTask = nil
        finishReveal()
        clearLiveRevealState()
        Task { await caches.flush() }
    }

    func handleReturnToForeground() {
        let awaySeconds = lastBackgroundAt.map { Date().timeIntervalSince($0) } ?? 0
        lastBackgroundAt = nil
        shouldSuppressNextReveal = true
        clearLiveRevealState()
        if displayMode == .reader && target.supportsReaderMode {
            // After a while in the background the screen is as stale as a cache entry.
            if contentState == .live, let last = lastPollDate, Date().timeIntervalSince(last) > 20 {
                contentState = .cached(last)
            }
            consecutivePollFailures = 0
            startReaderPolling()
        } else if displayMode == .terminal || !target.supportsReaderMode {
            let hostConnected = connectionManager.runtime(for: target.machine.id).connectionState.isConnected
            if isEnded || phase == .idle || !hostConnected || awaySeconds > 15 {
                stopTerminalSession()
                startTerminalSession()
            }
        }
    }

    private func clearLiveRevealState() {
        liveRevealClearTask?.cancel()
        liveRevealClearTask = nil
        if !insertedBlockIDs.isEmpty { insertedBlockIDs = [] }
        if !liveRevealBlockIDs.isEmpty { liveRevealBlockIDs = [] }
        if liveRevealDeadline != 0 { liveRevealDeadline = 0 }
    }

    // MARK: - Paced output

    private func showAll(_ blocks: [ReaderBlock]) {
        revealTask?.cancel()
        revealTask = nil
        queuedBlockIDs = []
        latestBlocks = blocks
        readerBlocks = blocks
    }

    /// Nobody is watching any more, or something needs the user now: stop pacing.
    private func finishReveal() {
        guard revealTask != nil || !queuedBlockIDs.isEmpty else { return }
        showAll(latestBlocks)
        streamRevision &+= 1
    }

    /// Shows `blocks`, letting `inserted` ones follow each other in reading order instead of all at once.
    private func showPaced(_ blocks: [ReaderBlock], inserted: Set<Int>, grown: Set<Int>) {
        latestBlocks = blocks
        let needsAnswer = blocks.contains { block in
            switch block {
            case .interactivePanel, .metricPanel: inserted.contains(block.id) || queuedBlockIDs.contains(block.id)
            default: false
            }
        }
        if needsAnswer || UIAccessibility.isReduceMotionEnabled {
            showAll(blocks)
            return
        }
        // The live status stays put below the text that is still flowing in; prompts are the user's own words.
        let waiting = blocks.filter { block in
            guard inserted.contains(block.id) || queuedBlockIDs.contains(block.id) else { return false }
            switch block {
            case .userPrompt: return false
            case .statusGroup(_, let steps): return !steps.contains { $0.icon == "ellipsis.circle" }
            default: return true
            }
        }
        queuedBlockIDs = Set(waiting.map(\.id))
        let visible = blocks.filter { !queuedBlockIDs.contains($0.id) }
        let visibleIDs = Set(visible.map(\.id))
        let growing = grown.intersection(visible.suffix(2).map(\.id))

        insertedBlockIDs = insertedBlockIDs.union(inserted).intersection(visibleIDs)
        if !growing.isEmpty {
            let length = visible.last { growing.contains($0.id) }.map { ReaderRevealPace.characters(in: $0) } ?? 0
            openRevealWindow(for: liveRevealBlockIDs.union(growing), seconds: ReaderRevealPace.duration(characters: length))
        } else if !insertedBlockIDs.isEmpty {
            openRevealWindow(for: liveRevealBlockIDs, seconds: 0.4)
        }
        readerBlocks = visible

        guard revealTask == nil, !queuedBlockIDs.isEmpty else { return }
        revealTask = Task { [weak self] in
            while let pause = self?.revealNextBlock() {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
            }
            guard !Task.isCancelled else { return }
            self?.revealTask = nil
        }
    }

    /// Returns how long to wait before the next one, or nil when nothing is waiting.
    private func revealNextBlock() -> TimeInterval? {
        let waiting = latestBlocks.filter { queuedBlockIDs.contains($0.id) }
        guard let next = waiting.first else { return nil }
        queuedBlockIDs.remove(next.id)
        insertedBlockIDs = [next.id]
        openRevealWindow(for: [next.id], seconds: ReaderRevealPace.duration(characters: ReaderRevealPace.characters(in: next)))
        readerBlocks = latestBlocks.filter { !queuedBlockIDs.contains($0.id) }
        streamRevision &+= 1
        return max(0.04, ReaderRevealPace.interval(for: next) * ReaderRevealPace.scale(for: waiting))
    }

    private func openRevealWindow(for ids: Set<Int>, seconds: TimeInterval) {
        liveRevealBlockIDs = ids
        liveRevealDeadline = max(liveRevealDeadline, CACurrentMediaTime() + seconds + 0.1)
        scheduleLiveRevealClear()
    }

    /// Swaps sent messages for the prompts the agent now shows. Returns those prompts so they do not fade in again.
    private func settleOutgoing(with blocks: [ReaderBlock]) -> Set<Int> {
        guard !outgoing.isEmpty else { return [] }
        return outgoing.settle(with: blocks, isWorking: isAgentActivelyStreaming)
    }

    private func scheduleLiveRevealClear() {
        liveRevealClearTask?.cancel()
        let wait = max(0.45, liveRevealDeadline - CACurrentMediaTime())
        liveRevealClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.clearLiveRevealState()
        }
    }

    func showTransientBanner(_ message: String, duration: Duration = .milliseconds(1800)) {
        bannerDismissTask?.cancel()
        bannerMessage = message
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.bannerMessage == message else { return }
            self.bannerMessage = nil
        }
    }

    func switchMode(to newMode: SessionDisplayMode) {
        displayMode = newMode
        switch newMode {
        case .reader:
            // Detach hidden `herdr agent attach --takeover` PTY so returning to Reader releases
            // narrow mobile-width takeover and avoids wasted background PTY streaming.
            stopTerminalSession()
            startReaderPolling()
        case .terminal:
            stopReaderPolling()
            attachTerminalIfNeeded()
        }
    }

    // MARK: - Native 120fps Reader Mode (Edge Push + Adaptive SSH Fallback)

    private func stopEdgePaneSubscription() {
        edgeApplyTask?.cancel()
        edgeApplyTask = nil
        edgeBackfillTask?.cancel()
        edgeBackfillTask = nil
        if let sub = activeEdgeSubscription {
            sub.client.unsubscribePane(paneId: sub.paneId)
            activeEdgeSubscription = nil
        }
        v2FlushTask?.cancel()
        v2FlushTask = nil
        v2PendingEvents.removeAll()
        if let v2 = activeV2Subscription {
            v2.client.unsubscribeV2Session(sessionId: v2.sessionId)
            activeV2Subscription = nil
        }
    }

    func startReaderPolling() {
        guard target.supportsReaderMode else { return }
        stopReaderPolling()
        if target.isNativeV2 {
            startV2SessionPolling()
            return
        }
        readerPollTask = Task { [weak self] in
            guard let self else { return }
            // Wait for any in-flight foreground stale-socket cleanup before issuing the first read.
            await self.connectionManager.awaitForegroundRecovery()
            guard !Task.isCancelled else { return }

            // 1. Prefer persistent Sonde Edge WebSocket push (zero polling, delta-compressed updates).
            if await self.startEdgePaneStreamIfAvailable(showSpinner: self.contentState != .live) {
                // Keep a quiet watchdog loop: if Edge drops while this session stays open, seamlessly reconnect or fall back.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { break }
                    if let sub = self.activeEdgeSubscription, sub.client.isConnected {
                        continue
                    }
                    // Edge dropped: try quick Edge reconnect first, else fall back to SSH polling.
                    self.stopEdgePaneSubscription()
                    if await self.startEdgePaneStreamIfAvailable(showSpinner: false) {
                        continue
                    }
                    break
                }
                if Task.isCancelled { return }
            }

            // 2. Adaptive SSH polling fallback (used for machines without `sonded`).
            _ = await self.refreshReaderOutput(showSpinner: self.contentState != .live)
            while !Task.isCancelled {
                // Opportunistically upgrade to Edge if it came online in the background.
                if let paneId = self.target.herdrPaneId,
                   self.connectionManager.activeEdgeClient(for: self.target.machine.id) != nil,
                   self.activeEdgeSubscription?.paneId != paneId,
                   await self.startEdgePaneStreamIfAvailable(showSpinner: false) {
                    while !Task.isCancelled, self.activeEdgeSubscription?.client.isConnected == true {
                        try? await Task.sleep(for: .seconds(2))
                    }
                    if Task.isCancelled { break }
                    self.stopEdgePaneSubscription()
                }
                let interval = self.adaptivePollInterval()
                try? await Task.sleep(for: interval)
                if Task.isCancelled { break }
                _ = await self.refreshReaderOutput(showSpinner: false)
            }
        }
    }

    private func startV2SessionPolling() {
        guard let edgeSess = target.edgeSession else { return }
        readerPollTask = Task { [weak self] in
            guard let self else { return }
            await self.connectionManager.awaitForegroundRecovery()
            guard !Task.isCancelled else { return }

            var backoffSeconds: Double = 1.5
            while !Task.isCancelled {
                let connected = await self.connectV2SessionStream(session: edgeSess, showSpinner: self.contentState != .live)
                if connected {
                    backoffSeconds = 1.5
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        if Task.isCancelled { break }
                        if let sub = self.activeV2Subscription, sub.client.isConnected {
                            continue
                        }
                        self.stopEdgePaneSubscription()
                        self.isReconnecting = true
                        self.lastPollFailureReason = "Edge 断开，正在重连…"
                        break
                    }
                } else {
                    self.consecutivePollFailures += 1
                    self.isReconnecting = true
                    try? await Task.sleep(for: .seconds(backoffSeconds))
                    backoffSeconds = min(8.0, backoffSeconds * 1.6)
                }
            }
        }
    }

    private func connectV2SessionStream(session: EdgeSessionSummary, showSpinner: Bool) async -> Bool {
        let edge: SondeEdgeClient?
        if let active = connectionManager.activeEdgeClient(for: target.machine.id) {
            edge = active
        } else {
            edge = await connectionManager.ensureEdgeClient(for: target.machine, forceProbe: true)
        }
        guard let edge, edge.isConnected else {
            readerError = "无法连接到主机的 Sonde Edge Agent（请确认 sonded v2 正在运行）"
            return false
        }
        guard edge.supportsSessionsV2 else {
            readerError = "主机上的 sonded 尚未升级到 v2（不支持原生结构化会话）"
            return false
        }

        if showSpinner { isLoadingReader = true }
        defer { isLoadingReader = false }

        do {
            let sinceSeq = v2Reducer.lastSeq
            let result = try await edge.subscribeV2Session(
                sessionId: session.id,
                cwd: session.cwd,
                sinceSeq: sinceSeq
            ) { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.enqueueV2Event(event)
                }
            }
            activeV2Subscription = (edge, session.id)
            readerError = nil
            consecutivePollFailures = 0
            isReconnecting = false
            lastPollFailureReason = nil
            hasReachedHistoryStart = true

            v2Reducer.hydrate(
                detail: result.session,
                events: result.events,
                snapshotSeq: result.snapshotSeq,
                truncated: result.truncated
            )
            v2SessionDetail = result.session
            syncV2ReducerToUI(isLiveDelta: false)
            return true
        } catch {
            if SSHErrorFormatter.isCancellation(error) { return false }
            readerError = SSHErrorFormatter.userMessage(for: error)
            lastPollFailureReason = readerError
            stopEdgePaneSubscription()
            return false
        }
    }

    private func enqueueV2Event(_ event: EdgeSessionEvent) {
        v2PendingEvents.append(event)
        guard v2FlushTask == nil else { return }
        v2FlushTask = Task { @MainActor [weak self] in
            // 30ms coalescing keeps 120fps scrolling smooth during rapid token streaming.
            try? await Task.sleep(for: .milliseconds(30))
            guard let self, !Task.isCancelled else { return }
            self.v2FlushTask = nil
            let batch = self.v2PendingEvents
            self.v2PendingEvents.removeAll(keepingCapacity: true)
            guard !batch.isEmpty else { return }

            var anyApplied = false
            for ev in batch {
                if self.v2Reducer.apply(ev) {
                    anyApplied = true
                }
            }
            if anyApplied {
                self.syncV2ReducerToUI(isLiveDelta: true)
            }
        }
    }

    private func syncV2ReducerToUI(isLiveDelta: Bool) {
        let now = Date()
        let prevIDs = Set(latestBlocks.map(\.id))
        let nextBlocks = v2Reducer.renderBlocks()

        v2Usage = v2Reducer.usage
        v2ConfigOptions = v2Reducer.configOptions
        v2Commands = v2Reducer.commands
        v2ModeLabel = v2Reducer.mode
        v2SkipPermissions = v2Reducer.skipPermissions
        isAgentActivelyStreaming = v2Reducer.isWorking
        lastReaderRefresh = now
        lastPollCompletedAt = now
        contentState = .live
        hasCompletedInitialReaderLoad = true

        let echoed = settleOutgoing(with: nextBlocks)
        if isLiveDelta && !shouldSuppressNextReveal {
            let added = Set(nextBlocks.map(\.id)).subtracting(prevIDs).subtracting(echoed)
            showPaced(nextBlocks, inserted: added, grown: Set(nextBlocks.suffix(1).map(\.id)))
            streamRevision &+= 1
        } else {
            shouldSuppressNextReveal = false
            clearLiveRevealState()
            showAll(nextBlocks)
            historyRevision &+= 1
        }

        let plain = v2Reducer.plainTextForDetection
        readerText = plain
        scheduleBackgroundDetection(for: plain)

        if let sess = target.edgeSession {
            let summary = SessionPreviewSummary.extract(
                from: nextBlocks,
                capturedAt: now,
                stateSeq: nil,
                sessionIdentity: sess.id
            )
            caches.sessions.storeSummary(summary, for: target.cacheKey)

            let updatedSummary = EdgeSessionSummary(
                id: sess.id,
                provider: sess.provider,
                nativeId: sess.nativeId,
                cwd: sess.cwd,
                title: v2Reducer.title ?? sess.title,
                status: v2Reducer.status,
                active: true,
                model: v2Reducer.model ?? sess.model,
                mode: v2Reducer.mode ?? sess.mode,
                skipPermissions: v2Reducer.skipPermissions,
                pendingApprovals: v2Reducer.pendingApprovals,
                usage: v2Reducer.usage ?? sess.usage,
                updatedAt: now,
                capabilities: sess.capabilities
            )
            connectionManager.upsertV2Session(updatedSummary, for: target.machine.id)
        }
    }

    func setV2Config(configId: String, value: String) {
        guard let sess = target.edgeSession else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let edge = self.connectionManager.activeEdgeClient(for: self.target.machine.id) else {
                self.showTransientBanner("Edge 未连接，无法切换配置", duration: .seconds(2.5))
                return
            }
            do {
                let updated = try await edge.setV2Config(
                    sessionId: sess.id,
                    cwd: sess.cwd,
                    configId: configId,
                    value: value
                )
                if !updated.isEmpty {
                    self.v2ConfigOptions = updated
                    if let modeOpt = updated.first(where: { $0.category == "mode" || $0.id == "mode" }) {
                        self.v2ModeLabel = modeOpt.currentValue
                    }
                    if let spOpt = updated.first(where: { $0.id == EdgeConfigOption.skipPermissionsID }) {
                        self.v2SkipPermissions = spOpt.isTruthyValue
                    }
                }
                if configId == EdgeConfigOption.skipPermissionsID {
                    let enabled = self.v2SkipPermissions || value == "on" || value == "true"
                    self.showTransientBanner(
                        enabled ? "已开启免审批（SKIP PERMS）" : "已关闭免审批（恢复权限确认）",
                        duration: .seconds(2)
                    )
                } else {
                    self.showTransientBanner("已切换 \(configId) → \(value)", duration: .seconds(2))
                }
            } catch {
                self.showTransientBanner("切换失败：\(SSHErrorFormatter.userMessage(for: error))", duration: .seconds(3))
            }
        }
    }

    func toggleV2SkipPermissions() {
        let nextValue = v2SkipPermissions ? "off" : "on"
        setV2Config(configId: EdgeConfigOption.skipPermissionsID, value: nextValue)
    }

    func cycleV2Mode() {
        guard let modeOpt = v2ConfigOptions.first(where: { $0.category == "mode" || $0.id == "mode" }),
              !modeOpt.options.isEmpty else {
            return
        }
        let currentIdx = modeOpt.options.firstIndex(where: { $0.value == (v2ModeLabel ?? modeOpt.currentValue) }) ?? -1
        let next = modeOpt.options[(currentIdx + 1) % modeOpt.options.count]
        setV2Config(configId: modeOpt.id, value: next.value)
    }

    /// Output that ran faster than the pushes leaves a gap. Once the agent rests, its whole history can be read again.
    private func scheduleEdgeBackfillIfNeeded() {
        edgeBackfillTask?.cancel()
        edgeBackfillTask = nil
        guard !isAgentActivelyStreaming, readerText != backfilledText,
              readerText.contains(TranscriptStitcher.gapLine) else { return }
        edgeBackfillTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled, let self, self.activeEdgeSubscription != nil else { return }
            self.backfilledText = self.readerText
            // sonded answers from its cache unless more lines are asked for than last time.
            self.backfillCount += 1
            _ = await self.startEdgePaneStreamIfAvailable(
                showSpinner: false, forceFullSync: true, extraLines: self.backfillCount
            )
        }
    }

    private func startEdgePaneStreamIfAvailable(
        showSpinner: Bool, forceFullSync: Bool = false, extraLines: Int = 0
    ) async -> Bool {
        guard let paneId = target.herdrPaneId else { return false }
        let edge: SondeEdgeClient?
        if let active = connectionManager.activeEdgeClient(for: target.machine.id) {
            edge = active
        } else {
            edge = await connectionManager.ensureEdgeClient(for: target.machine, forceProbe: false)
        }
        guard let edge, edge.isConnected else { return false }

        if showSpinner {
            isLoadingReader = true
        }
        defer { isLoadingReader = false }

        let knownSum: String? = forceFullSync ? nil : lastEdgeRawText?.checksum
        let lines = readerLineWindow + extraLines
        do {
            let initial = try await edge.subscribePane(
                paneId: paneId,
                lines: lines,
                knownChecksum: knownSum
            ) { [weak self] push in
                Task { @MainActor [weak self] in
                    self?.enqueueEdgePanePush(push)
                }
            }
            activeEdgeSubscription = (edge, paneId)
            await handleEdgePanePush(initial)
            return true
        } catch {
            if SSHErrorFormatter.isCancellation(error) { return false }
            stopEdgePaneSubscription()
            return false
        }
    }

    private func enqueueEdgePanePush(_ push: SondeEdgePanePush) {
        let prevTask = edgeApplyTask
        edgeApplyTask = Task { [weak self] in
            await prevTask?.value
            guard !Task.isCancelled, let self else { return }
            await self.handleEdgePanePush(push)
        }
    }

    private func handleEdgePanePush(_ push: SondeEdgePanePush) async {
        let now = Date()
        let elapsedSinceLastPoll = now.timeIntervalSince(lastPollCompletedAt)
        lastPollCompletedAt = now
        readerError = nil
        consecutivePollFailures = 0
        isReconnecting = false
        lastPollFailureReason = nil

        if push.mode == "unchanged" {
            guard let known = knownRemote else { return }
            let needsFormat = known.text != readerText || hasStrippedCachedContent
            if !needsFormat {
                hasCompletedInitialReaderLoad = true
                contentState = .live
                shouldSuppressNextReveal = false
                clearLiveRevealState()
                if lastReaderRefresh == nil { lastReaderRefresh = now }
                isAgentActivelyStreaming = Self.looksActivelyWorking(readerBlocks)
                return
            }
            await applyFormattedPipeline(
                rawInput: known.text,
                stitchNext: nil,
                checksum: known.checksum,
                receivedLines: nil,
                requestedLines: readerLineWindow,
                now: now,
                elapsedSinceLastPoll: elapsedSinceLastPoll
            )
            return
        }

        guard let reconstructed = SondeEdgeDeltaReconstructor.apply(
            previousText: lastEdgeRawText?.text,
            previousChecksum: lastEdgeRawText?.checksum,
            update: push
        ) else {
            // Base checksum mismatch on delta (e.g. dropped frame): request clean full sync.
            if push.mode == "delta", let edge = activeEdgeSubscription?.client, edge.isConnected {
                _ = await startEdgePaneStreamIfAvailable(showSpinner: false, forceFullSync: true)
            }
            return
        }

        if let sum = push.checksum {
            lastEdgeRawText = (reconstructed, sum)
        }
        let previous = knownRemote?.text ?? ""
        let receivedLines = Self.rawLineCount(in: reconstructed)
        await applyFormattedPipeline(
            rawInput: previous,
            stitchNext: reconstructed,
            checksum: push.checksum,
            receivedLines: receivedLines,
            requestedLines: max(readerLineWindow, push.lines),
            now: now,
            elapsedSinceLastPoll: elapsedSinceLastPoll
        )
        scheduleEdgeBackfillIfNeeded()
    }

    private func adaptivePollInterval() -> Duration {
        if consecutivePollFailures > 0 {
            let seconds: Double = switch consecutivePollFailures {
            case 1: 1.5
            case 2: 3.0
            case 3: 6.0
            default: 10.0
            }
            return .seconds(seconds)
        }
        let sinceChange = Date().timeIntervalSince(lastReaderChangeAt)
        if isSendingMessage || sinceChange < 3.5 {
            return .milliseconds(280)
        }
        if isAgentActivelyStreaming || sinceChange < 9.0 {
            return .milliseconds(480)
        }
        if sinceChange < 20.0 {
            return .milliseconds(1200)
        }
        if sinceChange < 45.0 {
            return .milliseconds(2500)
        }
        return .milliseconds(5000)
    }

    func stopReaderPolling() {
        readerPollTask?.cancel()
        readerPollTask = nil
        stopEdgePaneSubscription()
    }

    func loadOlderReaderHistory() async {
        if target.isNativeV2 {
            hasReachedHistoryStart = true
            return
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedDemo") {
            hasReachedHistoryStart = true
            historyRevision &+= 1
            return
        }
        #endif
        guard target.supportsReaderMode else { return }

        if hasReachedHistoryStart || hasReachedHistoryCap {
            _ = await refreshReaderOutput(showSpinner: false)
            historyRevision &+= 1
            return
        }

        guard let nextWindow = Self.nextReaderLineWindow(after: readerLineWindow) else {
            historyRevision &+= 1
            return
        }

        let previousLoadedLines = loadedRawLineCount
        let previousFirstKey = readerBlocks.first?.contentKey

        readerLineWindow = nextWindow
        isLoadingOlderHistory = true
        shouldSuppressNextReveal = true
        historyRevision &+= 1
        defer {
            isLoadingOlderHistory = false
            historyRevision &+= 1
        }

        if let sub = activeEdgeSubscription, sub.client.isConnected {
            let completed = await startEdgePaneStreamIfAvailable(showSpinner: false, forceFullSync: true)
            if completed && Self.reachedHistoryStart(
                requestedLines: readerLineWindow,
                loadedLines: loadedRawLineCount,
                previousLoadedLines: previousLoadedLines,
                previousFirstContentKey: previousFirstKey,
                currentFirstContentKey: readerBlocks.first?.contentKey
            ) {
                hasReachedHistoryStart = true
            }
            return
        }

        let completed = await refreshReaderOutput(showSpinner: false)

        if completed && Self.reachedHistoryStart(
            requestedLines: readerLineWindow,
            loadedLines: loadedRawLineCount,
            previousLoadedLines: previousLoadedLines,
            previousFirstContentKey: previousFirstKey,
            currentFirstContentKey: readerBlocks.first?.contentKey
        ) {
            hasReachedHistoryStart = true
        }
    }

    @discardableResult
    func refreshReaderOutput(showSpinner: Bool = true) async -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seedDemo") {
            seedDemoReaderIfNeeded()
            return true
        }
        #endif
        if let edgeSess = target.edgeSession {
            return await connectV2SessionStream(session: edgeSess, showSpinner: showSpinner)
        }
        guard let paneId = target.herdrPaneId else { return false }

        // Serialize SSH pane reads so concurrent polls & post-send refreshes never apply out-of-order.
        if isRefreshInFlight {
            pendingRefreshRequested = true
            // Wait for the in-flight refresh (plus our queued pass) to finish so pull-to-load never snaps shut early.
            var waited = 0
            while isRefreshInFlight && !Task.isCancelled && waited < 160 {
                try? await Task.sleep(for: .milliseconds(50))
                waited += 1
            }
            return !isRefreshInFlight && !Task.isCancelled && consecutivePollFailures == 0
        }
        isRefreshInFlight = true
        defer { isRefreshInFlight = false }

        var shouldShowSpinner = showSpinner
        var lastSucceeded = false
        repeat {
            pendingRefreshRequested = false
            lastSucceeded = await performSingleReaderRefresh(paneId: paneId, showSpinner: shouldShowSpinner)
            shouldShowSpinner = false
        } while pendingRefreshRequested && !Task.isCancelled
        return lastSucceeded
    }

    private func performSingleReaderRefresh(paneId: String, showSpinner: Bool) async -> Bool {
        if showSpinner {
            isLoadingReader = true
        }
        defer { isLoadingReader = false }

        // If Edge is active, use its instant one-shot subscribe/refresh rather than spawning an SSH exec.
        if let edge = connectionManager.activeEdgeClient(for: target.machine.id) {
            return await startEdgePaneStreamIfAvailable(showSpinner: false, forceFullSync: isLoadingOlderHistory)
        }

        do {
            let requestedLines = readerLineWindow
            let read = try await connectionManager.readPaneOutput(
                paneId: paneId, on: target.machine, lines: requestedLines,
                // A wider history window must really be read.
                ifChangedFrom: isLoadingOlderHistory ? nil : knownRemote?.checksum
            )
            let now = Date()
            let elapsedSinceLastPoll = now.timeIntervalSince(lastPollCompletedAt)

            switch read {
            case .unchanged:
                guard let known = knownRemote else { return true }
                lastPollCompletedAt = now
                readerError = nil
                consecutivePollFailures = 0
                isReconnecting = false
                lastPollFailureReason = nil

                let needsFormat = known.text != readerText || hasStrippedCachedContent
                if !needsFormat {
                    hasCompletedInitialReaderLoad = true
                    contentState = .live
                    shouldSuppressNextReveal = false
                    clearLiveRevealState()
                    if showSpinner || lastReaderRefresh == nil {
                        lastReaderRefresh = now
                    }
                    isAgentActivelyStreaming = Self.looksActivelyWorking(readerBlocks)
                    return true
                }
                // Fall through to restore stripped cached blocks from known text.
                await applyFormattedPipeline(
                    rawInput: known.text,
                    stitchNext: nil,
                    checksum: known.checksum,
                    receivedLines: nil,
                    requestedLines: requestedLines,
                    now: now,
                    elapsedSinceLastPoll: elapsedSinceLastPoll
                )
                return true

            case .content(let text, let sum):
                let previous = knownRemote?.text ?? ""
                let receivedLines = Self.rawLineCount(in: text)
                lastPollCompletedAt = now
                readerError = nil
                consecutivePollFailures = 0
                isReconnecting = false
                lastPollFailureReason = nil

                await applyFormattedPipeline(
                    rawInput: previous,
                    stitchNext: text,
                    checksum: sum,
                    receivedLines: receivedLines,
                    requestedLines: requestedLines,
                    now: now,
                    elapsedSinceLastPoll: elapsedSinceLastPoll
                )
                return true
            }
        } catch {
            if SSHErrorFormatter.isCancellation(error) {
                return false
            }
            let message = SSHErrorFormatter.userMessage(for: error)
            consecutivePollFailures += 1
            lastPollFailureReason = message
            if readerBlocks.isEmpty {
                isReconnecting = false
                readerError = message
            } else {
                // Keep reading uninterrupted: surface quiet status in the top bar instead of popping nagging banners.
                isReconnecting = true
                if contentState == .live, let last = lastReaderRefresh {
                    contentState = .cached(last)
                }
            }
            return false
        }
    }

    /// Runs stitch + single `ReaderFormatter.format` + `ReaderStreamReconciler.reconcile` + `SessionPreviewSummary.extract`
    /// inside ONE background task so the main thread does zero heavy parsing or O(m×n) LCS diffing.
    private func applyFormattedPipeline(
        rawInput: String,
        stitchNext: String?,
        checksum: String?,
        receivedLines: Int?,
        requestedLines: Int,
        now: Date,
        elapsedSinceLastPoll: TimeInterval
    ) async {
        let previousBlocks = latestBlocks
        let hasCompletedInitial = hasCompletedInitialReaderLoad
        let isReplacingCache = !hasCompletedInitial && !previousBlocks.isEmpty
        let shouldReconcile = hasCompletedInitial || isReplacingCache
        let identity = target.sessionIdentity
        let stateSeq = target.stateSeq

        struct PipelineResult: Sendable {
            let raw: String
            let rawLines: Int
            let blocks: [ReaderBlock]
            let reconciled: ReaderReconcileResult?
            let isWorking: Bool
            let summary: SessionPreviewSummary
        }

        let result: PipelineResult = await Task.detached(priority: .userInitiated) {
            let raw: String
            if let nextText = stitchNext {
                let isWorkingHint = TerminalSessionController.rawTailLooksWorking(nextText)
                raw = TranscriptStitcher.merge(
                    previous: rawInput,
                    next: nextText,
                    isWorking: isWorkingHint,
                    maxLines: max(700, requestedLines)
                )
            } else {
                raw = rawInput
            }

            let rawLines = TerminalSessionController.rawLineCount(in: raw)
            let formatted = ReaderFormatter.format(raw)
            let isWorking = TerminalSessionController.looksActivelyWorking(formatted)
            let reconciled: ReaderReconcileResult? = shouldReconcile
                ? ReaderStreamReconciler.reconcile(
                    previous: previousBlocks,
                    next: formatted
                )
                : nil

            let finalBlocks = reconciled?.blocks ?? formatted
            let summary = SessionPreviewSummary.extract(
                from: finalBlocks,
                capturedAt: now,
                stateSeq: stateSeq,
                sessionIdentity: identity
            )
            return PipelineResult(
                raw: raw,
                rawLines: rawLines,
                blocks: finalBlocks,
                reconciled: reconciled,
                isWorking: isWorking,
                summary: summary
            )
        }.value

        knownRemote = (result.raw, checksum)
        let previousRawLines = loadedRawLineCount
        loadedRawLineCount = result.rawLines
        if !hasReceivedLiveContent {
            hasReceivedLiveContent = true
            hasReachedHistoryStart = receivedLines != nil && result.rawLines < max(1, requestedLines - 10)
                && !Self.looksLikeSingleScreen(receivedLines)
        } else if !isLoadingOlderHistory {
            if result.rawLines >= max(1, requestedLines - 10) && Self.nextReaderLineWindow(after: requestedLines) != nil {
                hasReachedHistoryStart = false
            }
        }
        if result.rawLines != previousRawLines {
            historyRevision &+= 1
        }

        readerText = result.raw
        hasStrippedCachedContent = false
        lastReaderRefresh = now
        isAgentActivelyStreaming = result.isWorking

        let echoed = settleOutgoing(with: result.blocks)
        if isReplacingCache { hasCompletedInitialReaderLoad = true }
        if let reconciled = result.reconciled {
            let isBulkOrResumeCatchUp = shouldSuppressNextReveal
                || isReplacingCache
                || isLoadingOlderHistory
                || elapsedSinceLastPoll > (activeEdgeSubscription == nil ? 8 : 30)
            shouldSuppressNextReveal = false

            if reconciled.blocks != previousBlocks {
                let topChanged = reconciled.blocks.first?.id != previousBlocks.first?.id
                    || reconciled.blocks.first?.contentKey != previousBlocks.first?.contentKey

                if isBulkOrResumeCatchUp {
                    clearLiveRevealState()
                    showAll(reconciled.blocks)
                } else {
                    // Only the tail flows in; anything filled in further up is history.
                    showPaced(
                        reconciled.blocks,
                        inserted: reconciled.insertedBlockIDs.intersection(reconciled.mutatedTailBlockIDs).subtracting(echoed),
                        grown: reconciled.mutatedTailBlockIDs.subtracting(reconciled.insertedBlockIDs).subtracting(echoed)
                    )
                }

                if reconciled.didAppendOrGrowTail {
                    if !isBulkOrResumeCatchUp {
                        lastReaderChangeAt = now
                    }
                    streamRevision &+= 1
                } else if topChanged {
                    historyRevision &+= 1
                }
            } else if revealTask == nil {
                clearLiveRevealState()
            }
        } else {
            hasCompletedInitialReaderLoad = true
            shouldSuppressNextReveal = false
            clearLiveRevealState()
            showAll(result.blocks)
            historyRevision &+= 1
        }

        contentState = .live
        storeLiveContent(result.raw, checksum: checksum, window: requestedLines, at: now, precomputedSummary: result.summary)
        scheduleBackgroundDetection(for: result.raw)
    }

    /// Fast O(1)-tail heuristic that replaces a redundant full 8,000-line `ReaderFormatter.format` pass
    /// solely to tell `TranscriptStitcher` whether the pane is actively streaming.
    nonisolated static func rawTailLooksWorking(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        // A snowflake looks like a Braille spinner, and plan rows would push the status row out of reach.
        let screen = ClaudeScreen.separatingSidePanel(ClaudeScreen.flatten(raw).components(separatedBy: "\n")).transcript
        let tail = screen.joined(separator: "\n").suffix(2400)
        var nonEmptySeen = 0
        for lineSub in tail.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            let trimmed = lineSub.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            nonEmptySeen += 1
            if let first = trimmed.unicodeScalars.first, (0x2800...0x28FF).contains(first.value) {
                return true
            }
            let lower = trimmed.lowercased()
            if lower.contains("esc to interrupt")
                || lower.contains("ctrl+c to interrupt")
                || lower.contains("thinking…")
                || lower.contains("thinking...")
                || lower.contains("working…")
                || lower.contains("working...")
                || lower.contains("running…")
                || lower.contains("running...") {
                return true
            }
            if nonEmptySeen >= 12 { break }
        }
        return false
    }

    nonisolated static func looksActivelyWorking(_ blocks: [ReaderBlock]) -> Bool {
        guard let last = blocks.last else { return false }
        if case .statusGroup(_, let steps) = last, let step = steps.last {
            // Rows hanging below the spinner (todo items, tips) come after it in the group.
            if steps.contains(where: { $0.icon == "ellipsis.circle" }) { return true }
            let tail = step.text.lowercased()
            return tail.contains("working")
                || tail.contains("thinking")
                || tail.contains("running")
                || tail.contains("searching")
                || tail.contains("reading")
                || tail.contains("editing")
                || tail.hasSuffix("...")
                || tail.hasSuffix("…")
        }
        return false
    }

    // MARK: - Live PTY Terminal Mode

    func attachTerminalIfNeeded() {
        guard phase == .idle || isEnded else { return }
        startTerminalSession()
    }

    func reconnect() {
        if displayMode == .reader && target.supportsReaderMode {
            stopEdgePaneSubscription()
            Task {
                await connectionManager.probeOrReconnect(machine: target.machine)
                startReaderPolling()
            }
        } else {
            stopTerminalSession()
            startTerminalSession()
        }
    }

    func stopTerminalSession() {
        streamTask?.cancel()
        streamTask = nil
        scanTask?.cancel()
        scanTask = nil
        coalescer.reset()
        if let edgePTY = activeEdgePTY {
            edgePTY.client.closePTY(ptyId: edgePTY.ptyId)
            activeEdgePTY = nil
        }
        writer = nil
        phase = .idle
    }

    private var isEnded: Bool {
        if case .ended = phase { return true }
        return false
    }

    func startTerminalSession() {
        streamTask?.cancel()
        if let edgePTY = activeEdgePTY {
            edgePTY.client.closePTY(ptyId: edgePTY.ptyId)
            activeEdgePTY = nil
        }
        coalescer.reset()
        phase = .connecting
        bannerMessage = nil

        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.connectionManager.awaitForegroundRecovery()
            guard !Task.isCancelled else { return }

            let coalescer = self.coalescer

            // 1. Prefer native PTY streaming over Sonde Edge WebSocket (~20ms attach, zero login shell lag).
            let edge: SondeEdgeClient?
            if let active = self.connectionManager.activeEdgeClient(for: self.target.machine.id) {
                edge = active
            } else {
                edge = await self.connectionManager.ensureEdgeClient(for: self.target.machine, forceProbe: false)
            }

            if let edge, edge.isConnected {
                let ptyId = "pty-\(UUID().uuidString.prefix(8))"
                let agentTarget: String?
                let cwd: String?
                switch self.target {
                case .herdrAgent(_, let agent, _):
                    agentTarget = agent.attachTarget
                    cwd = agent.effectiveCwd
                case .herdrPane(_, let pane, _):
                    agentTarget = nil
                    cwd = pane.effectiveCwd
                case .edgeSession(_, let session):
                    agentTarget = nil
                    cwd = session.cwd
                case .plainShell(_, let dir):
                    agentTarget = nil
                    cwd = dir
                }

                do {
                    try await withCheckedThrowingContinuation { (exitCont: CheckedContinuation<Void, Error>) in
                        let finishOnce = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: exitCont)
                        let resumeExit: @Sendable (Result<Void, Error>) -> Void = { result in
                            if let cont = finishOnce.withLock({ c -> CheckedContinuation<Void, Error>? in
                                let existing = c
                                c = nil
                                return existing
                            }) {
                                cont.resume(with: result)
                            }
                        }

                        Task {
                            do {
                                try await edge.openPTY(
                                    ptyId: ptyId,
                                    agentTarget: agentTarget,
                                    command: nil,
                                    cwd: cwd,
                                    cols: self.lastCols,
                                    rows: self.lastRows,
                                    onOutput: { [weak self] bytes in
                                        coalescer.enqueue(bytes) { [weak self] batched in
                                            let textChunk = String(decoding: batched, as: UTF8.self)
                                            Task { @MainActor [weak self] in
                                                guard let self else { return }
                                                self.terminalView?.feed(byteArray: batched[...])
                                                self.appendToRollingOutput(textChunk)
                                            }
                                        }
                                    },
                                    onExit: { reason in
                                        if let reason, !reason.isEmpty {
                                            resumeExit(.failure(SondeEdgeError.rpcFailed(reason)))
                                        } else {
                                            resumeExit(.success(()))
                                        }
                                    }
                                )
                                await MainActor.run {
                                    self.activeEdgePTY = (edge, ptyId)
                                    self.phase = .live
                                }
                            } catch {
                                resumeExit(.failure(error))
                            }
                        }
                    }
                    if !Task.isCancelled {
                        self.activeEdgePTY = nil
                        self.phase = .ended("终端会话已结束")
                    }
                    return
                } catch is CancellationError {
                    edge.closePTY(ptyId: ptyId)
                    self.activeEdgePTY = nil
                    self.phase = .idle
                    return
                } catch {
                    edge.closePTY(ptyId: ptyId)
                    self.activeEdgePTY = nil
                    // If Edge PTY never went live, fall back seamlessly to Citadel SSH PTY below!
                    if self.phase == .live {
                        self.phase = .ended(SSHErrorFormatter.userMessage(for: error))
                        return
                    }
                }
            }

            // 2. Fallback: live SSH PTY via Citadel (`withPTY`).
            let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true,
                term: "xterm-256color",
                terminalCharacterWidth: lastCols,
                terminalRowHeight: lastRows,
                terminalPixelWidth: 0,
                terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])
            )
            let startupCommand = buildStartupCommand()

            var didRetryStale = false
            while !Task.isCancelled {
                do {
                    let ssh = try await connectionManager.client(for: target.machine)
                    try await Self.runPTYLoop(
                        ssh: ssh,
                        request: ptyRequest,
                        startupCommand: startupCommand,
                        onReady: { [weak self] boxedWriter in
                            Task { @MainActor [weak self] in
                                self?.writer = boxedWriter
                                self?.phase = .live
                            }
                        },
                        onBytes: { [weak self] bytes in
                            coalescer.enqueue(bytes) { [weak self] batched in
                                let textChunk = String(decoding: batched, as: UTF8.self)
                                Task { @MainActor [weak self] in
                                    guard let self else { return }
                                    self.terminalView?.feed(byteArray: batched[...])
                                    self.appendToRollingOutput(textChunk)
                                }
                            }
                        }
                    )

                    if !Task.isCancelled {
                        phase = .ended("终端会话已结束")
                    }
                    break
                } catch is CancellationError {
                    phase = .idle
                    break
                } catch {
                    if phase != .live && !didRetryStale && SSHErrorFormatter.isRetriableTransportError(error) {
                        didRetryStale = true
                        await connectionManager.invalidateClient(machineID: target.machine.id)
                        continue
                    }
                    phase = .ended(SSHErrorFormatter.userMessage(for: error))
                    break
                }
            }
            writer = nil
        }
    }

    // MARK: - Input & Media Actions

    func sendBytes(_ bytes: [UInt8]) {
        if let edgePTY = activeEdgePTY {
            edgePTY.client.sendPTYInput(ptyId: edgePTY.ptyId, bytes: bytes)
            return
        }
        guard let writer else { return }
        let bytesCopy = bytes
        Task {
            var buf = ByteBufferAllocator().buffer(capacity: bytesCopy.count)
            buf.writeBytes(bytesCopy)
            try? await writer.raw.write(buf)
        }
    }

    private func returnToComposer(_ text: String, reason: String) {
        if let message = outgoing.messages.last(where: { $0.text == text && $0.phase == .sending }) {
            outgoing.remove(message.id)
        }
        showTransientBanner(reason, duration: .seconds(3.5))
        onRestoreDraft?(text)
    }

    /// Sends one after another, in order. Never cancelled: a key press or leaving the screen must not lose a message.
    private func enqueueSend(_ send: @escaping @MainActor () async -> Void) {
        let previous = sendTask
        sendsInFlight += 1
        isSendingMessage = true
        sendTask = Task { [weak self] in
            await previous?.value
            await send()
            guard let self else { return }
            self.sendsInFlight -= 1
            self.isSendingMessage = self.sendsInFlight > 0
        }
    }

    func sendComposerText(
        _ text: String,
        submit: Bool = true,
        v2Attachments: [EdgePromptAttachment] = [],
        onDelivered: (@MainActor () -> Void)? = nil
    ) {
        guard !text.isEmpty || !v2Attachments.isEmpty else { return }

        // Native `sonded` v2 session: send structured prompt + native image/audio attachments directly.
        if let sess = target.edgeSession {
            let messageID = text.isEmpty ? nil : outgoing.append(text, over: latestBlocks)
            finishReveal()
            enqueueSend { [weak self] in
                guard let self else { return }
                do {
                    let edge: SondeEdgeClient
                    if let active = self.connectionManager.activeEdgeClient(for: self.target.machine.id) {
                        edge = active
                    } else if let connected = await self.connectionManager.ensureEdgeClient(for: self.target.machine, forceProbe: true) {
                        edge = connected
                    } else {
                        throw SondeEdgeError.unreachable
                    }
                    try await edge.sendV2Prompt(
                        sessionId: sess.id,
                        cwd: sess.cwd,
                        text: text,
                        attachments: v2Attachments
                    )
                    onDelivered?()
                    self.lastReaderChangeAt = Date()
                    if let messageID { self.outgoing.markDelivered(messageID) }
                } catch {
                    self.returnToComposer(text, reason: "发送未完成，草稿已保留：\(SSHErrorFormatter.userMessage(for: error))")
                }
            }
            return
        }

        // In Reader mode, submit cleanly via Herdr Socket API (no PTY overhead). A normal prompt shows up right away and
        // stays until the agent echoes it; `/slash` commands skip that so panels like `/usage` or `/model` open cleanly.
        // In Terminal mode (including `.herdrPane` when switched to TERM), always write to the live PTY on screen.
        if let paneId = target.herdrPaneId, displayMode == .reader {
            let trimmedCommand = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isSlashCommand = trimmedCommand.hasPrefix("/") && !trimmedCommand.contains("\n")
                && !trimmedCommand.dropFirst().prefix { !$0.isWhitespace }.contains("/")
            let messageID = isSlashCommand ? nil : outgoing.append(text, over: latestBlocks)
            finishReveal()
            enqueueSend { [weak self] in
                guard let self else { return }
                do {
                    if self.isBlindInput {
                        _ = await self.refreshReaderOutput(showSpinner: true)
                        guard self.contentState == .live else {
                            self.returnToComposer(text, reason: "还没连上，草稿已保留")
                            return
                        }
                        // The agent turned out to be waiting for a choice the user had not seen.
                        guard !CachedSessionPresentation.isAwaitingChoice(self.latestBlocks) else {
                            self.returnToComposer(text, reason: "Agent 正在等你选择，草稿已保留")
                            return
                        }
                    }
                    let agentTarget: String? = if case .herdrAgent(_, let agent, _) = self.target {
                        agent.paneId
                    } else {
                        nil
                    }
                    try await self.connectionManager.sendTextToPane(
                        text,
                        paneId: paneId,
                        agentTarget: agentTarget,
                        on: self.target.machine,
                        submit: submit
                    )
                    onDelivered?()
                    if let messageID { self.outgoing.markDelivered(messageID) }
                    self.lastReaderChangeAt = Date()
                    if isSlashCommand { self.shouldSuppressNextReveal = true }
                    // With Edge push active, `sonded` sends the new screen by itself at +40ms/+140ms/+380ms.
                    if self.activeEdgeSubscription?.client.isConnected != true {
                        Task { [weak self] in
                            try? await Task.sleep(for: .milliseconds(isSlashCommand ? 220 : 420))
                            _ = await self?.refreshReaderOutput(showSpinner: false)
                        }
                    }
                } catch {
                    self.returnToComposer(text, reason: "发送未完成，草稿已保留：\(SSHErrorFormatter.userMessage(for: error))")
                }
            }
            return
        }

        // In live PTY mode, use bracketed paste for multiline/long input and separate Enter by a brief
        // paste-boundary pause so Ink/Ratatui TUIs commit the full pasted buffer before submitting.
        let normalized = SSHConnectionManager.normalizedSubmissionText(text)
        let useBracketedPaste = normalized.contains("\n") || normalized.utf8.count > 120
        if useBracketedPaste {
            let pasted = "\u{001B}[200~\(normalized)\u{001B}[201~"
            sendBytes(Array(pasted.utf8))
            if submit {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    self?.sendBytes([0x0D])
                }
            }
        } else {
            let payload = normalized + (submit ? "\r" : "")
            sendBytes(Array(payload.utf8))
        }
        onDelivered?()
    }

    func sendShortcutKey(herdrKeyName: String, rawSequence: String) {
        if target.herdrPaneId != nil, displayMode == .reader {
            sendKeySequence([herdrKeyName])
            return
        }
        sendBytes(Array(rawSequence.utf8))
    }

    /// Emergency interrupt for a runaway agent in Reader mode (sends native cancel for v2, ESC for Herdr, Ctrl+C in TERM).
    func sendEmergencyStop() {
        if let sess = target.edgeSession {
            Task { [weak self] in
                guard let self else { return }
                guard let edge = self.connectionManager.activeEdgeClient(for: self.target.machine.id) else {
                    self.showTransientBanner("Edge 未连接，无法中断", duration: .seconds(2))
                    return
                }
                do {
                    try await edge.cancelV2Turn(sessionId: sess.id)
                    self.showTransientBanner("已发送原生中断信号 (CANCEL)", duration: .seconds(1.8))
                } catch {
                    self.showTransientBanner("中断失败：\(SSHErrorFormatter.userMessage(for: error))", duration: .seconds(2.5))
                }
            }
            return
        }
        if displayMode == .reader, target.herdrPaneId != nil {
            sendKeySequence(["escape"])
            showTransientBanner("已发送中断信号 (ESC)", duration: .seconds(1.8))
        } else {
            sendBytes([0x03])
        }
    }

    /// Sends one or more `herdr pane send-keys` keystrokes (or handles native v2 approval responses)
    /// with anti-double-tap locking.
    func sendKeySequence(_ keys: [String]) {
        guard !keys.isEmpty else { return }

        // Intercept native v2 approval action keys emitted by `StructuredSessionReducer.makeApprovalPanel`.
        if let sess = target.edgeSession,
           let first = keys.first,
           let decoded = EdgeV2ApprovalKey.decode(first) {
            guard !isSendingKeySequence else { return }
            isSendingKeySequence = true
            pendingActionTask?.cancel()
            pendingActionTask = Task { [weak self] in
                guard let self else { return }
                defer { self.isSendingKeySequence = false }
                do {
                    try await self.connectionManager.respondV2Approval(
                        sessionId: sess.id,
                        approvalId: decoded.approvalId,
                        optionId: decoded.optionId,
                        on: self.target.machine
                    )
                    self.lastReaderChangeAt = Date()
                } catch {
                    if SSHErrorFormatter.isCancellation(error) { return }
                    self.showTransientBanner("审批提交失败：\(SSHErrorFormatter.userMessage(for: error))", duration: .seconds(3))
                }
            }
            return
        }

        guard let paneId = target.herdrPaneId else { return }
        guard !isSendingKeySequence else { return }
        if isBlindInput {
            showTransientBanner("正在同步最新状态，请同步完成后再点", duration: .seconds(2))
            pendingActionTask?.cancel()
            pendingActionTask = Task { [weak self] in
                guard let self else { return }
                _ = await self.refreshReaderOutput(showSpinner: true)
            }
            return
        }
        isSendingKeySequence = true
        pendingActionTask?.cancel()
        pendingActionTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isSendingKeySequence = false }
            do {
                self.shouldSuppressNextReveal = true
                try await self.connectionManager.sendKeysToPane(keys, paneId: paneId, on: self.target.machine)
                self.lastReaderChangeAt = Date()
                if self.activeEdgeSubscription?.client.isConnected != true {
                    try? await Task.sleep(for: .milliseconds(160))
                    guard !Task.isCancelled else { return }
                    _ = await self.refreshReaderOutput(showSpinner: false)
                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled else { return }
                    _ = await self.refreshReaderOutput(showSpinner: false)
                }
            } catch {
                if SSHErrorFormatter.isCancellation(error) { return }
                self.showTransientBanner("按键发送失败：\(SSHErrorFormatter.userMessage(for: error))", duration: .seconds(3))
            }
        }
    }

    func updateTerminalSize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        lastCols = cols
        lastRows = rows
        if let edgePTY = activeEdgePTY {
            edgePTY.client.resizePTY(ptyId: edgePTY.ptyId, cols: cols, rows: rows)
            return
        }
        guard let writer else { return }
        Task {
            try? await writer.raw.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
        }
    }

    func submitComposer(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent = attachments.visibleItems.filter { $0.remotePath != nil }

        if target.isNativeV2 {
            let v2Atts: [EdgePromptAttachment] = sent.compactMap { item in
                guard let path = item.remotePath else { return nil }
                let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
                let isImage = ["png", "jpg", "jpeg", "webp", "gif", "heic"].contains(ext)
                let isAudio = ["mp3", "wav", "m4a", "ogg", "aac"].contains(ext)
                let kind = isImage ? "image" : (isAudio ? "audio" : "file")
                return EdgePromptAttachment(kind: kind, path: path, mime: nil)
            }
            guard !trimmed.isEmpty || !v2Atts.isEmpty else { return }
            let ids = sent.map(\.id)
            attachments.setHidden(ids, true)
            latestDraftText = ""
            pendingSubmission = (trimmed, trimmed, ids)
            sendComposerText(trimmed, submit: true, v2Attachments: v2Atts) { [weak self] in
                guard let self else { return }
                pendingSubmission = nil
                attachments.clearSent(ids)
                saveDraft(latestDraftText)
            }
            return
        }

        var parts: [String] = sent.compactMap(\.remotePath)
        if !trimmed.isEmpty {
            parts.append(trimmed)
        }
        let combined = parts.joined(separator: " ")
        guard !combined.isEmpty else { return }
        // Chips leave the composer now but stay recoverable until the host has the prompt.
        let ids = sent.map(\.id)
        attachments.setHidden(ids, true)
        latestDraftText = ""
        pendingSubmission = (combined, trimmed, ids)
        sendComposerText(combined, submit: true) { [weak self] in
            guard let self else { return }
            pendingSubmission = nil
            attachments.clearSent(ids)
            saveDraft(latestDraftText)
        }
    }

    /// Undelivered prompt split back into what the user typed and attached.
    func recoverSubmission(_ combined: String) -> String {
        guard let pending = pendingSubmission, pending.combined == combined else { return combined }
        pendingSubmission = nil
        attachments.setHidden(pending.ids, false)
        return pending.text
    }

    @ObservationIgnored private var pendingSubmission: (combined: String, text: String, ids: [UUID])?

    func stage(_ urls: [URL]) async {
        for url in urls {
            do {
                try await attachments.stage(contentsOf: url)
            } catch {
                showTransientBanner(error.localizedDescription, duration: .seconds(3))
            }
        }
    }

    func stage(data: Data, filename: String) async {
        do {
            try await attachments.stage(data: data, filename: filename)
        } catch {
            showTransientBanner(error.localizedDescription, duration: .seconds(3))
        }
    }

    func uploadAndInsertImage(imageData: Data, filename: String, promptPrefix: String? = nil) async {
        isUploadingImage = true
        defer { isUploadingImage = false }

        do {
            let remotePath = try await connectionManager.uploadImage(imageData, filename: filename, to: target.machine)
            let message: String
            if let promptPrefix, !promptPrefix.isEmpty {
                message = "\(promptPrefix) \(remotePath)"
            } else {
                message = remotePath + " "
            }
            sendComposerText(message, submit: promptPrefix != nil)
            showTransientBanner("已上传并发送：\(URL(fileURLWithPath: remotePath).lastPathComponent)", duration: .seconds(2.2))
        } catch {
            if SSHErrorFormatter.isCancellation(error) { return }
            showTransientBanner("图片上传失败：\(SSHErrorFormatter.userMessage(for: error))", duration: .seconds(3.5))
        }
    }

    // MARK: - Helpers

    private var isHerdrPaneTarget: Bool {
        if case .herdrPane = target { return true }
        return false
    }

    private nonisolated static func runPTYLoop(
        ssh: SendableSSHClient,
        request: SSHChannelRequestEvent.PseudoTerminalRequest,
        startupCommand: String?,
        onReady: @escaping @Sendable (SendableTTYWriter) -> Void,
        onBytes: @escaping @Sendable ([UInt8]) -> Void
    ) async throws {
        try await ssh.raw.withPTY(request) { inbound, outbound in
            let boxedWriter = SendableTTYWriter(outbound)
            onReady(boxedWriter)

            if let startupCommand {
                try await outbound.write(ByteBuffer(string: startupCommand + "\n"))
            }

            for try await chunk in inbound {
                if Task.isCancelled { break }
                let buffer: ByteBuffer
                switch chunk {
                case .stdout(let b), .stderr(let b):
                    buffer = b
                }
                let bytes = Array(buffer.readableBytesView)
                if !bytes.isEmpty {
                    onBytes(bytes)
                }
            }
        }
    }

    private func buildStartupCommand() -> String? {
        switch target {
        case .herdrAgent(let machine, let agent, _):
            let quotedTarget = ShellEscaping.quote(agent.attachTarget)
            let herdr = connectionManager.effectiveHerdrPrefix(for: machine)
            // When `herdr` resolves to a direct quoted absolute path (no shell snippet), skip wrapping
            // in an extra `sh -lc` login shell to save 300-800ms of rc-file startup overhead.
            if !herdr.contains(";") {
                return "exec \(herdr) agent attach \(quotedTarget) --takeover"
            }
            return "exec sh -lc \(ShellEscaping.quote("\(herdr) agent attach \(quotedTarget) --takeover"))"
        case .herdrPane(_, let pane, _):
            if let cwd = pane.effectiveCwd {
                return "cd \(ShellEscaping.quote(cwd))"
            }
            return nil
        case .edgeSession(_, let session):
            if let cwd = session.cwd, !cwd.isEmpty {
                return "cd \(ShellEscaping.quote(cwd))"
            }
            return nil
        case .plainShell(_, let dir):
            if let dir, !dir.isEmpty {
                return "cd \(ShellEscaping.quote(dir))"
            }
            return nil
        }
    }

    private func appendToRollingOutput(_ chunk: String) {
        rollingOutput.append(chunk)
        if rollingOutput.count > Self.maxScanChars * 2 {
            rollingOutput = String(rollingOutput.suffix(Self.maxScanChars))
        }
        scheduleBackgroundDetection(for: String(rollingOutput.suffix(Self.maxScanChars)))
    }

    private func scheduleBackgroundDetection(for textSlice: String) {
        scanTask?.cancel()
        let machine = target.machine
        let cwd = target.effectiveCwd
        let home = connectionManager.runtime(for: machine.id).remoteHomeDir

        scanTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let links = LinkDetector.detect(in: textSlice, machine: machine)
            let files = RemoteFileDetector.detect(in: textSlice, cwd: cwd, homeDir: home)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.detectedLinks != links {
                    self.detectedLinks = links
                }
                if self.detectedFiles != files {
                    self.detectedFiles = files
                }
            }
        }
    }

    #if DEBUG
    /// Plays recorded screens (`[[milliseconds, text], …]`) through the live pipeline; "### SENT …" acts as a sent prompt.
    private func replayFrames(at path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let frames = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else { return }
        Task { [weak self] in
            var previous: Double?
            for frame in frames {
                guard let self, let at = (frame.first as? NSNumber)?.doubleValue, let text = frame.last as? String else { return }
                try? await Task.sleep(for: .milliseconds(max(0, at - (previous ?? at))))
                previous = at
                if text.hasPrefix("### SENT ") {
                    self.outgoing.markDelivered(self.outgoing.append(String(text.dropFirst(9)), over: self.latestBlocks))
                    self.finishReveal()
                    continue
                }
                await self.applyFormattedPipeline(
                    rawInput: self.knownRemote?.text ?? "", stitchNext: text, checksum: nil,
                    receivedLines: Self.rawLineCount(in: text), requestedLines: 320, now: Date(), elapsedSinceLastPoll: 0.1
                )
            }
        }
    }

    private func seedDemoReaderIfNeeded() {
        guard readerBlocks.isEmpty else { return }
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-replayFrames"), index + 1 < args.count {
            replayFrames(at: args[index + 1])
            return
        }
        let fixture = args.firstIndex(of: "-readerFixture")
            .flatMap { $0 + 1 < args.count ? try? String(contentsOfFile: args[$0 + 1], encoding: .utf8) : nil }
        let sample = fixture ?? """
        ❯ 尝试一下 Teenage Engineering 风格的视觉重构，并支持 `/compact` 指令提示和语法高亮

        ● Read Sonde/Sources/Design/TEDesign.swift
        ● Edit Sonde/Sources/Terminal/TerminalSessionView.swift
        ● Bash xcodebuild test -scheme Sonde

        ● Running 3 subagents…
        ├─ UIKit Chat Core Architect (sonde-engineer) · completed — 创建 TEChatContainerView.swift
        │  ⎿ Write Sonde/Sources/Terminal/TEChatContainerView.swift
        ├─ Table & Subagent Parser Engineer (sonde-engineer) · running — 解析 TUI 多行表格与 Subagent 树
        │  ⎿ Edit Sonde/Sources/Models/ReaderFormatter.swift
        └─ TE Reader UI Components Engineer (sonde-engineer) · completed — 创建 TEReaderModules.swift

        ## Teenage Engineering 工业设计语言已落地

        | 模块 | 机制 | 状态 |
        | --- | --- | --- |
        | 键盘底座 | `inputAccessoryView` + 全屏 `UICollectionView` | VALID |
        | 表格模块 | TUI 盒线与 Markdown 管道表自动回流 | VALID |
        | Subagent | OP-1 多通道机架卡片 + 可展开步骤轨 | VALID |

        这一版按 **OP-1 / OP-XY** 的四色编码思路重新设计，去掉了键盘上方的冗余附件栏，并把媒体统一收纳进顶部抽屉：

        1. 机身采用 `TE.chassis`（浅色 `#ECECE8` / 深色 `#111110`）配 `0.75pt` 机械分界线。
        2. 语义四色分工明确：安全橙 `#FF4D00` 标动作与 `/compact` 指令，钴蓝标 `TEDesign.swift` 与路径，荧光绿标测试与运行状态。
        3. 图片灯箱改用原生 `UIScrollView` 等比适配，打开即完整全图，支持双指无级缩放与双击放大。

        ```swift
        // OP-1 inspired tactile keycap
        struct TEKeycapButtonStyle: ButtonStyle {
            var accent: Bool = false
            func makeBody(configuration: Configuration) -> some View {
                let scale: CGFloat = configuration.isPressed ? 0.96 : 1.0
                return configuration.label
                    .scaleEffect(scale)
            }
        }
        ```

        本地预览服务已启动在 http://127.0.0.1:5173 ，参考图位于 /tmp/sonde-uploads/photo-1795520782.jpg 。可直接输入 `/review` 或点击顶部回形针查看附件。
        """
        readerText = sample
        loadedRawLineCount = Self.rawLineCount(in: sample)
        hasReachedHistoryStart = true
        showAll(ReaderFormatter.format(sample))
        lastReaderRefresh = Date()
        historyRevision &+= 1
        detectedLinks = LinkDetector.detect(in: sample, machine: target.machine)
        detectedFiles = RemoteFileDetector.detect(in: sample, cwd: target.effectiveCwd, homeDir: "/Users/dev")
    }
    #endif
}
