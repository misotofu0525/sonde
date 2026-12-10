import SwiftUI

enum SpaceDeckPresentation: Equatable {
    case home
    case overlay(currentCacheKey: SessionCacheKey)

    var isOverlay: Bool {
        if case .overlay = self { return true }
        return false
    }

    var currentCacheKey: SessionCacheKey? {
        if case .overlay(let key) = self { return key }
        return nil
    }
}

private enum DeckFilter: String, CaseIterable, Identifiable {
    case all
    case attention
    case running

    var id: String { rawValue }
}

/// Unified Space-scoped Multitasking Command Deck used both as `01 FEED` home
/// and as the in-session fullscreen card switcher (`[⊞]` / bottom-pill swipe up).
struct SpaceDeckView: View {
    let presentation: SpaceDeckPresentation
    let machineStore: MachineStore
    let spaceStore: SpaceStore
    let connectionManager: SSHConnectionManager
    let onSelectTarget: (TerminalSessionTarget) -> Void
    let onLaunchAgent: (AgentLaunchContext) -> Void
    var onOpenSettings: () -> Void = {}
    var onCloseOverlay: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var layoutSwitchNS
    @Namespace private var spaceSwitchNS

    @State private var filter: DeckFilter = .all
    @State private var searchQuery = ""
    @State private var showSearchBar = false
    @State private var sendingApprovalKeys: Set<SessionCacheKey> = []
    @State private var editingAgent: AggregatedAgentItem?
    @State private var showSpaceManager = false
    @FocusState private var isSearchFocused: Bool

    private let sessionCache = CollieCaches.shared.sessions

    private var allAgents: [AggregatedAgentItem] {
        connectionManager.stableOrderedAgents
    }

    private var selectedSpace: SpaceProfile? {
        spaceStore.selectedSpaceID == SpaceProfile.allSpaceID
            ? nil
            : spaceStore.space(withID: spaceStore.selectedSpaceID)
    }

    private var scopedMachines: [MachineProfile] {
        guard let selectedSpace else { return machineStore.machines }
        return machineStore.machines.filter { spaceStore.space(for: $0).id == selectedSpace.id }
    }

    private var onlineScopedMachineCount: Int {
        scopedMachines.filter { connectionManager.runtime(for: $0.id).connectionState.isConnected }.count
    }

    private var isScopedRefreshing: Bool {
        connectionManager.isVisiblyRefreshing(for: scopedMachines)
    }

    private var scopedAgents: [AggregatedAgentItem] {
        guard let selectedSpace else { return allAgents }
        return allAgents.filter { spaceStore.space(for: $0.machine).id == selectedSpace.id }
    }

    private func remoteHome(for machineID: UUID) -> String? {
        connectionManager.runtime(for: machineID).remoteHomeDir
    }

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func matchesFilter(_ item: AggregatedAgentItem) -> Bool {
        let statusMatches: Bool = switch filter {
        case .all: true
        case .attention: item.agent.agentStatus == .blocked
        case .running: item.agent.agentStatus == .working
        }
        guard statusMatches else { return false }
        let q = trimmedSearchQuery
        guard !q.isEmpty else { return true }
        let summary = sessionCache.summaries[item.cacheKey]
        let title = spaceStore.resolvedTitle(for: item, summary: summary).lowercased()
        let project = (item.projectName ?? item.workspaceLabel).lowercased()
        let machine = item.machine.name.lowercased()
        let cli = item.cliShortLabel.lowercased()
        let msg = (item.agent.message ?? "").lowercased()
        return title.contains(q) || project.contains(q) || machine.contains(q) || cli.contains(q) || msg.contains(q)
    }

    private var filteredAgents: [AggregatedAgentItem] {
        scopedAgents.filter(matchesFilter)
    }

    private var carouselItems: [AggregatedAgentItem] {
        filteredAgents
    }

    private var attentionCount: Int {
        scopedAgents.count { $0.agent.agentStatus == .blocked }
    }

    private var runningCount: Int {
        scopedAgents.count { $0.agent.agentStatus == .working }
    }

    private var shouldShowFilterBar: Bool {
        attentionCount > 0 || runningCount > 0 || filter != .all
    }

