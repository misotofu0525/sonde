import PhotosUI
import SwiftUI
import UIKit

enum TEChannelRingResolver {
    /// Deterministic horizontal swipe switching ring:
    /// - From `ALL` (`SpaceProfile.allSpaceID`): includes all agents across all spaces in stable order
    ///   without reordering as the active session crosses space boundaries.
    /// - From any specific Space: strictly restricts switching to agents inside that Space, with its HQ pinned first.
    @MainActor
    static func ring(
        scopeSpaceID: String,
        allAgents: [AggregatedAgentItem],
        spaceStore: SpaceStore,
        remoteHomeLookup: (UUID) -> String?
    ) -> [AggregatedAgentItem] {
        if scopeSpaceID == SpaceProfile.allSpaceID {
            return allAgents
        }
        let scoped = allAgents.filter { spaceStore.space(for: $0.machine).id == scopeSpaceID }
        guard let hq = spaceStore.resolvedHQ(for: scopeSpaceID, in: allAgents, remoteHomeLookup: remoteHomeLookup),
              scoped.contains(where: { $0.cacheKey == hq.cacheKey }) else {
            return scoped
        }
        return [hq] + scoped.filter { $0.cacheKey != hq.cacheKey }
    }

    static func adjacent(
        in ring: [AggregatedAgentItem],
        currentKey: SessionCacheKey,
        delta: Int
    ) -> (item: AggregatedAgentItem, index: Int)? {
        guard ring.count > 1 else { return nil }
        let base = ring.firstIndex(where: { $0.cacheKey == currentKey }) ?? 0
        let nextIdx = ((base + delta) % ring.count + ring.count) % ring.count
        guard ring[nextIdx].cacheKey != currentKey else { return nil }
        return (ring[nextIdx], nextIdx)
    }
}

struct TerminalSessionView: View {
    let target: TerminalSessionTarget
    let machineStore: MachineStore
    let spaceStore: SpaceStore
    let connectionManager: SSHConnectionManager
    let controllerPool: SessionControllerPool
    let channelScopeSpaceID: String
    var onSwitchTarget: ((TerminalSessionTarget) -> Void)? = nil
    var onLaunchAgent: ((AgentLaunchContext) -> Void)? = nil

    @AppStorage("sonde.compressUploads") private var compressUploads = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var controller: TerminalSessionController
    @State private var composerState = SessionComposerState()
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var activeBrowserRequest: BrowserLaunchRequest?
    @State private var activeFilePreview: DetectedRemoteFile?
    @State private var activeAttachmentPreview: OutgoingAttachment?
    @State private var activeTextSelection: ReaderTextSelectionRequest?
    @State private var showArtifactsSheet = false
    @State private var showChannelSwitcher = false
    @State private var showPortPrompt = false
    @State private var showMetadataSheet = false
    @State private var showSnippetsSheet = false
    @State private var showWorkspaceInspector = false
    @State private var showSessionSearch = false
    @State private var sessionSearchQuery = ""
    @State private var channelFlashTask: Task<Void, Never>?
    @FocusState private var isSessionSearchFocused: Bool

    private let sessionCache = SondeCaches.shared.sessions
    private let snippetStore = PromptSnippetStore.shared

    init(
        target: TerminalSessionTarget,
        machineStore: MachineStore,
        spaceStore: SpaceStore,
        connectionManager: SSHConnectionManager,
        controllerPool: SessionControllerPool,
        channelScopeSpaceID: String = SpaceProfile.allSpaceID,
        onSwitchTarget: ((TerminalSessionTarget) -> Void)? = nil,
        onLaunchAgent: ((AgentLaunchContext) -> Void)? = nil
    ) {
        self.target = target
        self.machineStore = machineStore
        self.spaceStore = spaceStore
        self.connectionManager = connectionManager
        self.controllerPool = controllerPool
        self.channelScopeSpaceID = channelScopeSpaceID
        self.onSwitchTarget = onSwitchTarget
        self.onLaunchAgent = onLaunchAgent
        _controller = State(initialValue: controllerPool.controller(for: target, connectionManager: connectionManager))
    }

    private var isAnyModalPresented: Bool {
        showPhotoPicker
            || showCameraPicker
            || showFileImporter
            || activeAttachmentPreview != nil
            || showChannelSwitcher
            || showArtifactsSheet
            || showPortPrompt
            || showMetadataSheet
            || showSnippetsSheet
            || showWorkspaceInspector
            || activeBrowserRequest != nil
            || activeFilePreview != nil
            || activeTextSelection != nil
    }

    private var isReaderLoadingOrErrorEmpty: Bool {
        controller.readerBlocks.isEmpty
            && (controller.isLoadingReader || controller.isAwaitingFirstContent || controller.readerError != nil)
    }

    private var displayedReaderBlocks: [ReaderBlock] {
        let q = sessionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard showSessionSearch, !q.isEmpty else { return controller.readerBlocks }
        return controller.readerBlocks.filter { blockMatchesSearch($0, query: q) }
    }

    private func blockMatchesSearch(_ block: ReaderBlock, query: String) -> Bool {
        switch block {
        case .heading(_, _, let t), .userPrompt(_, let t), .paragraph(_, let t), .blockquote(_, let t), .codeBlock(_, let t):
            return t.lowercased().contains(query)
        case .bulletItem(_, _, _, let t):
            return t.lowercased().contains(query)
        case .statusGroup(_, let steps):
            return steps.contains { $0.text.lowercased().contains(query) }
        case .fileChange(_, let ch):
            if ch.path?.lowercased().contains(query) == true { return true }
            return ch.lines.contains { $0.text.lowercased().contains(query) }
        case .table(_, let headers, let rows):
            return headers.contains { $0.lowercased().contains(query) }
                || rows.contains { $0.contains { $0.lowercased().contains(query) } }
        case .subagentGroup(_, let agents):
            return agents.contains { $0.name.lowercased().contains(query) || ($0.summary?.lowercased().contains(query) == true) }
        case .sessionBanner(_, let b):
            return b.brand.lowercased().contains(query)
                || b.metadata.contains { $0.lowercased().contains(query) }
                || (b.noticeTitle?.lowercased().contains(query) == true)
                || (b.noticeBody?.lowercased().contains(query) == true)
        case .systemEvent(_, let e):
            return e.title.lowercased().contains(query) || (e.detail?.lowercased().contains(query) == true)
        case .metricPanel(_, let p):
            return p.title.lowercased().contains(query)
        case .interactivePanel(_, let p):
            return p.title.lowercased().contains(query)
                || (p.commandPreview?.lowercased().contains(query) == true)
                || p.options.contains { $0.label.lowercased().contains(query) }
        case .divider:
            return false
        }
    }

    private var overlayHitState: TEOverlayHitState {
        let suggestions = composerState.activeSlashSuggestions(
            for: target.agentCLIProfile,
            dynamicCommands: controller.v2Commands
        )
        let hasSlash = !suggestions.isEmpty
        let trayHeight = CGFloat(min(suggestions.count, 5)) * 42 + 44
        let showJump = controller.displayMode == .reader
            && target.supportsReaderMode
            && !composerState.isNearBottom
            && !controller.readerBlocks.isEmpty
            && !hasSlash
        return TEOverlayHitState(
            hasFullScreenMenu: composerState.showSessionMenu,
            hasTopBanner: controller.bannerMessage != nil,
            hasBottomSlashTray: hasSlash,
            slashTrayHeight: trayHeight,
            hasBottomTrailingJumpButton: showJump
        )
    }

    private var currentSpace: SpaceProfile {
        spaceStore.space(for: target.machine)
    }

    private func remoteHome(for machineID: UUID) -> String? {
        connectionManager.runtime(for: machineID).remoteHomeDir
    }

    private var allStableAgents: [AggregatedAgentItem] {
        connectionManager.stableOrderedAgents
    }

    private var currentSpaceHQ: AggregatedAgentItem? {
        spaceStore.resolvedHQ(for: currentSpace.id, in: allStableAgents, remoteHomeLookup: remoteHome)
    }

    private var isCurrentTargetHQ: Bool {
        currentSpaceHQ?.cacheKey == target.cacheKey
    }

    /// Deterministic switching ring locked to the Space where this session was opened (`ALL` = every channel).
    private var switchableSpaceAgents: [AggregatedAgentItem] {
        TEChannelRingResolver.ring(
            scopeSpaceID: channelScopeSpaceID,
            allAgents: allStableAgents,
            spaceStore: spaceStore,
            remoteHomeLookup: remoteHome
        )
    }

    private var currentAgentItem: AggregatedAgentItem? {
        allStableAgents.first { $0.cacheKey == target.cacheKey }
    }

    private var canSwipeChannels: Bool {
        onSwitchTarget != nil && switchableSpaceAgents.count > 1
    }

    private var resolvedCurrentTitle: String {
        let summary = sessionCache.summaries[target.cacheKey]
        if let item = currentAgentItem {
            return spaceStore.resolvedTitle(for: item, summary: summary)
        }
        return spaceStore.resolvedTitle(for: target, summary: summary)
    }

    private func adjacentAgentEntry(delta: Int) -> (item: AggregatedAgentItem, index: Int)? {
        TEChannelRingResolver.adjacent(in: switchableSpaceAgents, currentKey: target.cacheKey, delta: delta)
    }

    private func swipePreview(for delta: Int, isReadyToCommit: Bool) -> SwitcherSwipePreview? {
        let ring = switchableSpaceAgents
        guard let entry = adjacentAgentEntry(delta: delta) else { return nil }
        let item = entry.item
        let summary = sessionCache.summaries[item.cacheKey]
        return SwitcherSwipePreview(
            directionLabel: delta > 0 ? "NEXT →" : "← PREV",
            positionLabel: "\(entry.index + 1)/\(ring.count)",
            project: item.projectName ?? item.workspaceLabel,
            title: spaceStore.resolvedTitle(for: item, summary: summary),
            status: item.agent.agentStatus,
            isReadyToCommit: isReadyToCommit
        )
    }

