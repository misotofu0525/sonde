import SwiftUI

enum CollieRootChannel: Int, CaseIterable, Identifiable {
    case feed = 0
    case nodes = 1

    var id: Int { rawValue }

    var code: String {
        switch self {
        case .feed: "01"
        case .nodes: "02"
        }
    }

    var label: String {
        switch self {
        case .feed: "FEED"
        case .nodes: "NODES"
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var channelBarNS

    @State private var machineStore: MachineStore
    @State private var keyStore: SSHKeyStore
    @State private var spaceStore: SpaceStore
    @State private var connectionManager: SSHConnectionManager
    @State private var controllerPool = SessionControllerPool()
    @State private var selectedChannel: CollieRootChannel = .feed
    @State private var feedTerminalTarget: TerminalSessionTarget?
    @State private var feedChannelScopeSpaceID: String = SpaceProfile.allSpaceID
    @State private var nodeTerminalTarget: TerminalSessionTarget?
    @State private var nodeChannelScopeSpaceID: String = SpaceProfile.allSpaceID
    @State private var lastSessionTarget: TerminalSessionTarget?
    @State private var showSettingsSheet = false
    @State private var launchContext: AgentLaunchContext?
    @State private var didSeedDemo = false

    init() {
        let mStore = MachineStore()
        let kStore = SSHKeyStore()
        _machineStore = State(initialValue: mStore)
        _keyStore = State(initialValue: kStore)
        _spaceStore = State(initialValue: SpaceStore())
        _connectionManager = State(initialValue: SSHConnectionManager(machineStore: mStore, keyStore: kStore))
    }

    private var isInsideTerminal: Bool {
        (selectedChannel == .feed && feedTerminalTarget != nil)
            || (selectedChannel == .nodes && nodeTerminalTarget != nil)
    }

    /// Resolves the live snapshot version of `lastSessionTarget` when available so status LED stays fresh.
    private var quickResumeTarget: (target: TerminalSessionTarget, status: HerdrAgentStatus?)? {
        guard let last = lastSessionTarget else { return nil }
        if let v2 = last.edgeSession,
           let live = connectionManager.runtime(for: last.machine.id).v2Sessions.first(where: { $0.id == v2.id }) {
            return (.edgeSession(machine: last.machine, session: live), live.status.herdrStatus)
        }
        if let paneId = last.herdrPaneId,
           let live = connectionManager.aggregatedAgents.first(where: {
               $0.machine.id == last.machine.id && $0.agent.paneId == paneId
           }) {
            return (live.terminalTarget, live.agent.agentStatus)
        }
        return (last, nil)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Keep both root channels alive in ZStack so switching tabs never drops scroll offset or state.
            ZStack {
                NavigationStack {
                    InboxView(
                        machineStore: machineStore,
                        spaceStore: spaceStore,
                        connectionManager: connectionManager,
                        onSelectTarget: { target in
                            feedChannelScopeSpaceID = spaceStore.selectedSpaceID
                            lastSessionTarget = target
                            feedTerminalTarget = target
                        },
                        onLaunchAgent: { ctx in
                            launchContext = ctx
                        },
                        onOpenSettings: { showSettingsSheet = true }
                    )
                    .navigationDestination(item: $feedTerminalTarget) { target in
                        TerminalSessionView(
                            target: target,
                            machineStore: machineStore,
                            spaceStore: spaceStore,
                            connectionManager: connectionManager,
                            controllerPool: controllerPool,
                            channelScopeSpaceID: feedChannelScopeSpaceID,
                            onSwitchTarget: { next in
                                lastSessionTarget = next
                                feedTerminalTarget = next
                            },
                            onLaunchAgent: { ctx in
                                launchContext = ctx
                            }
                        )
                    }
                }
                .opacity(selectedChannel == .feed ? 1 : 0)
                .allowsHitTesting(selectedChannel == .feed)
                .accessibilityHidden(selectedChannel != .feed)

                NavigationStack {
                    MachinesView(
                        machineStore: machineStore,
                        spaceStore: spaceStore,
                        keyStore: keyStore,
                        connectionManager: connectionManager,
                        onSelectTarget: { target in
                            nodeChannelScopeSpaceID = spaceStore.space(for: target.machine).id
                            lastSessionTarget = target
                            nodeTerminalTarget = target
                        },
                        onLaunchAgent: { ctx in
                            launchContext = ctx
                        },
                        onOpenSettings: { showSettingsSheet = true },
                        onDeleteMachine: { machineID in
                            controllerPool.evict(machineID: machineID)
                            if feedTerminalTarget?.machine.id == machineID {
                                feedTerminalTarget = nil
                            }
                            if nodeTerminalTarget?.machine.id == machineID {
                                nodeTerminalTarget = nil
                            }
                            if lastSessionTarget?.machine.id == machineID {
                                lastSessionTarget = nil
                            }
                        }
                    )
                    .navigationDestination(item: $nodeTerminalTarget) { target in
                        TerminalSessionView(
                            target: target,
                            machineStore: machineStore,
                            spaceStore: spaceStore,
                            connectionManager: connectionManager,
                            controllerPool: controllerPool,
                            channelScopeSpaceID: nodeChannelScopeSpaceID,
                            onSwitchTarget: { next in
                                lastSessionTarget = next
                                nodeTerminalTarget = next
                            },
                            onLaunchAgent: { ctx in
                                launchContext = ctx
                            }
                        )
                    }
                }
                .opacity(selectedChannel == .nodes ? 1 : 0)
                .allowsHitTesting(selectedChannel == .nodes)
                .accessibilityHidden(selectedChannel != .nodes)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: selectedChannel)

            if !isInsideTerminal {
                teHardwareBottomBar
                    .transition(
                        TEMotion.transition(
                            .move(edge: .bottom).combined(with: .opacity),
                            reduceMotion: reduceMotion
                        )
                    )
            }
        }
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: isInsideTerminal)
        .background(TE.chassis.ignoresSafeArea())
        .tint(TE.orange)
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView(keyStore: keyStore, isPresentedAsSheet: true)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $launchContext) { ctx in
            LaunchAgentSheet(
                context: ctx,
                machineStore: machineStore,
                connectionManager: connectionManager
            ) { target in
                lastSessionTarget = target
                if selectedChannel == .nodes {
                    nodeChannelScopeSpaceID = spaceStore.space(for: target.machine).id
                    nodeTerminalTarget = target
                } else {
                    feedChannelScopeSpaceID = spaceStore.selectedSpaceID
                    feedTerminalTarget = target
                }
            }
            .presentationDragIndicator(.visible)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                connectionManager.handleSceneBackground()
                Task { await CollieCaches.shared.flush() }
            }
            if newPhase == .active && !didSeedDemo {
                Task {
                    await connectionManager.handleSceneActive()
                }
            }
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .task {
            bindNotificationCallbacks()
            Task { await CollieCaches.shared.sessions.warmRecents() }
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-seedDemo") && !didSeedDemo {
                didSeedDemo = true
                seedDemoState()
                return
            }
            if args.contains("-connectLocalHerdr") {
                await bootstrapLocalSimulatorHerdr(args: args)
                return
            }
            #endif
            await connectionManager.handleSceneActive()
        }
    }

    private var teHardwareBottomBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(CollieRootChannel.allCases) { channel in
                    let active = selectedChannel == channel
                    let badge = channel == .feed ? connectionManager.blockedAgentCount : 0

                    Button {
                        guard selectedChannel != channel else { return }
                        TEHaptics.click()
                        TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                            selectedChannel = channel
                        }
                    } label: {
                        HStack(spacing: 6) {
                            TELEDDot(
                                color: active ? TE.orange : (badge > 0 ? TE.orange : TE.inkMuted.opacity(0.45)),
                                size: 6,
                                glow: active || badge > 0
                            )
                            Text(channel.code)
                                .font(TE.silkscreen(9.5, weight: .bold))
                                .foregroundStyle(active ? TE.ink : TE.inkMuted)
                            Text(channel.label)
                                .font(TE.silkscreen(10.5, weight: .bold))
                                .tracking(1.0)
                                .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                            if badge > 0 {
                                Text("\(badge)")
                                    .font(TE.silkscreen(9, weight: .bold))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(TE.orange, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .transition(
                                        TEMotion.transition(
                                            .scale(scale: 0.65).combined(with: .opacity),
                                            reduceMotion: reduceMotion
                                        )
                                    )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .fill(TE.keycap)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                                    )
                                    .matchedGeometryEffect(id: "activeChannelPill", in: channelBarNS)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.9))
                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: badge)
                }
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: TE.cornerPanel + 2, style: .continuous)
                    .fill(TE.well)
                    .shadow(color: Color.black.opacity(0.16), radius: 14, y: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerPanel + 2, style: .continuous)
                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
            )

            if let resume = quickResumeTarget {
                let resumeTitle = spaceStore.resolvedTitle(
                    for: resume.target,
                    summary: CollieCaches.shared.sessions.summaries[resume.target.cacheKey]
                )
                Button {
                    TEHaptics.click()
                    if selectedChannel == .nodes {
                        nodeChannelScopeSpaceID = spaceStore.space(for: resume.target.machine).id
                        nodeTerminalTarget = resume.target
                    } else {
                        feedChannelScopeSpaceID = spaceStore.selectedSpaceID
                        feedTerminalTarget = resume.target
                    }
                } label: {
                    HStack(spacing: 6) {
                        TELEDDot(
                            color: resumeLEDColor(resume.status),
                            size: 6,
                            glow: resume.status == .blocked || resume.status == .working
                        )
                        Image(systemName: "arrow.uturn.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(TE.orange)
                        Text(resumeTitle)
                            .font(TE.mono(11, weight: .semibold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1)
                            .frame(maxWidth: 96, alignment: .leading)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 15)
                    .background(
                        RoundedRectangle(cornerRadius: TE.cornerPanel + 2, style: .continuous)
                            .fill(TE.keycap)
                            .shadow(color: Color.black.opacity(0.16), radius: 14, y: 6)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerPanel + 2, style: .continuous)
                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                    )
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.95))
                .accessibilityLabel("返回上次会话 \(resumeTitle)")
                .transition(
                    TEMotion.transition(
                        .move(edge: .trailing).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: quickResumeTarget?.target.cacheKey)
    }

    private func resumeLEDColor(_ status: HerdrAgentStatus?) -> Color {
        switch status {
        case .blocked: TE.orange
        case .working: TE.amber
        case .done: TE.green
        case .idle, .unknown, nil: TE.inkMuted
        }
    }

    private func bindNotificationCallbacks() {
        connectionManager.onAgentStatusTransitions = { transitions in
            NotificationManager.shared.notify(transitions: transitions)
        }
        NotificationManager.shared.onOpenSession = { machineID, paneID in
            openSession(machineID: machineID, machineQuery: nil, paneID: paneID)
        }
        NotificationManager.shared.onQuickApprove = { machineID, paneID in
            guard let machine = machineStore.machines.first(where: { $0.id == machineID }) else { return }
            Task {
                try? await connectionManager.sendKeysToPane(["enter"], paneId: paneID, on: machine)
                try? await Task.sleep(for: .milliseconds(500))
                await connectionManager.refreshMachine(machine, allowRetryOnStaleSocket: false, triggerMachinePrefetch: true)
            }
        }
    }

    private func handleDeepLink(_ url: URL) {
        guard let route = SondeDeepLink.parse(url) else { return }
        switch route {
        case .feed:
            selectedChannel = .feed
            feedTerminalTarget = nil
        case .nodes:
            selectedChannel = .nodes
            nodeTerminalTarget = nil
        case .session(let machineQuery, let paneID):
            let matchedUUID = machineQuery.flatMap(UUID.init(uuidString:))
            openSession(machineID: matchedUUID, machineQuery: machineQuery, paneID: paneID)
        }
    }

    private func openSession(machineID: UUID?, machineQuery: String?, paneID: String) {
        selectedChannel = .feed
        let agents = connectionManager.aggregatedAgents
        let match = agents.first { item in
            guard item.agent.paneId == paneID else { return false }
            if let machineID { return item.machine.id == machineID }
            if let q = machineQuery?.lowercased() {
                return item.machine.name.lowercased().contains(q)
                    || item.machine.host.lowercased().contains(q)
            }
            return true
        }
        if let match {
            let target = match.terminalTarget
            lastSessionTarget = target
            feedChannelScopeSpaceID = spaceStore.selectedSpaceID == SpaceProfile.allSpaceID
                ? SpaceProfile.allSpaceID
                : spaceStore.space(for: match.machine).id
            feedTerminalTarget = target
        }
    }

    #if DEBUG
    private func seedDemoState() {
        let devMac = MachineProfile(
            name: "DEV-MAC",
            host: "100.64.0.10",
            tailscaleDomain: "dev-mac.tail00000.ts.net",
            port: 22,
            username: "dev",
            authMethod: .password,
            osHint: .macOS,
            spaceID: SpaceProfile.personalID
        )
        let gpuBox = MachineProfile(
            name: "GPU-WSL",
            host: "100.64.0.11",
            tailscaleDomain: "gpu-wsl.tail00000.ts.net",
            port: 3333,
            username: "dev",
            authMethod: .password,
            osHint: .windowsWSL,
            spaceID: SpaceProfile.personalID
        )
        let cloudNode = MachineProfile(
            name: "CLOUD NODE",
            host: "100.64.0.12",
            tailscaleDomain: "cloud-node.tail00000.ts.net",
            port: 22,
            username: "root",
            authMethod: .password,
            osHint: .linux,
            spaceID: SpaceProfile.personalID
        )
        let workLaptop = MachineProfile(
            name: "WORK-LAPTOP",
            host: "100.64.0.13",
            tailscaleDomain: "work-laptop.tail00000.ts.net",
            port: 22,
            username: "dev",
            authMethod: .password,
            osHint: .macOS,
            spaceID: SpaceProfile.workID
        )

        let personalSpace = SpaceProfile(
            id: SpaceProfile.personalID,
            name: "PERSONAL",
            accentToken: .orange,
            hqMachineID: devMac.id,
            hqDirectory: "~/workspace"
        )
        let workSpace = SpaceProfile(
            id: SpaceProfile.workID,
            name: "WORK",
            accentToken: .blue,
            hqMachineID: workLaptop.id,
            hqDirectory: "~/work"
        )

        let args = ProcessInfo.processInfo.arguments
        let initialSpace: String
        if let spIdx = args.firstIndex(of: "-space"), spIdx + 1 < args.count {
            switch args[spIdx + 1].lowercased() {
            case "work": initialSpace = SpaceProfile.workID
            case "all": initialSpace = SpaceProfile.allSpaceID
            default: initialSpace = SpaceProfile.personalID
            }
        } else {
            initialSpace = SpaceProfile.personalID
        }

        spaceStore.replaceForDemo(spaces: [personalSpace, workSpace], selectedSpaceID: initialSpace)
        if let dmIdx = args.firstIndex(of: "-deckMode"), dmIdx + 1 < args.count {
            spaceStore.deckLayoutMode = args[dmIdx + 1].lowercased() == "carousel" ? .carousel : .grid
        } else {
            spaceStore.deckLayoutMode = .grid
        }

        machineStore.replaceForDemo([devMac, gpuBox, cloudNode, workLaptop])
        connectionManager.seedDemoRuntimes(primaryMac: devMac, gpuNode: gpuBox, cloudNode: cloudNode, workLaptop: workLaptop)

        if let routeIdx = args.firstIndex(of: "-route"), routeIdx + 1 < args.count {
            switch args[routeIdx + 1] {
            case "nodes":
                selectedChannel = .nodes
            case "setup":
                selectedChannel = .feed
                showSettingsSheet = true
            case "launch":
                selectedChannel = .feed
                launchContext = AgentLaunchContext()
            case "reader":
                selectedChannel = .feed
                if let first = connectionManager.aggregatedAgents.first {
                    let target: TerminalSessionTarget = .herdrAgent(
                        machine: first.machine,
                        agent: first.agent,
                        workspaceLabel: first.workspaceLabel
                    )
                    lastSessionTarget = target
                    feedTerminalTarget = target
                }
            default:
                selectedChannel = .feed
            }
        }
    }

    private func bootstrapLocalSimulatorHerdr(args: [String]) async {
        do {
            let key: StoredSSHKey
            if let existing = keyStore.keys.first(where: { $0.label == "collie-sim-test" }) {
                key = existing
            } else {
                key = try keyStore.generateKey(label: "collie-sim-test")
            }
            print("[SIM_SSH_PUBKEY] \(key.publicKeyAuthorizedLine)")

            let hostUser = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"]
                .map { URL(fileURLWithPath: $0).lastPathComponent } ?? "dev"
            let localID = UUID(uuidString: "00000000-0000-0000-0000-00000000C011")!
            let localMachine = MachineProfile(
                id: localID,
                name: "LOCAL MAC",
                host: "127.0.0.1",
                tailscaleDomain: "",
                port: 22,
                username: hostUser,
                authMethod: .generatedKey(keyID: key.id),
                osHint: .macOS
            )
            machineStore.upsert(localMachine)
            await connectionManager.handleSceneActive()

            if let paneIdx = args.firstIndex(of: "-openPane"), paneIdx + 1 < args.count {
                let wantedPane = args[paneIdx + 1]
                selectedChannel = .feed
                if let match = connectionManager.aggregatedAgents.first(where: { $0.agent.paneId == wantedPane }) {
                    let t: TerminalSessionTarget = .herdrAgent(
                        machine: match.machine,
                        agent: match.agent,
                        workspaceLabel: match.workspaceLabel
                    )
                    lastSessionTarget = t
                    feedTerminalTarget = t
                } else if let snapshot = connectionManager.runtime(for: localID).snapshot,
                          let pane = snapshot.panes.first(where: { $0.paneId == wantedPane }) {
                    let wsLabel = snapshot.workspaces.first(where: { $0.workspaceId == pane.workspaceId })?.label ?? pane.workspaceId
                    let t: TerminalSessionTarget = .herdrPane(
                        machine: localMachine,
                        pane: pane,
                        workspaceLabel: wsLabel
                    )
                    lastSessionTarget = t
                    feedTerminalTarget = t
                } else if let first = connectionManager.aggregatedAgents.first {
                    let t: TerminalSessionTarget = .herdrAgent(
                        machine: first.machine,
                        agent: first.agent,
                        workspaceLabel: first.workspaceLabel
                    )
                    lastSessionTarget = t
                    feedTerminalTarget = t
                }
            }
        } catch {
            print("[SIM_SSH_ERROR] \(error.localizedDescription)")
        }
    }
    #endif
}