    var body: some View {
        let summaries = sessionCache.summaries

        VStack(spacing: 0) {
            deckTopBar

            if !presentation.isOverlay {
                VStack(spacing: 0) {
                    spaceRailStrip(showCloseButton: false)
                        .padding(.horizontal, 16)
                        .padding(.top, 2)

                    TEHairline()
                }
                .background(TE.chassis)
            }

            if showSearchBar {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TE.inkMuted)
                    TextField("搜索仓库、任务标题、节点或 CLI…", text: $searchQuery)
                        .font(.system(size: 13.5))
                        .foregroundStyle(TE.ink)
                        .focused($isSearchFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !searchQuery.isEmpty {
                        Button {
                            TEHaptics.soft()
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(TE.inkMuted)
                        }
                        .buttonStyle(.plain)
                    }
                    Button("DONE") {
                        TEHaptics.soft()
                        isSearchFocused = false
                        TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                            searchQuery = ""
                            showSearchBar = false
                        }
                    }
                    .font(TE.silkscreen(9, weight: .bold))
                    .foregroundStyle(TE.inkSecondary)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(isSearchFocused ? TE.orange.opacity(0.6) : TE.hairlineStrong, lineWidth: 0.75)
                )
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(
                    TEMotion.transition(
                        .move(edge: .top).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            }

            Group {
                if machineStore.machines.isEmpty {
                    ScrollView {
                        emptyUnitCard(
                            code: "SYS // 00",
                            title: "NO NODES CONFIGURED",
                            subtitle: "切到 02 NODES 添加你的 Tailscale 主机并归属到 PERSONAL 或 WORK Space。"
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, presentation.isOverlay ? 24 : 96)
                    }
                } else if scopedAgents.isEmpty {
                    ScrollView {
                        VStack(spacing: 14) {
                            emptyUnitCard(
                                code: "SPACE // QUIET",
                                title: isScopedRefreshing ? "SYNCING NODES…" : "NO ACTIVE AGENTS",
                                subtitle: scopedMachines.isEmpty
                                    ? "当前 Space 下还没有分配主机。点右侧 ··· 管理 Space，或在 02 NODES 编辑主机归属。"
                                    : "下拉刷新同步主机状态，点右上角 + NEW 启动新会话，或去 02 NODES 恢复历史会话。",
                                actionTitle: scopedMachines.isEmpty ? "MANAGE SPACES" : "LAUNCH AGENT"
                            ) {
                                if scopedMachines.isEmpty {
                                    showSpaceManager = true
                                } else {
                                    launchInCurrentSpace()
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, presentation.isOverlay ? 24 : 96)
                    }
                    .refreshable {
                        await connectionManager.refreshAllMachines(probeFirst: true)
                    }
                } else if spaceStore.deckLayoutMode == .grid {
                    gridDeckContent(summaries: summaries)
                } else {
                    carouselDeckContent(summaries: summaries)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if presentation.isOverlay {
                TEHairline()
                spaceRailStrip(showCloseButton: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .background(TE.chassis)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .task(id: scenePhase) {
            guard !presentation.isOverlay,
                  scenePhase == .active,
                  !ProcessInfo.processInfo.arguments.contains("-seedDemo") else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, scenePhase == .active else { break }
                guard !machineStore.machines.isEmpty,
                      CollieCaches.shared.sessions.activeKey == nil,
                      !ProcessInfo.processInfo.isLowPowerModeEnabled else { continue }
                await connectionManager.refreshAllMachines(probeFirst: false, triggerPrefetch: true, userInitiated: false)
            }
        }
        .sheet(item: $editingAgent) { item in
            AgentMetadataSheet(
                item: item,
                spaceStore: spaceStore,
                isCurrentHQ: false,
                remoteHomeDir: remoteHome(for: item.machine.id),
                onManageSpaces: {
                    editingAgent = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showSpaceManager = true
                    }
                }
            )
            .presentationDetents([.height(260)])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSpaceManager) {
            SpaceManagerSheet(
                spaceStore: spaceStore,
                machineStore: machineStore
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Top Bar

    private var deckTopBar: some View {
        TETopBar(
            isLoading: false,
            showBottomDivider: presentation.isOverlay
        ) {
            HStack(spacing: 7) {
                TEBreathingLED(
                    color: presentation.isOverlay
                        ? (selectedSpace?.accentToken.color ?? TE.orange)
                        : (onlineScopedMachineCount > 0 ? TE.green : (isScopedRefreshing ? TE.amber : TE.inkMuted)),
                    size: 7,
                    active: isScopedRefreshing
                )
                Text(
                    presentation.isOverlay
                        ? "SPACE // \(selectedSpace?.displayName.uppercased() ?? "ALL")"
                        : "SONDE"
                )
                .font(TE.silkscreen(presentation.isOverlay ? 11.5 : 13.5, weight: .bold))
                .tracking(presentation.isOverlay ? 1.4 : 2.2)
                .foregroundStyle(TE.ink)
                .lineLimit(1)

                if !presentation.isOverlay && !scopedMachines.isEmpty {
                    Button {
                        TEHaptics.soft()
                        Task { await connectionManager.refreshAllMachines(probeFirst: true) }
                    } label: {
                        Text(String(format: "%d/%d", onlineScopedMachineCount, scopedMachines.count))
                            .font(TE.mono(10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(TE.inkMuted)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.94))
                    .accessibilityLabel("同步节点状态")
                }
            }
        } trailing: {
            HStack(spacing: 8) {
                if !machineStore.machines.isEmpty {
                    Button {
                        TEHaptics.click()
                        launchInCurrentSpace()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("NEW")
                                .font(TE.silkscreen(10, weight: .bold))
                                .tracking(0.8)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(TE.orange, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.88))
                    .accessibilityLabel("启动新 Agent")
                }

                if presentation.isOverlay {
                    Button {
                        TEHaptics.soft()
                        onCloseOverlay()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(TE.ink)
                            .frame(width: 30, height: 30)
                            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(TETactileButtonStyle())
                    .accessibilityLabel("关闭多任务视图")
                } else {
                    Button {
                        TEHaptics.soft()
                        onOpenSettings()
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TE.ink)
                            .frame(width: 30, height: 30)
                            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(TETactileButtonStyle())
                    .accessibilityLabel("设置")
                }
            }
        }
    }

    private var layoutModeSwitch: some View {
        HStack(spacing: 2) {
            ForEach(DeckLayoutMode.allCases) { mode in
                let active = spaceStore.deckLayoutMode == mode
                Button {
                    guard !active else { return }
                    TEHaptics.click()
                    TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                        spaceStore.deckLayoutMode = mode
                    }
                } label: {
                    Image(systemName: mode.systemImage)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? TE.ink : TE.inkMuted.opacity(0.65))
                        .frame(width: 26, height: 24)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(TE.well)
                                    .matchedGeometryEffect(id: "deckLayoutPill", in: layoutSwitchNS)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
                .accessibilityLabel(mode == .grid ? "2 列网格视图" : "横向大卡视图")
            }
        }
    }

    // MARK: - Space Rail (Minimal Borderless Tabs)

    private func spaceRailStrip(showCloseButton: Bool) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    spaceTabButton(
                        id: SpaceProfile.allSpaceID,
                        label: "ALL",
                        accent: TE.ink,
                        attnCount: allAgents.count { $0.agent.agentStatus == .blocked }
                    )
                    ForEach(spaceStore.spaces) { sp in
                        let attn = allAgents.count {
                            spaceStore.space(for: $0.machine).id == sp.id && $0.agent.agentStatus == .blocked
                        }
                        spaceTabButton(
                            id: sp.id,
                            label: sp.displayName.uppercased(),
                            accent: sp.accentToken.color,
                            attnCount: attn
                        )
                    }
                }
            }

            HStack(spacing: 2) {
                Button {
                    TEHaptics.soft()
                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                        showSearchBar.toggle()
                        if showSearchBar {
                            isSearchFocused = true
                        } else {
                            isSearchFocused = false
                            searchQuery = ""
                        }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(showSearchBar || !searchQuery.isEmpty ? TE.orange : TE.inkMuted)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("搜索任务")

                layoutModeSwitch

                Button {
                    TEHaptics.soft()
                    showSpaceManager = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TE.inkMuted)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
                .accessibilityLabel("管理 Space")

                if showCloseButton {
                    Button {
                        TEHaptics.soft()
                        onCloseOverlay()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(TE.inkSecondary)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TETactileButtonStyle())
                    .accessibilityLabel("收起多任务视图")
                }
            }
            .padding(.bottom, showCloseButton ? 0 : 4)
        }
    }

    private func spaceTabButton(id: String, label: String, accent: Color, attnCount: Int) -> some View {
        let active = spaceStore.selectedSpaceID == id
        return Button {
            guard !active else { return }
            TEHaptics.click()
            TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                spaceStore.selectedSpaceID = id
                filter = .all
            }
        } label: {
            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    if id != SpaceProfile.allSpaceID {
                        TELEDDot(
                            color: active ? accent : TE.inkMuted.opacity(0.45),
                            size: 5,
                            glow: active
                        )
                    }
                    Text(label)
                        .font(TE.silkscreen(10.5, weight: active ? .bold : .semibold))
                        .tracking(0.8)
                        .foregroundStyle(active ? TE.ink : TE.inkMuted)
                        .lineLimit(1)
                    if attnCount > 0 {
                        Text("\(attnCount)")
                            .font(TE.silkscreen(8.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(TE.orange, in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                    }
                }
                .padding(.top, 5)

                ZStack {
                    Color.clear.frame(height: 2)
                    if active {
                        Capsule(style: .continuous)
                            .fill(id == SpaceProfile.allSpaceID ? TE.ink : accent)
                            .frame(height: 2)
                            .matchedGeometryEffect(id: "spaceSwitchPill", in: spaceSwitchNS)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Filter & Telemetry Sub-bar (Shown only when active alerts/runs exist)

    private var filterTelemetryStrip: some View {
        HStack(spacing: 6) {
            filterChip(.all, label: "ALL", count: scopedAgents.count, tint: TE.ink)
            if attentionCount > 0 || filter == .attention {
                filterChip(.attention, label: "ATTN", count: attentionCount, tint: TE.orange, isAttn: true)
            }
            if runningCount > 0 || filter == .running {
                filterChip(.running, label: "RUN", count: runningCount, tint: TE.amber)
            }
            Spacer(minLength: 4)
        }
    }

    private func filterChip(_ target: DeckFilter, label: String, count: Int, tint: Color, isAttn: Bool = false) -> some View {
        let active = filter == target
        return Button {
            TEHaptics.soft()
            TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                filter = (active && target != .all) ? .all : target
            }
        } label: {
            HStack(spacing: 4.5) {
                if isAttn && count > 0 {
                    TELEDDot(color: active ? .white : TE.orange, size: 4.5, glow: !active)
                } else if active {
                    TELEDDot(color: target == .running ? TE.amber : TE.orange, size: 4.5, glow: true)
                }
                Text("\(label) \(count)")
                    .font(TE.silkscreen(9, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(
                        active
                            ? (isAttn ? Color.white : TE.ink)
                            : (isAttn && count > 0 ? TE.orange : TE.inkSecondary)
                    )
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                active ? (isAttn ? TE.orange : TE.keycap) : TE.panel,
                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(
                        active
                            ? (isAttn ? Color.clear : TE.hairlineStrong)
                            : (isAttn && count > 0 ? TE.orange.opacity(0.45) : TE.hairline),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.94))
    }

    // MARK: - Mode A: 2-Column Snapshot Grid (Non-lazy to avoid iOS 26 pop-back blank ScrollView bug)

    private func gridDeckContent(summaries: [SessionCacheKey: SessionPreviewSummary]) -> some View {
        let items = filteredAgents
        let rowCount = (items.count + 1) / 2

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if shouldShowFilterBar {
                    filterTelemetryStrip
                        .padding(.bottom, -2)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TESilkscreenLabel(text: "ACTIVE UNITS // 活跃会话")
                        Spacer()
                        Text(String(format: "%02d", items.count))
                            .font(TE.silkscreen(9.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(TE.inkSecondary)
                    }
                    .padding(.horizontal, 2)

                    if items.isEmpty {
                        TEModuleCard {
                            Text(filter == .all ? "当前 Space 暂无活跃会话，点右上角 + NEW 启动新会话，或去 02 NODES 恢复历史。" : "当前筛选下暂无匹配任务。")
                                .font(.footnote)
                                .foregroundStyle(TE.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    } else {
                        VStack(spacing: 10) {
                            ForEach(0..<rowCount, id: \.self) { row in
                                let leftIndex = row * 2
                                let rightIndex = leftIndex + 1
                                HStack(alignment: .top, spacing: 10) {
                                    taskGridCard(items[leftIndex], summary: summaries[items[leftIndex].cacheKey])
                                        .frame(maxWidth: .infinity)
                                    if rightIndex < items.count {
                                        taskGridCard(items[rightIndex], summary: summaries[items[rightIndex].cacheKey])
                                            .frame(maxWidth: .infinity)
                                    } else {
                                        Color.clear
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, shouldShowFilterBar ? 12 : 14)
            .padding(.bottom, presentation.isOverlay ? 24 : 112)
        }
        .refreshable {
            await connectionManager.refreshAllMachines(probeFirst: true)
        }
    }

    // MARK: - Mode B: iOS App Switcher Horizontal Large Cards

    private func carouselDeckContent(summaries: [SessionCacheKey: SessionPreviewSummary]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if shouldShowFilterBar {
                    filterTelemetryStrip
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }

                if carouselItems.isEmpty {
                    TEModuleCard {
                        Text("当前筛选下暂无可展示的 Agent。")
                            .font(.footnote)
                            .foregroundStyle(TE.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 24)
                } else {
                    GeometryReader { geo in
                        let cardWidth = max(276, min(geo.size.width * 0.85, 368))
                        let sidePad = max(16, (geo.size.width - cardWidth) / 2)
                        let cardHeight: CGFloat = 390

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(Array(carouselItems.enumerated()), id: \.element.id) { idx, item in
                                    carouselLargeCard(
                                        item,
                                        summary: summaries[item.cacheKey],
                                        isHQ: false,
                                        slotIndex: idx + 1,
                                        slotTotal: carouselItems.count,
                                        width: cardWidth,
                                        height: cardHeight
                                    )
                                }
                            }
                            .scrollTargetLayout()
                            .padding(.horizontal, sidePad)
                            .padding(.top, shouldShowFilterBar ? 2 : 14)
                        }
                        .scrollTargetBehavior(.viewAligned)
                    }
                    .frame(height: 416)
                }
            }
            .padding(.bottom, presentation.isOverlay ? 24 : 108)
        }
        .refreshable {
            await connectionManager.refreshAllMachines(probeFirst: true)
        }
    }

    // MARK: - Cards

    private func taskGridCard(_ item: AggregatedAgentItem, summary: SessionPreviewSummary?) -> some View {
        let isBlocked = item.agent.agentStatus == .blocked
        let isCurrent = presentation.currentCacheKey == item.cacheKey
        let title = spaceStore.resolvedTitle(for: item, summary: summary)
        let preview = summary?.resolvedPreview(status: item.agent.agentStatus, agentMessage: item.agent.message)
            ?? SessionPreviewSummary.compactLine(item.agent.message)
            ?? "等待会话输出…"
        let isMonoSnap = summary?.previewKind == .command || item.agent.agentStatus == .working
        let ageDate = summary?.capturedAt ?? connectionManager.runtime(for: item.machine.id).lastUpdated
        let project = item.projectName ?? item.workspaceLabel

        let isSendingApproval = sendingApprovalKeys.contains(item.cacheKey)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                select(item, isHQ: false)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    // Card header strip
                    HStack(spacing: 5) {
                        TEBreathingLED(
                            color: statusLED(item.agent.agentStatus),
                            size: 5.5,
                            active: item.agent.agentStatus == .working
                        )
                        Text(project)
                            .font(TE.mono(10.5, weight: .bold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        statusBadge(item.agent.agentStatus, isCurrent: isCurrent)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(isBlocked ? TE.orangeWash : TE.well.opacity(0.7))

                    TEHairline()

                    // Body: task intent title + recessed live snapshot box
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)

                        Text(preview)
                            .font(isMonoSnap ? TE.mono(10) : .system(size: 11))
                            .foregroundStyle(isBlocked ? TE.ink : TE.inkSecondary)
                            .lineLimit(3)
                            .lineSpacing(1.5)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .background(
                                isBlocked ? TE.orangeWash.opacity(0.75) : TE.chassis.opacity(0.85),
                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .strokeBorder(isBlocked ? TE.orange.opacity(0.3) : TE.hairline, lineWidth: 0.75)
                            )
                    }
                    .padding(.horizontal, 9)
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                    // Footer metadata (long-press card to rename / pin HQ)
                    HStack(spacing: 4) {
                        cliChip(item.cliShortLabel, compact: true)
                        Text(shortMachineName(item.machine.name))
                            .font(TE.mono(9.5, weight: .medium))
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if let ageDate {
                            Text(SessionRelativeAge.label(since: ageDate))
                                .font(TE.mono(9))
                                .monospacedDigit()
                                .foregroundStyle(TE.inkMuted)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.bottom, 7)
                }
            }
            .buttonStyle(TERowButtonStyle(cornerRadius: 0))

            if isBlocked {
                TEHairline()
                HStack(spacing: 6) {
                    Button {
                        sendQuickApproval(item, allow: true)
                    } label: {
                        if isSendingApproval {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                        } else {
                            Text("ALLOW")
                                .font(TE.silkscreen(9, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                        }
                    }
                    .background(TE.orange, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                    .disabled(isSendingApproval)

                    Button {
                        sendQuickApproval(item, allow: false)
                    } label: {
                        Text("DENY")
                            .font(TE.silkscreen(9, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(TE.inkSecondary)
                            .frame(width: 52, height: 24)
                            .background(TE.keycap, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                    .disabled(isSendingApproval)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(TE.orangeWash.opacity(0.35))
            }
        }
        .background(TE.panel)
        .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                .strokeBorder(
                    isCurrent ? TE.blue : (isBlocked ? TE.orange : TE.hairline),
                    lineWidth: (isCurrent || isBlocked) ? 1.25 : 0.75
                )
        )
        .contextMenu {
            agentContextMenu(item: item, isHQ: false)
        }
    }

    private func sendQuickApproval(_ item: AggregatedAgentItem, allow: Bool) {
        let key = item.cacheKey
        guard !sendingApprovalKeys.contains(key) else { return }
        TEHaptics.click()
        sendingApprovalKeys.insert(key)
        Task {
            defer { sendingApprovalKeys.remove(key) }
            if let v2 = item.edgeSession, let pending = v2.pendingApprovals.first {
                let chosen = pending.options.first { opt in
                    let k = (opt.kind ?? opt.id).lowercased()
                    return allow ? (k.contains("allow") || k.contains("accept")) : (k.contains("reject") || k.contains("deny"))
                } ?? (allow ? pending.options.first : pending.options.last)
                if let chosen {
                    try? await connectionManager.respondV2Approval(
                        sessionId: v2.id,
                        approvalId: pending.approvalId,
                        optionId: chosen.id,
                        on: item.machine
                    )
                }
                return
            }
            let keys = allow ? ["enter"] : ["escape"]
            try? await connectionManager.sendKeysToPane(keys, paneId: item.agent.paneId, on: item.machine)
            try? await Task.sleep(for: .milliseconds(550))
            await connectionManager.refreshMachine(item.machine, allowRetryOnStaleSocket: false, triggerMachinePrefetch: true)
        }
    }

    private func carouselLargeCard(
        _ item: AggregatedAgentItem,
        summary: SessionPreviewSummary?,
        isHQ: Bool,
        slotIndex: Int,
        slotTotal: Int,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let isBlocked = item.agent.agentStatus == .blocked
        let isCurrent = presentation.currentCacheKey == item.cacheKey
        let space = spaceStore.space(for: item.machine)
        let title = spaceStore.resolvedTitle(for: item, summary: summary)
        let preview = summary?.resolvedPreview(status: item.agent.agentStatus, agentMessage: item.agent.message)
            ?? SessionPreviewSummary.compactLine(item.agent.message)
        let snippets = summary?.previewSnippets ?? []
        let ageDate = summary?.capturedAt ?? connectionManager.runtime(for: item.machine.id).lastUpdated

        // Suppress duplicate user prompt quote when the card title already displays that same prompt.
        let distinctUserPrompt: String? = {
            guard let prompt = summary?.lastUserPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !prompt.isEmpty else { return nil }
            let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if prompt == normalizedTitle
                || prompt.hasPrefix(normalizedTitle)
                || normalizedTitle.hasPrefix(prompt) {
                return nil
            }
            return prompt
        }()

        return Button {
            select(item, isHQ: isHQ)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Clean unified card body — no nested sub-frames or redundant chrome
                VStack(alignment: .leading, spacing: 12) {
                    // Subtle top metadata line
                    HStack(spacing: 6) {
                        TEBreathingLED(
                            color: statusLED(item.agent.agentStatus),
                            size: 6,
                            active: item.agent.agentStatus == .working
                        )
                        if isHQ {
                            Text("HQ")
                                .font(TE.silkscreen(8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(space.accentToken.color, in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        }
                        Text(item.projectName ?? item.workspaceLabel)
                            .font(TE.mono(11.5, weight: .semibold))
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(1)
                        Text("· \(item.cliShortLabel)")
                            .font(TE.silkscreen(9, weight: .bold))
                            .foregroundStyle(cliAccent(item.cliShortLabel))
                            .fixedSize()
                        Spacer(minLength: 4)
                        if isBlocked || item.agent.agentStatus == .working || isCurrent {
                            statusBadge(item.agent.agentStatus, isCurrent: isCurrent)
                        }
                    }

                    // Primary title
                    Text(title)
                        .font(.system(size: 17.5, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    // Optional distinct user prompt line (lightweight accent bar, no box)
                    if let distinctUserPrompt {
                        HStack(alignment: .top, spacing: 8) {
                            Rectangle()
                                .fill(TE.orange)
                                .frame(width: 2)
                            Text(distinctUserPrompt)
                                .font(.footnote)
                                .foregroundStyle(TE.inkSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    // Live agent output preview (filter out duplicate attention line when we show the callout box below)
                    let displaySnippets = isBlocked
                        ? snippets.filter { !$0.hasPrefix("● ") }
                        : snippets

                    if !displaySnippets.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(displaySnippets.prefix(6).enumerated()), id: \.offset) { _, line in
                                let isCodeLike = line.hasPrefix("▸ ") || line.hasPrefix("✎ ") || line.hasPrefix("[")
                                Text(line)
                                    .font(isCodeLike ? TE.mono(11.5) : .subheadline)
                                    .foregroundStyle(isCodeLike ? TE.ink.opacity(0.85) : TE.inkSecondary)
                                    .lineLimit(3)
                                    .lineSpacing(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    } else if let preview, !preview.isEmpty, !isBlocked {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(8)
                            .lineSpacing(3.5)
                            .multilineTextAlignment(.leading)
                    } else if !isBlocked {
                        Text("进入会话同步实时输出…")
                            .font(.footnote)
                            .foregroundStyle(TE.inkMuted)
                    }

                    if isBlocked, let preview, !preview.isEmpty {
                        HStack(alignment: .top, spacing: 7) {
                            TELEDDot(color: TE.orange, size: 5.5, glow: true)
                                .padding(.top, 4)
                            Text(preview)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(TE.ink)
                                .lineLimit(3)
                                .lineSpacing(2)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(TE.orangeWash, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(TE.orange.opacity(0.3), lineWidth: 0.75)
                        )
                    }

                    Spacer(minLength: 8)

                    // Quiet single-line footer with slot telemetry
                    HStack(spacing: 6) {
                        Text(shortMachineName(item.machine.name))
                            .font(TE.mono(10.5, weight: .medium))
                            .foregroundStyle(TE.inkSecondary)
                        if let ageDate {
                            Text("· \(SessionRelativeAge.label(since: ageDate))")
                                .font(TE.mono(10.5))
                                .monospacedDigit()
                                .foregroundStyle(TE.inkMuted)
                        }
                        Spacer()
                        if isCurrent {
                            Text("NOW")
                                .font(TE.silkscreen(9, weight: .bold))
                                .foregroundStyle(TE.blue)
                        } else if slotTotal > 1 {
                            Text(String(format: "%02d / %02d", slotIndex, slotTotal))
                                .font(TE.silkscreen(9, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(TE.inkMuted)
                        }
                    }
                }
                .padding(16)
            }
            .frame(width: width, height: height, alignment: .top)
            .background(TE.panel)
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel + 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerPanel + 4, style: .continuous)
                    .strokeBorder(
                        isCurrent ? TE.blue : (isBlocked ? TE.orange : TE.hairline),
                        lineWidth: (isCurrent || isBlocked) ? 1.25 : 0.75
                    )
            )
        }
        .buttonStyle(TERowButtonStyle(cornerRadius: TE.cornerPanel + 4))
        .contextMenu {
            agentContextMenu(item: item, isHQ: isHQ)
        }
    }

    @ViewBuilder
    private func agentContextMenu(item: AggregatedAgentItem, isHQ: Bool) -> some View {
        Button {
            editingAgent = item
        } label: {
            Label("重命名备注", systemImage: "pencil")
        }
    }

    // MARK: - Helpers

    private func select(_ item: AggregatedAgentItem, isHQ: Bool) {
        TEHaptics.click()
        let target = item.terminalTarget
        spaceStore.recordVisitedSession(target, isHQ: isHQ)
        onSelectTarget(target)
    }

    private func launchInCurrentSpace() {
        let machineID = scopedMachines.first?.id
        onLaunchAgent(AgentLaunchContext(machineID: machineID))
    }

    private func shortMachineName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 10 { return trimmed }
        if let first = trimmed.split(separator: " ").first, first.count >= 2 {
            return String(first)
        }
        return String(trimmed.prefix(10))
    }

    private func cliChip(_ code: String, compact: Bool = false) -> some View {
        let color = cliAccent(code)
        return Text(code)
            .font(TE.silkscreen(compact ? 7.5 : 8.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, compact ? 4.5 : 5.5)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }

    private func statusBadge(_ status: HerdrAgentStatus, isCurrent: Bool) -> some View {
        let isBlocked = status == .blocked
        let text = isCurrent ? "NOW" : statusCode(status)
        let fg: Color = isBlocked ? .white : (isCurrent ? TE.blue : statusLED(status))
        let bg: Color = isBlocked ? TE.orange : (isCurrent ? TE.blueWash : TE.panel)
        return Text(text)
            .font(TE.silkscreen(8, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            .fixedSize()
    }

    private func cliAccent(_ code: String) -> Color {
        if code.hasPrefix("AGY") { return TE.blue }
        if code.hasPrefix("CLAUDE") { return TE.orange }
        if code.hasPrefix("CODEX") { return TE.green }
        if code.hasPrefix("GEMINI") { return TE.amber }
        return TE.inkSecondary
    }

    private func statusLED(_ status: HerdrAgentStatus) -> Color {
        switch status {
        case .blocked: TE.orange
        case .working: TE.amber
        case .done: TE.green
        case .idle, .unknown: TE.inkMuted
        }
    }

    private func statusCode(_ status: HerdrAgentStatus) -> String {
        switch status {
        case .blocked: "ATTN"
        case .working: "RUN"
        case .done: "DONE"
        case .idle: "IDLE"
        case .unknown: "—"
        }
    }

    private func emptyUnitCard(
        code: String,
        title: String,
        subtitle: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        TEModuleCard {
            VStack(alignment: .leading, spacing: 8) {
                TESilkscreenLabel(text: code)
                Text(title)
                    .font(TE.mono(15, weight: .semibold))
                    .foregroundStyle(TE.ink)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(TE.inkSecondary)
                    .lineSpacing(3)
                if let actionTitle, let action {
                    Button(actionTitle) {
                        TEHaptics.click()
                        action()
                    }
                    .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
    }
}

// MARK: - Agent Metadata Sheet (Custom Alias & Pin HQ)

struct AgentMetadataSheet: View {
    let item: AggregatedAgentItem
    let spaceStore: SpaceStore
    let isCurrentHQ: Bool
    let remoteHomeDir: String?
    var onManageSpaces: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var aliasText = ""
    @FocusState private var isFocused: Bool

    private var space: SpaceProfile {
        spaceStore.space(for: item.machine)
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CANCEL") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: "AGENT // METADATA", color: TE.ink)
            } trailing: {
                Button("SAVE") {
                    TEHaptics.click()
                    spaceStore.setAlias(
                        aliasText,
                        machineID: item.machine.id,
                        paneID: item.agent.paneId,
                        sessionIdentity: item.agent.sessionIdentity
                    )
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    TELEDDot(color: space.accentToken.color, size: 6, glow: true)
                    Text("\(space.displayName.uppercased()) · \(item.machine.name) · \(item.projectName ?? item.workspaceLabel) · \(item.cliShortLabel)")
                        .font(TE.mono(11))
                        .foregroundStyle(TE.inkSecondary)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    TESilkscreenLabel(text: "CUSTOM TASK TITLE（本地中文备注）")
                    TextField("输入任务标题，留空恢复自动提取…", text: $aliasText)
                        .font(.body)
                        .foregroundStyle(TE.ink)
                        .focused($isFocused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(isFocused ? TE.orange.opacity(0.7) : TE.hairlineStrong, lineWidth: 0.75)
                        )
                        .submitLabel(.done)
                        .onSubmit {
                            spaceStore.setAlias(
                                aliasText,
                                machineID: item.machine.id,
                                paneID: item.agent.paneId,
                                sessionIdentity: item.agent.sessionIdentity
                            )
                            dismiss()
                        }
                }

                if !aliasText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("重置为自动标题") {
                        TEHaptics.soft()
                        aliasText = ""
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                }

                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .background(TE.chassis.ignoresSafeArea())
        .onAppear {
            aliasText = spaceStore.alias(for: item) ?? ""
        }
    }
}

// MARK: - Space Manager & Editor Sheets

struct SpaceManagerSheet: View {
    let spaceStore: SpaceStore
    let machineStore: MachineStore

    @Environment(\.dismiss) private var dismiss
    @State private var editingSpace: SpaceProfile?
    @State private var showCreateSheet = false

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("DONE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: "SPACES // CONFIG", color: TE.ink)
            } trailing: {
                Button("+ SPACE") {
                    TEHaptics.click()
                    showCreateSheet = true
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("每台主机可归属一个 Space，用来按工作/个人环境分组展示节点与会话。")
                        .font(.footnote)
                        .foregroundStyle(TE.inkSecondary)
                        .lineSpacing(2.5)
                        .padding(.horizontal, 2)

                    ForEach(spaceStore.spaces) { space in
                        let assigned = machineStore.machines.filter { spaceStore.space(for: $0).id == space.id }
                        TEModuleCard {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 8) {
                                    TELEDDot(color: space.accentToken.color, size: 7, glow: true)
                                    Text(space.displayName.uppercased())
                                        .font(TE.silkscreen(11, weight: .bold))
                                        .foregroundStyle(TE.ink)
                                    Spacer()
                                    Text(String(format: "%02d NODES", assigned.count))
                                        .font(TE.silkscreen(9.5, weight: .semibold))
                                        .foregroundStyle(TE.inkSecondary)
                                    Button("EDIT") {
                                        TEHaptics.soft()
                                        editingSpace = space
                                    }
                                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(TE.well.opacity(0.6))

                                TEHairline()

                                VStack(alignment: .leading, spacing: 6) {
                                    if assigned.isEmpty {
                                        Text("暂无主机分配到此 Space（前往 02 NODES 编辑节点归属）")
                                            .font(.caption)
                                            .foregroundStyle(TE.inkMuted)
                                    } else {
                                        Text(assigned.map(\.name).joined(separator: " · "))
                                            .font(TE.mono(11))
                                            .foregroundStyle(TE.inkSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(14)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .sheet(isPresented: $showCreateSheet) {
            SpaceEditorSheet(existing: nil, spaceStore: spaceStore, machineStore: machineStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingSpace) { sp in
            SpaceEditorSheet(existing: sp, spaceStore: spaceStore, machineStore: machineStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct SpaceEditorSheet: View {
    let existing: SpaceProfile?
    let spaceStore: SpaceStore
    let machineStore: MachineStore

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accent: SpaceAccentToken = .orange

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CANCEL") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: existing == nil ? "SPACE // NEW" : "SPACE // EDIT", color: TE.ink)
            } trailing: {
                Button("SAVE") {
                    TEHaptics.click()
                    saveSpace()
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.45)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TEModuleCard {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                TESilkscreenLabel(text: "SPACE NAME")
                                TextField("WORK / PERSONAL / LAB", text: $name)
                                    .font(.body)
                                    .foregroundStyle(TE.ink)
                            }

                            TEHairline()

                            VStack(alignment: .leading, spacing: 7) {
                                TESilkscreenLabel(text: "SIGNAL ACCENT")
                                HStack(spacing: 6) {
                                    ForEach(SpaceAccentToken.allCases) { token in
                                        let active = accent == token
                                        Button {
                                            TEHaptics.soft()
                                            accent = token
                                        } label: {
                                            HStack(spacing: 4) {
                                                TELEDDot(color: token.color, size: 6, glow: active)
                                                Text(token.label)
                                                    .font(TE.silkscreen(8.5, weight: .bold))
                                                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                                            }
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(active ? TE.keycap : TE.well.opacity(0.6), in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                    .strokeBorder(active ? token.color : TE.hairline, lineWidth: 0.75)
                                            )
                                        }
                                        .buttonStyle(TETactileButtonStyle())
                                    }
                                }
                            }
                        }
                        .padding(14)
                    }

                    if let existing, !existing.isBuiltInDefault, spaceStore.spaces.count > 1 {
                        Button {
                            TEHaptics.click()
                            spaceStore.deleteSpace(id: existing.id, machineStore: machineStore)
                            dismiss()
                        } label: {
                            Text("DELETE SPACE")
                                .font(TE.silkscreen(10, weight: .bold))
                                .foregroundStyle(TE.red)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                        .strokeBorder(TE.red.opacity(0.45), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(TETactileButtonStyle())
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .onAppear {
            if let existing {
                name = existing.name
                accent = existing.accentToken
            }
        }
    }

    private func saveSpace() {
        let updated = SpaceProfile(
            id: existing?.id ?? UUID().uuidString,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            accentToken: accent,
            hqMachineID: existing?.hqMachineID,
            hqDirectory: existing?.hqDirectory,
            pinnedHQPaneKey: existing?.pinnedHQPaneKey
        )
        spaceStore.upsertSpace(updated)
        dismiss()
    }
}