    private func flashLandedChannelPreview(for item: AggregatedAgentItem, index: Int, total: Int) {
        channelFlashTask?.cancel()
        let summary = sessionCache.summaries[item.cacheKey]
        composerState.swipePreview = SwitcherSwipePreview(
            directionLabel: "CH \(index + 1)/\(total)",
            positionLabel: channelScopeSpaceID == SpaceProfile.allSpaceID ? "ALL" : currentSpace.displayName.uppercased(),
            project: item.projectName ?? item.workspaceLabel,
            title: spaceStore.resolvedTitle(for: item, summary: summary),
            status: item.agent.agentStatus,
            isReadyToCommit: true
        )
        channelFlashTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled else { return }
            composerState.swipePreview = nil
        }
    }

    private func openChannelDrawer() {
        guard onSwitchTarget != nil else { return }
        channelFlashTask?.cancel()
        composerState.showSessionMenu = false
        composerState.swipePreview = nil
        composerState.dismissKeyboard()
        TEHaptics.soft()
        withAnimation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion)) {
            showChannelSwitcher = true
        }
    }

    private func closeChannelDrawer() {
        withAnimation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion)) {
            showChannelSwitcher = false
        }
    }

    private func switchToAgentItem(_ item: AggregatedAgentItem) {
        guard let onSwitchTarget else { return }
        let isHQ = spaceStore.isHQ(item, in: allStableAgents, remoteHomeLookup: remoteHome)
        let nextTarget = item.terminalTarget
        spaceStore.recordVisitedSession(nextTarget, isHQ: isHQ)
        TEHaptics.click()
        onSwitchTarget(nextTarget)
    }

    private func stepChannel(by delta: Int) {
        let ring = switchableSpaceAgents
        guard let entry = adjacentAgentEntry(delta: delta) else {
            composerState.swipePreview = nil
            return
        }
        switchToAgentItem(entry.item)
        flashLandedChannelPreview(for: entry.item, index: entry.index, total: ring.count)
    }

    private func bindControllerCallbacks(_ ctrl: TerminalSessionController) {
        ctrl.onRestoreDraft = { [weak ctrl, composerState] combined in
            guard let ctrl else { return }
            let text = ctrl.recoverSubmission(combined)
            guard !text.isEmpty else { return }
            composerState.text = composerState.text.isEmpty ? text : text + "\n" + composerState.text
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                TerminalSessionTopBar(
                    target: target,
                    space: currentSpace,
                    controller: controller,
                    composerState: composerState,
                    canEditMetadata: currentAgentItem != nil,
                    onDismiss: { dismiss() },
                    onOpenDeck: { openChannelDrawer() },
                    onOpenMetadata: {
                        composerState.dismissKeyboard()
                        showMetadataSheet = true
                    },
                    onOpenArtifacts: { showArtifactsSheet = true }
                )

                if showSessionSearch {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(TE.inkMuted)
                        TextField("搜索当前会话内容…", text: $sessionSearchQuery)
                            .font(.system(size: 13))
                            .foregroundStyle(TE.ink)
                            .focused($isSessionSearchFocused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !sessionSearchQuery.isEmpty {
                            Text("\(displayedReaderBlocks.count)")
                                .font(TE.silkscreen(9, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(TE.orange)
                        }
                        Button("DONE") {
                            TEHaptics.soft()
                            isSessionSearchFocused = false
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                sessionSearchQuery = ""
                                showSessionSearch = false
                            }
                        }
                        .font(TE.silkscreen(9, weight: .bold))
                        .foregroundStyle(TE.inkSecondary)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(TE.panel)
                    TEHairline()
                }

                TEChatSessionContainer(
                    sessionSwitchKey: "\(target.cacheKey.machineID.uuidString):\(target.cacheKey.paneID)",
                    isReaderMode: controller.displayMode == .reader && target.supportsReaderMode,
                    isLoadingEmpty: isReaderLoadingOrErrorEmpty,
                    blocks: displayedReaderBlocks,
                    insertedBlockIDs: controller.insertedBlockIDs,
                    liveRevealBlockIDs: controller.liveRevealBlockIDs,
                    liveRevealDeadline: controller.liveRevealDeadline,
                    pendingOutgoingText: controller.pendingOutgoingText,
                    streamRevision: controller.streamRevision,
                    historyRevision: controller.historyRevision,
                    scrollToBottomToken: composerState.scrollToBottomToken,
                    isModalPresented: isAnyModalPresented,
                    canSwipeChannels: canSwipeChannels,
                    overlayHitState: overlayHitState,
                    viewState: controller.viewState,
                    onNearBottomChanged: { nearBottom in
                        if composerState.isNearBottom != nearBottom {
                            composerState.isNearBottom = nearBottom
                        }
                    },
                    onKeyboardVisibilityChanged: { visible in
                        if composerState.isKeyboardVisible != visible {
                            composerState.isKeyboardVisible = visible
                        }
                    },
                    onBindDismissKeyboard: { handler in
                        composerState.reclaimDockResponder = handler
                    },
                    onBindSyncComposerText: { handler in
                        composerState.syncDockTextView = handler
                    },
                    onRefresh: {
                        await controller.loadOlderReaderHistory()
                    },
                    onTapReaderBackground: {
                        composerState.isKeyboardVisible = false
                        composerState.isFocused = false
                    },
                    onCopyBlockText: { text, label in
                        TEHaptics.click()
                        UIPasteboard.general.string = text
                        controller.showTransientBanner(label)
                    },
                    onSelectBlockText: { blockText, turnText in
                        TEHaptics.soft()
                        composerState.dismissKeyboard()
                        activeTextSelection = ReaderTextSelectionRequest(
                            blockText: blockText,
                            turnText: turnText
                        )
                    },
                    onChannelSwipeChanged: { delta, _, willCommit in
                        channelFlashTask?.cancel()
                        composerState.swipePreview = swipePreview(for: delta, isReadyToCommit: willCommit)
                    },
                    onChannelSwipeEnded: { committedDelta in
                        if let delta = committedDelta {
                            stepChannel(by: delta)
                        } else {
                            channelFlashTask?.cancel()
                            composerState.swipePreview = nil
                        }
                    }
                ) {
                    SessionTelemetryStripView(
                        target: target,
                        space: currentSpace,
                        resolvedTitle: resolvedCurrentTitle,
                        isHQ: false,
                        controller: controller,
                        canEditMetadata: currentAgentItem != nil,
                        onTap: {
                            if currentAgentItem != nil {
                                composerState.dismissKeyboard()
                                showMetadataSheet = true
                            } else {
                                openChannelDrawer()
                            }
                        },
                        onLoadOlderHistory: {
                            TEHaptics.soft()
                            Task { await controller.loadOlderReaderHistory() }
                        }
                    )
                } emptyState: {
                    TerminalSessionEmptyStateView(controller: controller)
                } blockRow: { block, isFreshInsert, isLiveReveal in
                    ReaderBlockRow(
                        block: block,
                        isNewlyInserted: isFreshInsert,
                        allowLiveReveal: isLiveReveal,
                        onCopyCode: { code in
                            TEHaptics.click()
                            UIPasteboard.general.string = code
                            controller.showTransientBanner("COPIED SNIPPET")
                        },
                        onCopyTable: { markdown in
                            TEHaptics.click()
                            UIPasteboard.general.string = markdown
                            controller.showTransientBanner("COPIED TABLE MD")
                        },
                        onSendKeys: { keys in
                            controller.sendKeySequence(keys)
                        },
                        onOpenFile: { rawPath in
                            TEHaptics.click()
                            composerState.dismissKeyboard()
                            let resolved = resolveRemoteFilePath(rawPath)
                            let name = resolved.split(separator: "/").last.map(String.init) ?? resolved
                            activeFilePreview = DetectedRemoteFile(path: resolved, kind: FileKind(filename: name))
                        }
                    )
                    .equatable()
                    .environment(\.openURL, OpenURLAction { url in
                        handleInlineURL(url)
                        return .handled
                    })
                } pendingBubble: { _ in
                    OutgoingMessagesView(messages: controller.outgoing.messages, controller: controller)
                } terminalContent: {
                    TerminalLiveCanvasView(
                        target: target,
                        controller: controller,
                        onOpenURL: { openExternalOrLocalURL($0) }
                    )
                } overlay: {
                    TerminalSessionOverlayView(
                        target: target,
                        connectionManager: connectionManager,
                        controller: controller,
                        composerState: composerState,
                        canSwitchChannel: onSwitchTarget != nil,
                        canEditMetadata: currentAgentItem != nil,
                        onOpenChannelSwitcher: { openChannelDrawer() },
                        onOpenMetadata: {
                            composerState.dismissKeyboard()
                            showMetadataSheet = true
                        },
                        onOpenArtifacts: { showArtifactsSheet = true },
                        onOpenPortPrompt: { showPortPrompt = true },
                        onOpenWorkspaceInspector: {
                            composerState.dismissKeyboard()
                            showWorkspaceInspector = true
                        },
                        onOpenSnippets: {
                            composerState.dismissKeyboard()
                            showSnippetsSheet = true
                        },
                        onToggleSearch: {
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                showSessionSearch.toggle()
                                isSessionSearchFocused = showSessionSearch
                                if !showSessionSearch { sessionSearchQuery = "" }
                            }
                        }
                    )
                } dock: {
                    TerminalSessionComposerDock(
                        target: target,
                        controller: controller,
                        composerState: composerState,
                        onOpenPhotoPicker: { showPhotoPicker = true },
                        onOpenCameraPicker: {
                            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                showCameraPicker = true
                            } else {
                                controller.showTransientBanner("当前设备不支持相机")
                            }
                        },
                        onOpenFileImporter: { showFileImporter = true },
                        onOpenPortPrompt: { showPortPrompt = true },
                        onOpenSnippets: {
                            composerState.dismissKeyboard()
                            showSnippetsSheet = true
                        },
                        onOpenWorkspaceInspector: {
                            composerState.dismissKeyboard()
                            showWorkspaceInspector = true
                        },
                        onToggleSearch: {
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                showSessionSearch.toggle()
                                isSessionSearchFocused = showSessionSearch
                                if !showSessionSearch { sessionSearchQuery = "" }
                            }
                        },
                        onPasteClipboard: {
                            Task { await AttachmentImport.stagePasteboard(compress: compressUploads, into: controller) }
                        },
                        onPreviewAttachment: { activeAttachmentPreview = $0 }
                    )
                }
                .ignoresSafeArea(.all, edges: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)

            if showChannelSwitcher {
                SpaceDeckView(
                    presentation: .overlay(currentCacheKey: target.cacheKey),
                    machineStore: machineStore,
                    spaceStore: spaceStore,
                    connectionManager: connectionManager,
                    onSelectTarget: { nextTarget in
                        closeChannelDrawer()
                        if nextTarget.cacheKey != target.cacheKey {
                            onSwitchTarget?(nextTarget)
                        }
                    },
                    onLaunchAgent: { ctx in
                        closeChannelDrawer()
                        onLaunchAgent?(ctx)
                    },
                    onCloseOverlay: { closeChannelDrawer() }
                )
                .transition(
                    TEMotion.transition(
                        .opacity.combined(with: .scale(scale: 0.96)),
                        reduceMotion: reduceMotion
                    )
                )
                .zIndex(20)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .background(TEInteractivePopEnabler(isEnabled: !showChannelSwitcher))
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-showSlashDemo") {
                composerState.text = "/"
            }
            #endif
            if composerState.text.isEmpty {
                composerState.text = controller.savedDraftText
            }
            bindControllerCallbacks(controller)
            spaceStore.recordVisitedSession(target, isHQ: isCurrentTargetHQ)
            controller.onAppear()
        }
        .onChange(of: target) { _, newTarget in
            controller.onDisappear()
            let nextController = controllerPool.controller(for: newTarget, connectionManager: connectionManager)
            controller = nextController
            composerState.text = nextController.savedDraftText
            composerState.dismissedSlashText = nil
            composerState.showInsertTools = false
            composerState.showSessionMenu = false
            composerState.swipePreview = nil
            bindControllerCallbacks(nextController)
            let nextIsHQ = spaceStore.resolvedHQ(
                for: spaceStore.space(for: newTarget.machine).id,
                in: allStableAgents,
                remoteHomeLookup: remoteHome
            )?.cacheKey == newTarget.cacheKey
            spaceStore.recordVisitedSession(newTarget, isHQ: nextIsHQ)
            nextController.onAppear()
        }
        .onDisappear {
            channelFlashTask?.cancel()
            channelFlashTask = nil
            controller.onDisappear()
        }
        .sheet(isPresented: $showMetadataSheet) {
            if let item = currentAgentItem {
                AgentMetadataSheet(
                    item: item,
                    spaceStore: spaceStore,
                    isCurrentHQ: isCurrentTargetHQ,
                    remoteHomeDir: remoteHome(for: item.machine.id)
                )
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                controller.handleReturnToForeground()
            case .background:
                controller.handleEnterBackground()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: 10,
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            selectedPhotoItems = []
            Task { await AttachmentImport.stage(items, compress: compressUploads, into: controller) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await controller.stage(urls) }
            case .failure(let error):
                controller.showTransientBanner(error.localizedDescription)
            }
        }
        .sheet(isPresented: $showArtifactsSheet) {
            ArtifactsSheet(
                links: controller.detectedLinks,
                files: controller.detectedFiles,
                machineID: target.machine.id,
                onOpenLink: { link in
                    showArtifactsSheet = false
                    activeBrowserRequest = BrowserLaunchRequest(link: link, machine: target.machine)
                },
                onCopyTailscaleLink: { link in
                    UIPasteboard.general.string = link.tailscaleURL.absoluteString
                    controller.showTransientBanner("已复制 Tailscale 链接")
                },
                onOpenFile: { file in
                    showArtifactsSheet = false
                    activeFilePreview = file
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $activeBrowserRequest) { req in
            InAppBrowserSheet(
                request: req,
                connectionManager: connectionManager,
                onSendScreenshot: { data, filename in
                    Task {
                        await controller.uploadAndInsertImage(
                            imageData: data,
                            filename: filename,
                            promptPrefix: "内置浏览器当前页面截图（\(req.link.tailscaleURL.absoluteString)）："
                        )
                    }
                },
                onSendConsoleReport: { report in
                    controller.sendComposerText(report, submit: true)
                }
            )
        }
        .sheet(item: $activeFilePreview) { file in
            RemoteFilePreviewView(path: file.path, machine: target.machine, connectionManager: connectionManager) { path in
                composerState.text += (composerState.text.isEmpty || composerState.text.hasSuffix(" ") ? "" : " ") + path + " "
            }
        }
        .sheet(item: $activeAttachmentPreview) { item in
            OutgoingAttachmentPreview(item: item)
        }
        .sheet(isPresented: $showPortPrompt) {
            TEPortForwardSheet(machineName: target.machine.name) { port in
                if let url = URL(string: "http://127.0.0.1:\(port)/") {
                    openExternalOrLocalURL(url)
                }
            }
            .presentationDetents([.height(310)])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $activeTextSelection) { req in
            TESelectTextSheet(request: req) { bannerLabel in
                controller.showTransientBanner(bannerLabel)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSnippetsSheet) {
            PromptSnippetsSheet(
                cliCode: target.agentCLIProfile?.displayCode,
                store: snippetStore
            ) { body, autoSubmit in
                if autoSubmit {
                    controller.sendComposerText(body, submit: true)
                } else {
                    let prefix = composerState.text.isEmpty || composerState.text.hasSuffix("\n") ? "" : "\n"
                    composerState.setProgrammaticText(composerState.text + prefix + body)
                    composerState.requestFocus()
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showWorkspaceInspector) {
            WorkspaceInspectorSheet(
                machine: target.machine,
                rootPath: target.effectiveCwd ?? connectionManager.runtime(for: target.machine.id).remoteHomeDir ?? "~",
                connectionManager: connectionManager,
                onInsertReference: { refPath in
                    let sep = composerState.text.isEmpty || composerState.text.hasSuffix(" ") ? "" : " "
                    composerState.setProgrammaticText(composerState.text + sep + refPath + " ")
                    composerState.requestFocus()
                },
                onPreviewRemoteFile: { file in
                    activeFilePreview = file
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showCameraPicker) {
            TECameraPickerView { image in
                guard let encoded = ImageUploadEncoder.encode(image, compress: compressUploads) else { return }
                let ts = Int(Date().timeIntervalSince1970)
                Task { await controller.stage(data: encoded.data, filename: "camera-\(ts).\(encoded.fileExtension)") }
            }
            .ignoresSafeArea()
        }
    }

    private func handleInlineURL(_ url: URL) {
        if let rawPath = ReaderInlineStyler.extractFilePath(from: url) {
            TEHaptics.click()
            composerState.dismissKeyboard()
            let resolved = resolveRemoteFilePath(rawPath)
            let name = resolved.split(separator: "/").last.map(String.init) ?? resolved
            activeFilePreview = DetectedRemoteFile(
                path: resolved,
                kind: FileKind(filename: name)
            )
            return
        }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            TEHaptics.click()
            composerState.dismissKeyboard()
            openExternalOrLocalURL(url)
        }
    }

    private func resolveRemoteFilePath(_ raw: String) -> String {
        if raw.hasPrefix("/") { return raw }
        if raw.hasPrefix("~/") {
            if let home = remoteHome(for: target.machine.id), !home.isEmpty {
                let cleanHome = home.hasSuffix("/") ? String(home.dropLast()) : home
                return cleanHome + "/" + raw.dropFirst(2)
            }
            return raw
        }
        if let cwd = target.effectiveCwd, !cwd.isEmpty {
            let cleanCwd = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
            let stripped = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            return cleanCwd + "/" + stripped
        }
        return raw
    }

    private func openExternalOrLocalURL(_ url: URL) {
        let host = url.host()?.lowercased() ?? ""
        let isLocal = LinkDetector.isLocalHost(host)
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        let tsURL = LinkDetector.rewriteToTailscale(url: url, isLocal: isLocal, machine: target.machine)
        let link = DetectedLink(
            id: url.absoluteString,
            rawURL: url,
            tailscaleURL: tsURL,
            isLocalService: isLocal,
            localPort: isLocal ? port : nil
        )
        activeBrowserRequest = BrowserLaunchRequest(link: link, machine: target.machine)
    }
}

private struct SwitcherSwipePreview: Equatable {
    let directionLabel: String
    let positionLabel: String
    let project: String
    let title: String
    let status: HerdrAgentStatus
    let isReadyToCommit: Bool
}

@MainActor
@Observable
private final class SessionComposerState {
    var text = ""
    var dismissedSlashText: String?
    var isKeyboardVisible = false
    var isFocused = false
    var isNearBottom = true
    var showInsertTools = false
    var showReaderKeys = false
    var showSessionMenu = false
    var swipePreview: SwitcherSwipePreview?
    var focusRequestToken = 0
    var scrollToBottomToken = 0
    @ObservationIgnored var reclaimDockResponder: (@MainActor () -> Bool)?
    @ObservationIgnored var syncDockTextView: (@MainActor (String) -> Void)?

    func activeSlashSuggestions(
        for profile: AgentCLIProfile?,
        dynamicCommands: [EdgeSlashCommand] = []
    ) -> [SlashCommandItem] {
        guard let profile else { return [] }
        if let dismissedSlashText, text == dismissedSlashText {
            return []
        }
        let base = SlashCommandCatalog.suggestions(for: text, profile: profile)
        guard !dynamicCommands.isEmpty else { return base }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), !trimmed.contains(" "), !trimmed.contains("\n") else { return [] }
        let query = String(trimmed.dropFirst()).lowercased()
        let dynamicItems = dynamicCommands
            .map(\.asSlashCommandItem)
            .filter { item in
                query.isEmpty
                    || item.command.dropFirst().lowercased().hasPrefix(query)
                    || item.description.lowercased().contains(query)
            }
        var seen = Set<String>()
        var merged: [SlashCommandItem] = []
        for item in dynamicItems + base {
            let key = item.command.lowercased()
            if seen.insert(key).inserted {
                merged.append(item)
            }
        }
        return Array(merged.prefix(12))
    }

    func setProgrammaticText(_ newText: String, dismissedSlash: String? = nil) {
        syncDockTextView?(newText)
        dismissedSlashText = dismissedSlash
        text = newText
    }

    func selectSlashCommand(_ item: SlashCommandItem) {
        let filled = item.command + (item.insertsTrailingSpace ? " " : "")
        setProgrammaticText(filled, dismissedSlash: filled)
        requestFocus()
    }

    func clearForSubmit() {
        setProgrammaticText("", dismissedSlash: nil)
        showInsertTools = false
        requestScrollToBottom()
    }

    func requestFocus() {
        focusRequestToken &+= 1
    }

    func requestScrollToBottom() {
        isNearBottom = true
        scrollToBottomToken &+= 1
    }

    func dismissKeyboard() {
        isKeyboardVisible = false
        isFocused = false
        // Prefer atomic first-responder handoff back to TEChatContainerViewController so the
        // inputAccessoryView dock rides smoothly down with the keyboard and never disappears.
        if reclaimDockResponder?() == true {
            return
        }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct TerminalSessionTopBar: View {
    let target: TerminalSessionTarget
    let space: SpaceProfile
    let controller: TerminalSessionController
    let composerState: SessionComposerState
    let canEditMetadata: Bool
    let onDismiss: () -> Void
    let onOpenDeck: () -> Void
    let onOpenMetadata: () -> Void
    let onOpenArtifacts: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modeSwitchNS

    private var artifactCount: Int {
        controller.detectedLinks.count + controller.detectedFiles.count { $0.kind != .text }
    }

    private var isNetworkActive: Bool {
        controller.isLoadingReader
            || controller.isLoadingOlderHistory
            || controller.isSendingMessage
            || controller.isUploadingImage
            || controller.attachments.isUploading
            || controller.phase == .connecting
    }

    private var connectionPillSpec: (label: String, color: Color, breathing: Bool) {
        let edgeRtt: Int? = if case .edge(_, let rtt, _) = controller.activeTransport { rtt } else { nil }
        if controller.displayMode == .terminal || !target.supportsReaderMode {
            switch controller.phase {
            case .connecting: return ("SYNC", TE.amber, true)
            case .live:
                if let edgeRtt { return ("EDGE PTY · \(edgeRtt)ms", TE.green, false) }
                return ("PTY", TE.green, false)
            case .ended: return ("OFFLINE", TE.red, false)
            case .idle: return ("IDLE", TE.inkMuted, false)
            }
        }
        if controller.isReconnecting {
            return ("RECONNECT", TE.amber, true)
        }
        if controller.readerError != nil {
            return ("OFFLINE", TE.red, false)
        }
        if case .cached(let date) = controller.contentState {
            if controller.isLoadingReader {
                return ("SYNC", TE.amber, true)
            }
            return ("CACHED · \(CacheAge.label(since: date))", TE.amber, false)
        }
        if controller.isLoadingReader && controller.readerBlocks.isEmpty {
            return ("SYNC", TE.amber, true)
        }
        if controller.isAgentActivelyStreaming {
            if let edgeRtt { return ("EDGE · \(edgeRtt)ms", TE.amber, true) }
            return ("LIVE", TE.amber, true)
        }
        if let edgeRtt {
            return ("EDGE · \(edgeRtt)ms", TE.green, false)
        }
        return ("LIVE", TE.green, false)
    }

    var body: some View {
        TETopBar(isLoading: isNetworkActive) {
            HStack(spacing: 8) {
                Button {
                    TEHaptics.soft()
                    composerState.dismissKeyboard()
                    onDismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(TE.ink)
                        .frame(width: 32, height: 30)
                        .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )
                }
                .buttonStyle(TETactileButtonStyle())
                .accessibilityLabel("返回")

                if target.supportsReaderMode && target.supportsTerminalMode {
                    teModeSwitch
                } else if let edgeSess = target.edgeSession {
                    teNativeBadge(edgeSess)
                } else {
                    Text(target.title.uppercased())
                        .font(TE.silkscreen(11, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                }
            }
        } trailing: {
            HStack(spacing: 6) {
                if target.supportsReaderMode {
                    let spec = connectionPillSpec
                    Button {
                        TEHaptics.soft()
                        controller.reconnect()
                    } label: {
                        HStack(spacing: 4.5) {
                            TEBreathingLED(color: spec.color, size: 5, active: spec.breathing)
                            Text(spec.label)
                                .font(TE.silkscreen(8.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(spec.color == TE.green ? TE.inkSecondary : spec.color)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7.5)
                        .frame(height: 30)
                        .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(spec.color == TE.green ? TE.hairline : spec.color.opacity(0.45), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.94))
                    .accessibilityLabel("连接状态 \(spec.label)，轻点刷新")
                }
                if artifactCount > 0 {
                    Button {
                        TEHaptics.click()
                        composerState.dismissKeyboard()
                        onOpenArtifacts()
                    } label: {
                        HStack(spacing: 4) {
                            TELEDDot(color: TE.orange, size: 5, glow: true)
                            Image(systemName: "paperclip")
                                .font(.system(size: 10, weight: .semibold))
                            Text("\(artifactCount)")
                                .font(TE.silkscreen(9.5, weight: .bold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                        }
                        .foregroundStyle(TE.ink)
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(TETactileButtonStyle())
                    .transition(
                        TEMotion.transition(
                            .scale(scale: 0.84).combined(with: .opacity),
                            reduceMotion: reduceMotion
                        )
                    )
                    .accessibilityLabel("链接与媒体附件")
                }

                Button {
                    TEHaptics.soft()
                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                        composerState.showSessionMenu.toggle()
                    }
                } label: {
                    Image(systemName: composerState.showSessionMenu ? "xmark" : "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(composerState.showSessionMenu ? TE.orange : TE.ink)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 30, height: 30)
                        .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(composerState.showSessionMenu ? TE.orange.opacity(0.6) : TE.hairlineStrong, lineWidth: 0.75)
                        )
                }
                .buttonStyle(TETactileButtonStyle())
                .accessibilityLabel("更多操作")
            }
            .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: artifactCount)
            .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: composerState.showSessionMenu)
        }
    }

    private func teNativeBadge(_ session: EdgeSessionSummary) -> some View {
        let modeText = (controller.v2ModeLabel ?? session.mode)?.uppercased()
        let skipPerms = controller.v2SkipPermissions || session.skipPermissions
        let ctxPct = controller.v2Usage?.contextUtilization.map { Int(($0 * 100).rounded()) }
        return Button {
            TEHaptics.soft()
            controller.cycleV2Mode()
        } label: {
            HStack(spacing: 5) {
                TELEDDot(color: skipPerms ? TE.red : TE.orange, size: 5, glow: true)
                Text(session.providerShortLabel)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(TE.ink)
                if let modeText, !modeText.isEmpty {
                    Text("· \(modeText)")
                        .font(TE.silkscreen(8.5, weight: .bold))
                        .foregroundStyle(TE.orange)
                        .lineLimit(1)
                }
                if skipPerms {
                    Text("SKIP")
                        .font(TE.silkscreen(8, weight: .bold))
                        .foregroundStyle(TE.red)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(TE.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                if let ctxPct, ctxPct > 0 {
                    Text("\(ctxPct)%")
                        .font(TE.mono(9, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(ctxPct >= 80 ? TE.red : TE.inkMuted)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(skipPerms ? TE.red.opacity(0.55) : TE.hairlineStrong, lineWidth: 0.75)
            )
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.95))
        .accessibilityLabel("原生 \(session.providerShortLabel) 会话，轻点切换执行模式")
    }

    private var teModeSwitch: some View {
        HStack(spacing: 3) {
            modeSwitchButton(mode: .reader, code: "READ")
            modeSwitchButton(mode: .terminal, code: "TERM")
        }
        .padding(3)
        .background(TE.well, in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous)
                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
        )
    }

    private func modeSwitchButton(mode: SessionDisplayMode, code: String) -> some View {
        let active = controller.displayMode == mode
        return Button {
            guard !active else { return }
            TEHaptics.click()
            composerState.dismissKeyboard()
            TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                controller.switchMode(to: mode)
            }
        } label: {
            HStack(spacing: 5) {
                TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                Text(code)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                        .fill(TE.keycap)
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )
                        .matchedGeometryEffect(id: "modeSwitchPill", in: modeSwitchNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.95, pressedOpacity: 0.9))
    }
}

private struct TerminalSessionEmptyStateView: View {
    let controller: TerminalSessionController

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if controller.readerBlocks.isEmpty && (controller.isLoadingReader || controller.isAwaitingFirstContent) {
                TEReaderSkeletonView()
                    .transition(.opacity)
            } else if let error = controller.readerError, controller.readerBlocks.isEmpty {
                VStack(spacing: 14) {
                    TEModuleCard {
                        VStack(alignment: .leading, spacing: 10) {
                            TESilkscreenLabel(text: "CHANNEL // ERROR", color: TE.red)
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(TE.inkSecondary)
                            Button("RETRY") {
                                TEHaptics.click()
                                Task { await controller.refreshReaderOutput(showSpinner: true) }
                            }
                            .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
            } else {
                TEModuleCard {
                    VStack(alignment: .leading, spacing: 6) {
                        TESilkscreenLabel(text: "BUFFER // EMPTY")
                        Text("当前暂无输出，在下方直接发送指令或输入 `/` 选择快捷命令。")
                            .font(.footnote)
                            .foregroundStyle(TE.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .transition(.opacity)
            }
        }
        .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: controller.isLoadingReader)
        .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: controller.readerError != nil)
    }
}

/// The user's own prompt. A sent message and its echo share this view, so the swap between them cannot be seen.
private struct TEPromptBubble: View {
    let text: String
    var isSending = false

    var body: some View {
        HStack {
            Spacer(minLength: 28)
            HStack(spacing: 0) {
                Rectangle()
                    .fill(TE.orange)
                    .frame(width: 3.5)

                VStack(alignment: .leading, spacing: 5) {
                    TESilkscreenLabel(text: isSending ? "YOU // SENDING" : "YOU // PROMPT", color: TE.orange)
                    TEInlineText(text, role: .body)
                        .foregroundStyle(TE.ink)
                        .lineSpacing(4)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
            }
            .background(TE.panel)
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
            )
        }
        .padding(.vertical, 4)
    }
}

/// Sent prompts the agent has not echoed yet, newest at the bottom.
private struct OutgoingMessagesView: View {
    let messages: [OutgoingMessage]
    let controller: TerminalSessionController

    var body: some View {
        VStack(spacing: 14) {
            ForEach(messages) { message in
                TEPromptBubble(text: message.text, isSending: isSending(message.id))
                    .modifier(TEOutgoingEntranceModifier())
            }
        }
    }

    /// Read live: delivery changes neither the text nor the height, so the table does not rebuild the row for it.
    private func isSending(_ id: UUID) -> Bool {
        controller.outgoing.messages.first { $0.id == id }?.phase == .sending
    }
}

/// A sent prompt rises out of the composer.
private struct TEOutgoingEntranceModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 18)
            .scaleEffect(isShown || reduceMotion ? 1 : 0.97, anchor: .bottomTrailing)
            .onAppear {
                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) { isShown = true }
            }
    }
}

private struct TerminalLiveCanvasView: View {
    let target: TerminalSessionTarget
    let controller: TerminalSessionController
    let onOpenURL: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            SwiftTermContainerView(controller: controller) { url in
                onOpenURL(url)
            }

            if case .connecting = controller.phase {
                TELoaderModule(
                    code: "PTY // CONNECTING",
                    title: target.title,
                    detail: "正在经 \(target.machine.name) 建立加密实时终端…"
                )
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .transition(
                    TEMotion.transition(
                        .move(edge: .top).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            } else if case .ended(let reason) = controller.phase {
                VStack(spacing: 10) {
                    TESilkscreenLabel(text: "SESSION // ENDED", color: TE.orange)
                    Text(reason ?? "连接已断开")
                        .font(.footnote)
                        .foregroundStyle(TE.inkSecondary)
                    Button("RECONNECT") {
                        TEHaptics.click()
                        controller.reconnect()
                    }
                    .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                }
                .padding(16)
                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                )
                .padding(.top, 24)
                .transition(
                    TEMotion.transition(
                        .scale(scale: 0.96, anchor: .top).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            }
        }
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: controller.phase)
    }
}

private struct TerminalSessionOverlayView: View {
    let target: TerminalSessionTarget
    let connectionManager: SSHConnectionManager
    let controller: TerminalSessionController
    let composerState: SessionComposerState
    let canSwitchChannel: Bool
    let canEditMetadata: Bool
    let onOpenChannelSwitcher: () -> Void
    let onOpenMetadata: () -> Void
    let onOpenArtifacts: () -> Void
    let onOpenPortPrompt: () -> Void
    var onOpenWorkspaceInspector: () -> Void = {}
    var onOpenSnippets: () -> Void = {}
    var onToggleSearch: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var artifactCount: Int {
        controller.detectedLinks.count + controller.detectedFiles.count { $0.kind != .text }
    }

    private var slashSuggestions: [SlashCommandItem] {
        composerState.activeSlashSuggestions(
            for: target.agentCLIProfile,
            dynamicCommands: controller.v2Commands
        )
    }

    private var showLiveJumpButton: Bool {
        controller.displayMode == .reader
            && target.supportsReaderMode
            && !composerState.isNearBottom
            && !controller.readerBlocks.isEmpty
            && slashSuggestions.isEmpty
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .allowsHitTesting(false)

            if let banner = controller.bannerMessage {
                HStack(spacing: 8) {
                    TELEDDot(color: TE.orange, size: 6, glow: true)
                    Text(banner)
                        .font(TE.mono(11.5))
                        .foregroundStyle(TE.ink)
                        .lineLimit(2)
                    Button {
                        TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                            controller.bannerMessage = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(TE.inkSecondary)
                    }
                    .buttonStyle(TETactileButtonStyle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(
                    TEMotion.transition(
                        .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .top)),
                        reduceMotion: reduceMotion
                    )
                )
            }

            if composerState.showSessionMenu {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .onTapGesture {
                        TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                            composerState.showSessionMenu = false
                        }
                    }
                    .transition(.opacity)

                HStack {
                    Spacer()
                    TEFloatingMenuCard(
                        header: "\(target.agentCLIProfile?.displayCode ?? "TERM") // MENU",
                        actions: sessionDrawerActions,
                        onDismiss: {
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                composerState.showSessionMenu = false
                            }
                        }
                    )
                }
                .padding(.top, 8)
                .padding(.trailing, 14)
                .transition(
                    TEMotion.transition(
                        .scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: controller.bannerMessage)
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: composerState.showSessionMenu)
        .overlay(alignment: .bottomTrailing) {
            if showLiveJumpButton {
                Button {
                    TEHaptics.soft()
                    composerState.requestScrollToBottom()
                } label: {
                    HStack(spacing: 5) {
                        if controller.isAgentActivelyStreaming {
                            TEBreathingLED(color: TE.orange, size: 5)
                                .transition(.opacity)
                        }
                        Image(systemName: "arrow.down")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(TE.ink)
                        if controller.isAgentActivelyStreaming {
                            Text("LIVE")
                                .font(TE.silkscreen(9, weight: .bold))
                                .foregroundStyle(TE.ink)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, controller.isAgentActivelyStreaming ? 10 : 9)
                    .frame(height: 30)
                    .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: controller.isAgentActivelyStreaming)
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
                .padding(.trailing, 16)
                .padding(.bottom, 10)
                .transition(
                    TEMotion.transition(
                        .opacity.combined(with: .scale(scale: 0.90, anchor: .bottomTrailing)).combined(with: .offset(y: 6)),
                        reduceMotion: reduceMotion
                    )
                )
            }
        }
        .overlay(alignment: .bottom) {
            if let preview = composerState.swipePreview {
                HStack(spacing: 8) {
                    TELEDDot(color: previewLED(preview.status), size: 6, glow: true)
                    Text(preview.directionLabel)
                        .font(TE.silkscreen(9, weight: .bold))
                        .foregroundStyle(preview.isReadyToCommit ? TE.orange : Color(red: 0.62, green: 0.62, blue: 0.59))
                    Text(preview.positionLabel)
                        .font(TE.silkscreen(8.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color(red: 0.54, green: 0.54, blue: 0.51))
                    Text(preview.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.95, green: 0.95, blue: 0.93))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(preview.project.uppercased())
                        .font(TE.silkscreen(9, weight: .bold))
                        .foregroundStyle(TE.orange)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(red: 0.082, green: 0.082, blue: 0.075), in: RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                        .strokeBorder(preview.isReadyToCommit ? TE.orange : Color.white.opacity(0.22), lineWidth: preview.isReadyToCommit ? 1.2 : 0.75)
                )
                .shadow(color: Color.black.opacity(0.28), radius: 14, y: 4)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .offset(y: 6)))
            } else if !slashSuggestions.isEmpty {
                teSlashCommandTray
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .transition(
                        TEMotion.transition(
                            .move(edge: .bottom).combined(with: .scale(scale: 0.98, anchor: .bottom)).combined(with: .opacity),
                            reduceMotion: reduceMotion
                        )
                    )
            }
        }
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: showLiveJumpButton)
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: slashSuggestions.isEmpty)
        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: composerState.swipePreview)
    }

    private func previewLED(_ status: HerdrAgentStatus) -> Color {
        switch status {
        case .blocked: TE.orange
        case .working: TE.amber
        case .done: TE.green
        case .idle, .unknown: TE.inkMuted
        }
    }

    private var sessionDrawerActions: [TEActionItem] {
        var items: [TEActionItem] = []
        if target.isNativeV2,
           let modeOpt = controller.v2ConfigOptions.first(where: { $0.category == "mode" || $0.id == "mode" }),
           !modeOpt.options.isEmpty {
            let cur = (controller.v2ModeLabel ?? modeOpt.currentValue).uppercased()
            items.append(
                TEActionItem(
                    title: "切换模式（\(cur)）",
                    systemImage: "slider.horizontal.3",
                    tint: TE.orange
                ) {
                    controller.cycleV2Mode()
                }
            )
        }
        if target.isNativeV2 {
            let skipOn = controller.v2SkipPermissions
            items.append(
                TEActionItem(
                    title: skipOn ? "关闭免审批（SKIP PERMS）" : "开启免审批（SKIP PERMS）",
                    systemImage: skipOn ? "checkmark.shield.fill" : "shield.slash",
                    badge: skipOn ? "ON" : "OFF",
                    tint: TE.red
                ) {
                    controller.toggleV2SkipPermissions()
                }
            )
        }
        items.append(
            TEActionItem(
                title: "远端文件浏览器",
                systemImage: "folder",
                tint: TE.green
            ) {
                onOpenWorkspaceInspector()
            }
        )
        items.append(
            TEActionItem(
                title: "会话内搜索",
                systemImage: "magnifyingglass",
                tint: TE.blue
            ) {
                onToggleSearch()
            }
        )
        items.append(
            TEActionItem(
                title: "常用指令模板",
                systemImage: "text.badge.star",
                tint: TE.amber
            ) {
                onOpenSnippets()
            }
        )
        if canEditMetadata {
            items.append(
                TEActionItem(
                    title: "备注标题 / 设为 HQ",
                    systemImage: "pencil",
                    tint: TE.orange
                ) {
                    onOpenMetadata()
                }
            )
        }
        if artifactCount > 0 {
            items.append(
                TEActionItem(
                    title: "链接与媒体",
                    systemImage: "paperclip",
                    badge: "\(artifactCount)"
                ) {
                    onOpenArtifacts()
                }
            )
        }
        if canSwitchChannel {
            items.append(
                TEActionItem(
                    title: "多任务卡片墙",
                    systemImage: "square.grid.2x2",
                    tint: TE.blue
                ) {
                    onOpenChannelSwitcher()
                }
            )
        }
        items.append(
            TEActionItem(
                title: "打开远程端口",
                systemImage: "safari"
            ) {
                onOpenPortPrompt()
            }
        )
        items.append(
            TEActionItem(
                title: controller.displayMode == .reader ? "立即刷新会话" : "重新连接终端",
                systemImage: "arrow.clockwise",
                tint: TE.green
            ) {
                controller.reconnect()
            }
        )
        return items
    }

    private var teSlashCommandTray: some View {
        let profileCode = target.agentCLIProfile?.displayCode ?? "CLI"
        return TEModuleCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        TELEDDot(color: TE.orange, size: 5, glow: true)
                        TESilkscreenLabel(text: "\(profileCode) // SLASH")
                    }
                    Spacer()
                    Text(String(format: "%02d MATCH", slashSuggestions.count))
                        .font(TE.silkscreen(10, weight: .semibold))
                        .tracking(1.1)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(TE.inkSecondary)

                    Button {
                        TEHaptics.soft()
                        composerState.dismissedSlashText = composerState.text
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(TE.inkSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.9))
                    .accessibilityLabel("关闭斜杠命令面板")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(TE.well.opacity(0.65))

                TEHairline()

                if slashSuggestions.count <= 4 {
                    slashSuggestionRows
                } else {
                    ScrollView {
                        slashSuggestionRows
                    }
                    .frame(height: 204)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: -4)
    }

    private var slashSuggestionRows: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(slashSuggestions.enumerated()), id: \.element.id) { idx, item in
                Button {
                    TEHaptics.click()
                    composerState.selectSlashCommand(item)
                } label: {
                    HStack(spacing: 10) {
                        Text(item.command)
                            .font(TE.mono(13, weight: .semibold))
                            .foregroundStyle(TE.orange)
                        Text(item.description)
                            .font(.caption)
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(item.category)
                            .font(TE.silkscreen(8.5, weight: .bold))
                            .foregroundStyle(categoryColor(item.category))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(categoryColor(item.category).opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TERowButtonStyle())

                if idx < slashSuggestions.count - 1 {
                    TEHairline().padding(.leading, 12)
                }
            }
        }
    }

    private func categoryColor(_ category: String) -> Color {
        switch category {
        case "CONFIG", "MODEL": TE.blue
        case "PLAN", "REASON", "WORKFLOW": TE.green
        case "TOOLS": TE.amber
        case "CORE": TE.red
        default: TE.inkSecondary
        }
    }
}

/// Separate UIHostingController dock pinned directly to `view.keyboardLayoutGuide.topAnchor`
/// so Core Animation moves the composer 1:1 on UIKit's exact keyboard curve with zero SwiftUI lag.
private struct TerminalSessionComposerDock: View {
    let target: TerminalSessionTarget
    let controller: TerminalSessionController
    @Bindable var composerState: SessionComposerState
    let onOpenPhotoPicker: () -> Void
    let onOpenCameraPicker: () -> Void
    let onOpenFileImporter: () -> Void
    let onOpenPortPrompt: () -> Void
    let onOpenSnippets: () -> Void
    let onOpenWorkspaceInspector: () -> Void
    let onToggleSearch: () -> Void
    let onPasteClipboard: () -> Void
    let onPreviewAttachment: (OutgoingAttachment) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposerFocused: Bool
    @State private var stickyCtrl = false
    @State private var stickyAlt = false

    private var isReaderDockMode: Bool {
        controller.displayMode == .reader && target.supportsReaderMode
    }

    var body: some View {
        teComposerDock
            .onChange(of: isComposerFocused) { _, focused in
                composerState.isFocused = focused
                if !focused && controller.displayMode == .reader {
                    composerState.isKeyboardVisible = false
                }
            }
            .onChange(of: composerState.focusRequestToken) { _, _ in
                isComposerFocused = true
            }
            .onChange(of: composerState.text) { _, text in
                if let dismissed = composerState.dismissedSlashText, text != dismissed {
                    composerState.dismissedSlashText = nil
                }
                controller.saveDraft(text)
            }
    }

    private var teComposerDock: some View {
        VStack(spacing: 0) {
            TEHairline()

            VStack(spacing: 5) {
                if !isReaderDockMode || composerState.showReaderKeys {
                    hardwareKeyStrip
                }

                if composerState.showInsertTools {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            inlineToolPill("模板", icon: "text.badge.star") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onOpenSnippets()
                            }
                            inlineToolPill("远端", icon: "folder") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onOpenWorkspaceInspector()
                            }
                            if isReaderDockMode {
                                inlineToolPill("搜索", icon: "magnifyingglass") {
                                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                        composerState.showInsertTools = false
                                    }
                                    onToggleSearch()
                                }
                                inlineToolPill(
                                    composerState.showReaderKeys ? "隐藏终端键" : "终端键",
                                    icon: "keyboard"
                                ) {
                                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                        composerState.showReaderKeys.toggle()
                                        composerState.showInsertTools = false
                                    }
                                }
                            }
                            inlineToolPill("相册", icon: "photo.on.rectangle") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onOpenPhotoPicker()
                            }
                            inlineToolPill("拍照", icon: "camera") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onOpenCameraPicker()
                            }
                            inlineToolPill("文件", icon: "folder") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onOpenFileImporter()
                            }
                            inlineToolPill("剪贴板", icon: "doc.on.clipboard") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onPasteClipboard()
                            }
                            inlineToolPill("端口", icon: "safari") {
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    composerState.showInsertTools = false
                                }
                                onOpenPortPrompt()
                            }
                            if let profile = target.agentCLIProfile {
                                inlineToolPill("/ \(profile.displayCode)", icon: "slash.circle") {
                                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                        composerState.showInsertTools = false
                                    }
                                    composerState.setProgrammaticText("/")
                                    isComposerFocused = true
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .transition(
                        TEMotion.transition(
                            .move(edge: .bottom).combined(with: .opacity),
                            reduceMotion: reduceMotion
                        )
                    )
                }

                VStack(alignment: .leading, spacing: 0) {
                    if controller.isUploadingImage || !controller.attachments.visibleItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if controller.isUploadingImage {
                                HStack(spacing: 6) {
                                    TEBreathingLED(color: TE.orange, size: 5)
                                    TESilkscreenLabel(text: "SFTP // UPLOADING…", color: TE.orange)
                                }
                            }
                            if !controller.attachments.visibleItems.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(controller.attachments.visibleItems) { item in
                                            AttachmentChip(
                                                item: item,
                                                thumbnail: controller.attachments.thumbnails[item.id],
                                                onOpen: {
                                                    composerState.dismissKeyboard()
                                                    onPreviewAttachment(item)
                                                },
                                                onRetry: { controller.attachments.retry(item.id) },
                                                onRemove: { controller.attachments.remove(item.id) }
                                            )
                                                .transition(
                                                    TEMotion.transition(
                                                        .scale(scale: 0.85).combined(with: .opacity),
                                                        reduceMotion: reduceMotion
                                                    )
                                                )
                                        }
                                    }
                                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: controller.attachments.visibleItems.map(\.id))
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 6)

                        TEHairline()
                    }

                    HStack(alignment: .bottom, spacing: 7) {
                        Button {
                            TEHaptics.soft()
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                composerState.showInsertTools.toggle()
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .bold))
                                .rotationEffect(.degrees(composerState.showInsertTools ? 45 : 0))
                                .foregroundStyle(composerState.showInsertTools ? TE.orange : TE.inkSecondary)
                                .frame(width: 30, height: 30)
                                .background(
                                    composerState.showInsertTools ? TE.orangeWash : TE.well.opacity(0.7),
                                    in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                )
                        }
                        .buttonStyle(TETactileButtonStyle(pressedScale: 0.90))
                        .accessibilityLabel("展开工具")
                        .padding(.bottom, 5)

                        TextField("输入指令，或键入 / 选择命令…", text: $composerState.text, axis: .vertical)
                            .font(.body)
                            .foregroundStyle(TE.ink)
                            .lineLimit(1...5)
                            .focused($isComposerFocused)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                isComposerFocused = true
                            }
                            .transaction { $0.animation = nil }

                        sendKeycap
                            .padding(.bottom, 5)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                }
                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                        .strokeBorder(isComposerFocused ? TE.orange.opacity(0.65) : TE.hairline, lineWidth: 0.75)
                )
                .padding(.horizontal, 14)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 18)
                        .onEnded { value in
                            guard composerState.isKeyboardVisible || isComposerFocused else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if dy > 26 && dy > abs(dx) * 1.4 {
                                TEHaptics.soft()
                                composerState.dismissKeyboard()
                            }
                        }
                )
            }
            .padding(.top, 5)
            .padding(.bottom, 7)
            .background(TE.chassis)
        }
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: composerState.showInsertTools)
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: composerState.showReaderKeys)
    }

    private func inlineToolPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            TEHaptics.soft()
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(TE.orange)
                Text(title)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(TE.ink)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
            )
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.93))
    }

    private var hardwareKeyStrip: some View {
        let keyboardOpen = composerState.isKeyboardVisible || isComposerFocused
        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let profile = target.agentCLIProfile, controller.displayMode == .reader {
                        Button {
                            TEHaptics.soft()
                            if composerState.text.trimmingCharacters(in: .whitespaces).hasPrefix("/") {
                                composerState.setProgrammaticText("")
                            } else {
                                composerState.setProgrammaticText("/")
                            }
                            isComposerFocused = true
                        } label: {
                            HStack(spacing: 3) {
                                Text("/")
                                    .font(TE.silkscreen(11, weight: .bold))
                                    .foregroundStyle(TE.orange)
                                Text(profile.displayCode)
                                    .font(TE.silkscreen(9.5, weight: .bold))
                                    .foregroundStyle(TE.ink)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
                    }

                    monoKey("ESC", herdrKey: "esc", seq: "\u{001B}")
                    monoKey("^C", herdrKey: "ctrl+c", seq: "\u{0003}")
                    monoKey("TAB", herdrKey: "tab", seq: "\t")
                    monoKey("⇧TAB", herdrKey: "shift+tab", seq: "\u{001B}[Z")
                    if controller.displayMode == .terminal || !target.supportsReaderMode {
                        stickyModifierKey("CTRL", active: $stickyCtrl)
                        stickyModifierKey("ALT", active: $stickyAlt)
                        monoKey("^D", herdrKey: "ctrl+d", seq: "\u{0004}")
                        monoKey("^R", herdrKey: "ctrl+r", seq: "\u{0012}")
                        monoKey("^L", herdrKey: "ctrl+l", seq: "\u{000C}")
                    }
                    monoKey("↑", herdrKey: "up", seq: "\u{001B}[A")
                    monoKey("↓", herdrKey: "down", seq: "\u{001B}[B")
                    if controller.displayMode == .terminal || !target.supportsReaderMode {
                        monoKey("←", herdrKey: "left", seq: "\u{001B}[D")
                        monoKey("→", herdrKey: "right", seq: "\u{001B}[C")
                        monoKey("PGUP", herdrKey: "pageup", seq: "\u{001B}[5~")
                        monoKey("PGDN", herdrKey: "pagedown", seq: "\u{001B}[6~")
                    }
                    monoKey("↵", herdrKey: "enter", seq: "\r")
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
            }

            Rectangle()
                .fill(TE.hairline)
                .frame(width: 0.75, height: 18)

            Button {
                TEHaptics.soft()
                if keyboardOpen {
                    composerState.dismissKeyboard()
                } else {
                    isComposerFocused = true
                }
            } label: {
                Image(systemName: keyboardOpen ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(keyboardOpen ? TE.orange : TE.inkSecondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 34, height: 28)
                    .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                    )
                    .transaction { $0.animation = nil }
            }
            .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
            .accessibilityLabel(keyboardOpen ? "收起键盘" : "打开键盘")
            .padding(.trailing, 14)
        }
    }

    private var sendKeycap: some View {
        let hasText = !composerState.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasReadyAttachment = controller.attachments.visibleItems.contains { $0.remotePath != nil }
        let canSend = hasText || hasReadyAttachment
        let isUploadingOnly = (controller.isUploadingImage || controller.attachments.isUploading) && !hasText
        let showEmergencyStop = !canSend && !isUploadingOnly && controller.canSendEmergencyStop

        return Group {
            if isUploadingOnly {
                ProgressView()
                    .controlSize(.small)
                    .tint(TE.orange)
                    .frame(width: 30, height: 30)
                    .transition(.opacity)
            } else if showEmergencyStop {
                Button {
                    TEHaptics.click()
                    controller.sendEmergencyStop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(TE.red, in: Circle())
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.88))
                .accessibilityLabel("中断正在运行的 Agent")
                .transition(.opacity)
            } else {
                Button {
                    TEHaptics.click()
                    if controller.attachments.isUploading && !controller.attachments.visibleItems.isEmpty {
                        // Allow sending plain text immediately even while an image finishes uploading.
                        let text = composerState.text
                        composerState.clearForSubmit()
                        controller.sendComposerText(text, submit: true)
                        return
                    }
                    // Sending without a file the user believes is attached would be worse than not sending.
                    guard !controller.attachments.hasFailures else {
                        controller.showTransientBanner("有附件上传失败，请重试或移除", duration: .seconds(3))
                        return
                    }
                    let text = composerState.text
                    composerState.clearForSubmit()
                    if (stickyCtrl || stickyAlt), controller.displayMode == .terminal, text.count == 1, let scalar = text.unicodeScalars.first {
                        sendModifiedScalar(scalar)
                    } else {
                        controller.submitComposer(text: text)
                    }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(canSend ? Color.white : TE.inkMuted)
                        .frame(width: 30, height: 30)
                        .background(canSend ? TE.orange : TE.well, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(canSend ? Color.clear : TE.hairline, lineWidth: 0.75)
                        )
                        .scaleEffect(canSend || reduceMotion ? 1.0 : 0.94)
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.88))
                .disabled(!canSend)
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: canSend)
                .transition(.opacity)
            }
        }
        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: isUploadingOnly)
        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: showEmergencyStop)
    }

    private func sendModifiedScalar(_ scalar: UnicodeScalar) {
        var bytes: [UInt8] = []
        if stickyAlt {
            bytes.append(0x1B)
        }
        if stickyCtrl {
            let v = scalar.value
            if v >= 64 && v <= 95 {
                bytes.append(UInt8(v - 64))
            } else if v >= 97 && v <= 122 {
                bytes.append(UInt8(v - 96))
            } else {
                bytes.append(contentsOf: String(scalar).utf8)
            }
        } else {
            bytes.append(contentsOf: String(scalar).utf8)
        }
        stickyCtrl = false
        stickyAlt = false
        controller.sendBytes(bytes)
    }

    private func stickyModifierKey(_ title: String, active: Binding<Bool>) -> some View {
        Button {
            TEHaptics.soft()
            active.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(TE.silkscreen(9.5, weight: .bold))
                .foregroundStyle(active.wrappedValue ? .white : TE.ink)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(
                    active.wrappedValue ? TE.orange : TE.keycap,
                    in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(active.wrappedValue ? Color.clear : TE.hairlineStrong, lineWidth: 0.75)
                )
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
    }

    private func monoKey(_ title: String, herdrKey: String, seq: String) -> some View {
        Button {
            TEHaptics.soft()
            controller.sendShortcutKey(herdrKeyName: herdrKey, rawSequence: seq)
        } label: {
            Text(title)
                .font(TE.silkscreen(9.5, weight: .semibold))
                .foregroundStyle(TE.ink)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                )
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
    }
}

// MARK: - Subcomponents

private struct SessionTelemetryStripView: View {
    let target: TerminalSessionTarget
    let space: SpaceProfile
    let resolvedTitle: String
    let isHQ: Bool
    let controller: TerminalSessionController
    let canEditMetadata: Bool
    let onTap: () -> Void
    let onLoadOlderHistory: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canLoadOlder: Bool {
        !controller.isLoadingOlderHistory
            && !controller.hasReachedHistoryStart
            && !controller.hasReachedHistoryCap
    }

    private var isStale: Bool {
        if case .cached = controller.contentState { return true }
        return false
    }

    private var historyStateKey: Int {
        if controller.isLoadingOlderHistory { return 1 }
        if controller.hasReachedHistoryStart { return 2 }
        if controller.hasReachedHistoryCap { return 3 }
        return 0
    }

    var body: some View {
        VStack(spacing: 6) {
            Button {
                onTap()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        TELEDDot(color: isStale ? TE.amber : TE.green, size: 6, glow: true)
                        if isHQ {
                            Text("HQ")
                                .font(TE.silkscreen(8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(space.accentToken.color, in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        }
                        Text(resolvedTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if canEditMetadata {
                            Image(systemName: "pencil")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(TE.inkMuted)
                        }
                    }

                    HStack(spacing: 6) {
                        Text("\(space.displayName.uppercased()) · \(target.subtitle)")
                            .font(TE.mono(10))
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if case .cached(let date) = controller.contentState {
                            Text("CACHED · \(CacheAge.label(since: date))")
                                .font(TE.silkscreen(8.5, weight: .bold))
                                .foregroundStyle(TE.amber)
                                .fixedSize()
                        } else if let updated = controller.lastReaderRefresh {
                            Text(updated, format: .dateTime.hour().minute().second())
                                .font(TE.mono(9.5))
                                .monospacedDigit()
                                .foregroundStyle(TE.inkMuted)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous)
                        .strokeBorder(TE.hairline, lineWidth: 0.75)
                )
            }
            .buttonStyle(TETactileButtonStyle(pressedScale: 0.985, pressedOpacity: 0.9))

            // Constant-height (26pt) history window bar so header height never jitters across states.
            historyStatusBar
        }
    }

    @ViewBuilder
    private var historyStatusBar: some View {
        let barContent = HStack(spacing: 7) {
            if controller.isLoadingOlderHistory {
                TEBreathingLED(color: TE.amber, size: 5)
                Text("LOADING EARLIER HISTORY…")
                    .font(TE.silkscreen(9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(TE.amber)
            } else if controller.hasReachedHistoryStart {
                TELEDDot(color: TE.inkMuted, size: 5)
                Text("BUFFER // START")
                    .font(TE.silkscreen(9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(TE.inkSecondary)
            } else if controller.hasReachedHistoryCap {
                TELEDDot(color: TE.inkMuted, size: 5)
                Text("HISTORY // MAX WINDOW")
                    .font(TE.silkscreen(9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(TE.inkSecondary)
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(TE.orange)
                Text("下拉或点此加载更早历史")
                    .font(TE.silkscreen(9, weight: .semibold))
                    .foregroundStyle(TE.inkSecondary)
            }

            Spacer(minLength: 6)

            if controller.loadedRawLineCount > 0 {
                Text(verbatim: "\(controller.loadedRawLineCount)L")
                    .font(TE.mono(9.5, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(TE.inkMuted)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(TE.well.opacity(0.65), in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                .strokeBorder(TE.hairline, lineWidth: 0.75)
        )
        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: historyStateKey)
        .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: controller.loadedRawLineCount)

        if canLoadOlder {
            Button(action: onLoadOlderHistory) {
                barContent
            }
            .buttonStyle(TETactileButtonStyle(pressedScale: 0.985, pressedOpacity: 0.88))
        } else {
            barContent
        }
    }
}

struct ReaderBlockRow: View, Equatable {
    let block: ReaderBlock
    let isNewlyInserted: Bool
    let allowLiveReveal: Bool
    let onCopyCode: (String) -> Void
    let onCopyTable: (String) -> Void
    var onSendKeys: ([String]) -> Void = { _ in }
    var onOpenFile: (String) -> Void = { _ in }

    nonisolated static func == (lhs: ReaderBlockRow, rhs: ReaderBlockRow) -> Bool {
        lhs.block == rhs.block
            && lhs.isNewlyInserted == rhs.isNewlyInserted
            && lhs.allowLiveReveal == rhs.allowLiveReveal
    }

    var body: some View {
        blockContent
            .modifier(TEBlockEntranceModifier(animate: isNewlyInserted && !usesTextStreamReveal))
    }

    private var usesTextStreamReveal: Bool {
        switch block {
        case .paragraph, .bulletItem, .blockquote: true
        default: false
        }
    }

    @ViewBuilder
    private var blockContent: some View {
        switch block {
        case .heading(_, let level, let text):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if level == 1 {
                        Rectangle()
                            .fill(TE.orange)
                            .frame(width: 6, height: 6)
                            .offset(y: -2)
                    } else if level == 2 {
                        Rectangle()
                            .fill(TE.blue)
                            .frame(width: 5.5, height: 5.5)
                            .offset(y: -2)
                    } else {
                        Circle()
                            .fill(TE.inkSecondary)
                            .frame(width: 4.5, height: 4.5)
                            .offset(y: -2)
                    }
                    Text(text)
                        .font(level == 1 ? .title3.weight(.semibold) : (level == 2 ? .headline : .subheadline.weight(.semibold)))
                        .foregroundStyle(level == 3 ? TE.ink.opacity(0.92) : TE.ink)
                }
                if level == 1 {
                    TEHairline()
                }
            }
            .padding(.top, level == 3 ? 4 : 8)

        case .userPrompt(_, let text):
            TEPromptBubble(text: text)

        case .statusGroup(_, let steps):
            TECollapsibleStatusGroupView(steps: steps)

        case .bulletItem(_, let marker, let indentLevel, let text):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if marker == "•" {
                    Group {
                        if indentLevel == 0 {
                            Rectangle()
                                .fill(TE.orange)
                                .frame(width: 4.5, height: 4.5)
                        } else if indentLevel == 1 {
                            Rectangle()
                                .strokeBorder(TE.blue, lineWidth: 1.2)
                                .frame(width: 5, height: 5)
                        } else {
                            Rectangle()
                                .fill(TE.inkSecondary)
                                .frame(width: 6, height: 1.5)
                        }
                    }
                    .offset(y: -2)
                    .frame(width: 16, alignment: .center)
                } else {
                    Text(formattedOrdinal(marker))
                        .font(TE.silkscreen(10, weight: .bold))
                        .foregroundStyle(TE.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(TE.blueWash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .frame(minWidth: 26, alignment: .center)
                }
                StreamingRevealText(
                    styled: ReaderInlineStyler.style(text, role: .body, emphasizeLeadIn: true, isStreaming: allowLiveReveal),
                    baseColor: TE.ink.opacity(0.92),
                    animateOnAppear: isNewlyInserted && allowLiveReveal,
                    allowLiveReveal: allowLiveReveal
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(indentLevel) * 16)

        case .blockquote(_, let text):
            HStack(spacing: 0) {
                Rectangle()
                    .fill(TE.blue.opacity(0.75))
                    .frame(width: 3)

                TEInlineText(text, role: .footnote)
                    .foregroundStyle(TE.inkSecondary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            }
            .background(TE.well.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerKeycap + 1, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap + 1, style: .continuous)
                    .strokeBorder(TE.hairline, lineWidth: 0.75)
            )
            .padding(.vertical, 2)

        case .divider:
            TEHairline()
                .padding(.vertical, 4)

        case .codeBlock(_, let text):
            TEReaderCodeBlockView(code: text) {
                onCopyCode(text)
            }

        case .fileChange(_, let change):
            TEFileChangeCard(
                change: change,
                onCopyDiff: { diff in onCopyCode(diff) },
                onOpenFile: { path in onOpenFile(path) }
            )

        case .table(_, let headers, let rows):
            TEReaderTableView(headers: headers, rows: rows) { markdown in
                onCopyTable(markdown)
            }

        case .subagentGroup(_, let agents):
            TESubagentGroupView(agents: agents)

        case .sessionBanner(_, let banner):
            TESessionBannerCard(banner: banner)

        case .systemEvent(_, let event):
            TESystemEventView(event: event)

        case .metricPanel(_, let panel):
            TEMetricPanelCard(panel: panel, onSendKeys: onSendKeys)

        case .interactivePanel(_, let panel):
            TEInteractivePanelCard(panel: panel, onSendKeys: onSendKeys)

        case .paragraph(_, let text):
            StreamingRevealText(
                styled: ReaderInlineStyler.style(text, role: .body, isStreaming: allowLiveReveal),
                baseColor: TE.ink,
                animateOnAppear: isNewlyInserted && allowLiveReveal,
                allowLiveReveal: allowLiveReveal
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func formattedOrdinal(_ marker: String) -> String {
        let digits = marker.trimmingCharacters(in: CharacterSet.decimalDigits.inverted)
        if let num = Int(digits) {
            return String(format: "%02d", num)
        }
        return marker
    }
}

/// Zero-reflow 60fps ink-wave streaming text reveal:
/// - Only animates when `allowLiveReveal` is true (live foreground tail updates; never on scroll or catch-up).
/// - Keeps final line-wrapped geometry stable (no mid-word truncation or height bouncing).
/// - Initializes frame-1 state cleanly so newly mounted or appended text never flashes full opacity then snaps back.
/// - Sweeps a soft smoothstep alpha frontier across newly arrived characters (and inline chip backgrounds).
/// - Historical/idle blocks pause `TimelineView` completely (0% CPU).
private struct StreamingRevealText: View {
    let styled: AttributedString
    let baseColor: Color
    let allowLiveReveal: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lastPlainText: String
    @State private var animStart: Double
    @State private var animTarget: Double
    @State private var animStartTime: TimeInterval
    @State private var animDuration: TimeInterval
    @State private var isAnimating: Bool

    private static let waveWidth: Double = 14.0

    init(styled: AttributedString, baseColor: Color, animateOnAppear: Bool, allowLiveReveal: Bool) {
        self.styled = styled
        self.baseColor = baseColor
        self.allowLiveReveal = allowLiveReveal
        let plain = String(styled.characters)
        let count = plain.count
        _lastPlainText = State(initialValue: plain)
        if animateOnAppear && allowLiveReveal && count > 0 {
            _animStart = State(initialValue: 0)
            _animTarget = State(initialValue: Double(count))
            _animStartTime = State(initialValue: CACurrentMediaTime())
            _animDuration = State(initialValue: ReaderRevealPace.duration(characters: count))
            _isAnimating = State(initialValue: true)
        } else {
            _animStart = State(initialValue: Double(count))
            _animTarget = State(initialValue: Double(count))
            _animStartTime = State(initialValue: 0)
            _animDuration = State(initialValue: 0)
            _isAnimating = State(initialValue: false)
        }
    }

    var body: some View {
        Group {
            if reduceMotion || (!allowLiveReveal && !isAnimating) {
                Text(styled)
                    .font(.body)
                    .foregroundStyle(baseColor)
                    .lineSpacing(5)
            } else {
                liveTimelineBody
            }
        }
        .onChange(of: styled) { _, newStyled in
            let newPlain = String(newStyled.characters)
            let target = Double(newPlain.count)
            guard allowLiveReveal && !reduceMotion else {
                lastPlainText = newPlain
                animStart = target
                animTarget = target
                isAnimating = false
                return
            }

            let now = CACurrentMediaTime()
            let prefix = Double(ReaderStreamReconciler.commonPrefixCount(lastPlainText, newPlain))
            let currentPos = isAnimating ? min(prefix, currentCursor(at: now)) : prefix
            lastPlainText = newPlain

            if target > currentPos + 0.5 {
                animStart = currentPos
                animTarget = target
                animStartTime = now
                animDuration = ReaderRevealPace.duration(characters: Int(ceil(target - currentPos)))
                isAnimating = true
            } else {
                animStart = target
                animTarget = target
                isAnimating = false
            }
        }
    }

    @ViewBuilder
    private var liveTimelineBody: some View {
        let currentPlain = String(styled.characters)
        let pendingGrowth = allowLiveReveal && (currentPlain != lastPlainText)
        let active = isAnimating || pendingGrowth

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !active)) { context in
            let now = active ? CACurrentMediaTime() : 0
            let displayed: AttributedString = {
                guard active else { return styled }
                let cursor: Double
                if pendingGrowth {
                    let prefix = Double(ReaderStreamReconciler.commonPrefixCount(lastPlainText, currentPlain))
                    cursor = isAnimating ? min(prefix, currentCursor(at: now)) : prefix
                } else {
                    cursor = currentCursor(at: now)
                }
                return renderWithWave(cursor: cursor)
            }()

            Text(displayed)
                .font(.body)
                .foregroundStyle(baseColor)
                .lineSpacing(5)
                .onChange(of: context.date) { _, _ in
                    if !pendingGrowth && isAnimating && CACurrentMediaTime() >= animStartTime + animDuration {
                        isAnimating = false
                    }
                }
        }
    }

    private func currentCursor(at now: TimeInterval) -> Double {
        guard animDuration > 0 else { return animTarget + Self.waveWidth }
        let t = max(0.0, min(1.0, (now - animStartTime) / animDuration))
        // Nearly even speed, with only a soft landing: a strong ease-out dumps most of the text at once.
        let eased = 1.0 - pow(1.0 - t, 1.4)
        return animStart + eased * ((animTarget + Self.waveWidth) - animStart)
    }

    private func renderWithWave(cursor: Double) -> AttributedString {
        let total = styled.characters.count
        guard total > 0 else { return styled }
        let fullVisibleEnd = Int(floor(cursor - Self.waveWidth))
        if fullVisibleEnd >= total {
            return styled
        }

        var copy = styled
        let waveStart = max(0, fullVisibleEnd)
        let waveEnd = min(total, Int(ceil(cursor)))

        if waveStart < waveEnd {
            var idx = copy.characters.index(copy.startIndex, offsetBy: waveStart)
            for pos in waveStart..<waveEnd {
                let nextIdx = copy.characters.index(after: idx)
                let rawT = max(0.0, min(1.0, (cursor - Double(pos)) / Self.waveWidth))
                let alpha = rawT * rawT * (3.0 - 2.0 * rawT)
                let fg = copy[idx..<nextIdx].foregroundColor ?? baseColor
                copy[idx..<nextIdx].foregroundColor = fg.opacity(alpha)
                if let bg = copy[idx..<nextIdx].backgroundColor {
                    copy[idx..<nextIdx].backgroundColor = bg.opacity(alpha)
                }
                idx = nextIdx
            }
        }

        if waveEnd < total {
            let hiddenStart = copy.characters.index(copy.startIndex, offsetBy: waveEnd)
            copy[hiddenStart..<copy.endIndex].foregroundColor = .clear
            copy[hiddenStart..<copy.endIndex].backgroundColor = .clear
        }

        return copy
    }
}

/// Calm opacity-only entrance for genuinely new non-text blocks (no vertical bounce or re-triggering on updates).
private struct TEBlockEntranceModifier: ViewModifier {
    private let shouldAnimate: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opacity: Double

    init(animate: Bool) {
        self.shouldAnimate = animate
        _opacity = State(initialValue: animate ? 0 : 1)
    }

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion ? 1 : opacity)
            .onAppear {
                guard shouldAnimate, opacity < 1 else { return }
                if reduceMotion {
                    opacity = 1
                } else {
                    withAnimation(TEMotion.content) {
                        opacity = 1
                    }
                }
            }
    }
}

private struct TECollapsibleStatusGroupView: View {
    let steps: [ReaderStatusStep]
    @Environment(\.teRowExpansion) private var expansion
    private static let section = "steps"

    /// Active live spinner headlines first; otherwise the latest primary action (never a checklist sub-row or tool output).
    private var headlineStep: ReaderStatusStep? {
        if let active = steps.last(where: { $0.icon == "ellipsis.circle" }) {
            return active
        }
        return steps.last {
            $0.icon != ClaudeTranscriptParser.subResultIcon
                && !$0.isChecklistItem
                && $0.icon != "xmark.circle.fill"
        } ?? steps.last
    }

    private var primaryStepCount: Int {
        max(1, steps.filter { $0.icon != ClaudeTranscriptParser.subResultIcon && !$0.isChecklistItem }.count)
    }

    private var isRunning: Bool {
        steps.contains { $0.icon == "ellipsis.circle" }
    }

    private var latestCategory: ReaderStepCategory.Visual {
        ReaderStepCategory.classify(headlineStep?.text ?? "")
    }

    private var hasError: Bool {
        steps.contains { $0.icon == "xmark.circle.fill" || $0.icon == ReaderStatusStep.checklistFailedIcon }
    }

    private func isOutput(_ step: ReaderStatusStep) -> Bool {
        step.icon == ClaudeTranscriptParser.subResultIcon
    }

    private var ledColor: Color {
        if isRunning { return TE.orange }
        if hasError { return TE.red }
        return latestCategory.color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                TEHaptics.soft()
                expansion?.toggle(Self.section)
            } label: {
                HStack(spacing: 8) {
                    // Compact OP-1 channel counter badge ([● 05]) frees ~70pt for actual step text.
                    HStack(spacing: 5) {
                        TELEDDot(color: ledColor, size: 5)
                        Text(String(format: "%02d", primaryStepCount))
                            .font(TE.silkscreen(9.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(isRunning ? TE.orange : TE.inkSecondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(TE.panel.opacity(0.85), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(isRunning ? TE.orange.opacity(0.35) : TE.hairline, lineWidth: 0.75)
                    )
                    .fixedSize()

                    let spinner = isRunning ? ClaudeTranscriptParser.spinnerHeadline(headlineStep?.text ?? "") : nil
                    Text(spinner?.title ?? headlineStep?.text ?? "")
                        .font(TE.mono(11.5))
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transaction { $0.animation = nil }

                    if let spinner {
                        Text(spinner.elapsed)
                            .font(TE.mono(10.5))
                            .monospacedDigit()
                            .foregroundStyle(TE.inkMuted)
                            .fixedSize()
                            .transaction { $0.animation = nil }
                    }

                    TEDisclosureChevron(section: Self.section)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(TERowButtonStyle())

            TEReveal(section: Self.section) {
                VStack(alignment: .leading, spacing: 0) {
                    TEHairline()

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(steps) { step in
                            if step.isChecklistItem {
                                let glyph: String = switch step.icon {
                                case ReaderStatusStep.checklistDoneIcon: "✓"
                                case ReaderStatusStep.checklistActiveIcon: "●"
                                case ReaderStatusStep.checklistFailedIcon: "✗"
                                default: "○"
                                }
                                let glyphColor: Color = switch step.icon {
                                case ReaderStatusStep.checklistDoneIcon: TE.green
                                case ReaderStatusStep.checklistActiveIcon: TE.orange
                                case ReaderStatusStep.checklistFailedIcon: TE.red
                                default: TE.inkMuted
                                }
                                let textColor: Color = switch step.icon {
                                case ReaderStatusStep.checklistActiveIcon: TE.ink
                                case ReaderStatusStep.checklistFailedIcon: TE.red
                                case ReaderStatusStep.checklistPendingIcon: TE.inkMuted
                                default: TE.inkSecondary
                                }
                                HStack(alignment: .top, spacing: 8) {
                                    Text(glyph)
                                        .font(TE.mono(10.5, weight: .bold))
                                        .foregroundStyle(glyphColor)
                                        .frame(width: 40, alignment: .trailing)
                                        .padding(.top, 0.5)
                                        .fixedSize()

                                    Text(step.text)
                                        .font(TE.mono(10.5, weight: step.icon == ReaderStatusStep.checklistActiveIcon ? .medium : .regular))
                                        .foregroundStyle(textColor)
                                        .lineSpacing(1.5)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            } else {
                                let cat = ReaderStepCategory.classify(step.text)
                                let output = isOutput(step)
                                HStack(alignment: .top, spacing: 8) {
                                    Text(output ? "└" : cat.badge)
                                        .font(TE.silkscreen(8, weight: .bold))
                                        .foregroundStyle(output ? TE.inkMuted : cat.color)
                                        .frame(width: 40, alignment: output ? .trailing : .center)
                                        .padding(.vertical, 2)
                                        .background(output ? Color.clear : cat.wash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .padding(.top, 1)
                                        .fixedSize()

                                    Text(step.text)
                                        .font(TE.mono(output ? 10.5 : 11))
                                        .foregroundStyle(TE.inkSecondary)
                                        .lineSpacing(1.5)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(TE.panel.opacity(0.45))
                }
            }
        }
        .background(TE.well.opacity(0.75), in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                .strokeBorder(TE.hairline, lineWidth: 0.75)
        )
    }
}

private struct TEReaderCodeBlockView: View {
    let code: String
    let onCopy: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didCopy = false
    @State private var wrapLines = false

    private static let oledBG = Color(red: 0.082, green: 0.082, blue: 0.075) // #151513
    private static let oledHeader = Color(red: 0.118, green: 0.118, blue: 0.110) // #1E1E1C
    private static let oledInk = Color(red: 0.925, green: 0.925, blue: 0.902) // #ECECE6
    private static let oledMuted = Color(red: 0.560, green: 0.560, blue: 0.525)
    private static let oledBorder = Color.white.opacity(0.14)

    private var lineCount: Int {
        max(1, code.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) })
    }

    private var hasLongLine: Bool {
        code.split(separator: "\n", omittingEmptySubsequences: false).contains { $0.count > 44 }
    }

    var body: some View {
        let highlighted = ReaderCodeHighlighter.highlight(code)

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 6) {
                    TELEDDot(color: langDotColor(highlighted.language), size: 5)
                    Text("\(highlighted.language) // \(lineCount)L")
                        .font(TE.silkscreen(9.5, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(Self.oledMuted)
                }
                Spacer()
                if hasLongLine {
                    Text("SWIPE ↔")
                        .font(TE.silkscreen(8, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(Self.oledMuted.opacity(0.8))
                        .padding(.trailing, 4)
                }
                if hasLongLine {
                    Button {
                        TEHaptics.soft()
                        wrapLines.toggle()
                    } label: {
                        Text(wrapLines ? "WRAP" : "FLAT")
                            .font(TE.silkscreen(9, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(wrapLines ? TE.orange : Self.oledMuted)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
                }

                Button {
                    onCopy()
                    TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                        didCopy = true
                    }
                    Task {
                        try? await Task.sleep(for: .milliseconds(1300))
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            didCopy = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: didCopy ? .bold : .regular))
                            .contentTransition(.symbolEffect(.replace))
                        Text(didCopy ? "COPIED" : "COPY")
                            .font(TE.silkscreen(9.5, weight: .bold))
                            .tracking(0.8)
                    }
                    .foregroundStyle(didCopy ? TE.green : Self.oledInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        didCopy ? TE.green.opacity(0.16) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Self.oledHeader)

            Rectangle()
                .fill(Self.oledBorder)
                .frame(height: 0.75)

            if wrapLines {
                Text(highlighted.attributed)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                ScrollView(.horizontal, showsIndicators: hasLongLine) {
                    Text(highlighted.attributed)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(12)
                }
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .trailing) {
                    if hasLongLine {
                        LinearGradient(
                            colors: [.clear, Self.oledBG.opacity(0.9)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 22)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .background(Self.oledBG)
        .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                .strokeBorder(Self.oledBorder, lineWidth: 0.75)
        )
    }

    private func langDotColor(_ language: String) -> Color {
        switch language {
        case "SWIFT": TE.orange
        case "DIFF", "SHELL": TE.green
        case "PYTHON", "TS/JS", "JSON": TE.blue
        default: TE.amber
        }
    }
}

// MARK: - Native Free Text Selection Sheet

private struct ReaderTextSelectionRequest: Identifiable, Equatable {
    let id = UUID()
    let blockText: String
    let turnText: String

    var hasDistinctTurnScope: Bool {
        !turnText.isEmpty && turnText != blockText
    }
}

private struct TESelectTextSheet: View {
    private enum Scope: String, CaseIterable {
        case block
        case turn
    }

    let request: ReaderTextSelectionRequest
    let onCopied: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var scopeSwitchNS
    @State private var scope: Scope = .block

    private var activeText: String {
        switch scope {
        case .block: request.blockText
        case .turn: request.turnText
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CLOSE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: "SELECT // TEXT", color: TE.ink)
            } trailing: {
                Button("COPY ALL") {
                    TEHaptics.click()
                    UIPasteboard.general.string = activeText
                    onCopied(scope == .turn ? "COPIED TURN" : "COPIED TEXT")
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
            }

            HStack(spacing: 10) {
                if request.hasDistinctTurnScope {
                    HStack(spacing: 3) {
                        scopeButton(.block, label: "本段")
                        scopeButton(.turn, label: "整轮")
                    }
                    .padding(3)
                    .background(TE.well, in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous)
                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                    )
                } else {
                    HStack(spacing: 6) {
                        TELEDDot(color: TE.orange, size: 5)
                        TESilkscreenLabel(text: "长按拖选任意片段复制", color: TE.inkSecondary)
                    }
                }

                Spacer(minLength: 8)

                Text(verbatim: "\(activeText.count) CHARS")
                    .font(TE.silkscreen(9, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(TE.inkMuted)
                    .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: activeText.count)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            TEModuleCard {
                TESelectableTextView(text: activeText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(TE.chassis.ignoresSafeArea())
    }

    private func scopeButton(_ targetScope: Scope, label: String) -> some View {
        let active = scope == targetScope
        return Button {
            guard !active else { return }
            TEHaptics.soft()
            TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                scope = targetScope
            }
        } label: {
            HStack(spacing: 4) {
                TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 4.5, glow: active)
                Text(label)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                        .fill(TE.keycap)
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )
                        .matchedGeometryEffect(id: "selectScopePill", in: scopeSwitchNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.95, pressedOpacity: 0.9))
    }
}

private struct TESelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = true
        tv.alwaysBounceVertical = true
        tv.backgroundColor = .clear
        tv.tintColor = UIColor(TE.orange)
        tv.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 20, right: 12)
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = [.link]
        tv.adjustsFontForContentSizeCategory = true
        tv.accessibilityIdentifier = "sonde.selectableTextView"
        applyStyledText(text, to: tv)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            applyStyledText(text, to: uiView)
            uiView.setContentOffset(.zero, animated: false)
        }
    }

    private func applyStyledText(_ content: String, to textView: UITextView) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.lineBreakMode = .byWordWrapping

        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: UIColor(TE.ink),
            .paragraphStyle: style,
        ]
        textView.attributedText = NSAttributedString(string: content, attributes: attrs)
    }
}

private struct TECameraPickerView: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: TECameraPickerView
        init(parent: TECameraPickerView) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let img = info[.originalImage] as? UIImage {
                parent.onCapture(img)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
