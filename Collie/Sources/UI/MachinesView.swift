import SwiftUI

struct MachinesView: View {
    let machineStore: MachineStore
    let spaceStore: SpaceStore
    let keyStore: SSHKeyStore
    let connectionManager: SSHConnectionManager
    let onSelectTarget: (TerminalSessionTarget) -> Void
    var onLaunchAgent: (AgentLaunchContext) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onDeleteMachine: (UUID) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editingMachine: MachineProfile?
    @State private var actionMachine: MachineProfile?
    @State private var showAddSheet = false
    @State private var portPromptMachine: MachineProfile?
    @State private var quickBrowserRequest: BrowserLaunchRequest?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack {
                    TESilkscreenLabel(text: "REGISTERED NODES")
                    Spacer()
                    Text(String(format: "%02d UNITS", machineStore.machines.count))
                        .font(TE.silkscreen(10, weight: .semibold))
                        .tracking(1.1)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(TE.inkSecondary)
                }
                .padding(.horizontal, 2)

                if machineStore.machines.isEmpty {
                    TEModuleCard {
                        VStack(alignment: .leading, spacing: 10) {
                            TESilkscreenLabel(text: "NODE // EMPTY")
                            Text("添加你的第一台机器")
                                .font(.headline)
                                .foregroundStyle(TE.ink)
                            Text("点右上角 ADD 添加 Tailscale 主机（macOS / Linux / Windows WSL），支持点对点直连。")
                                .font(.footnote)
                                .foregroundStyle(TE.inkSecondary)
                            Button("ADD NODE") {
                                TEHaptics.click()
                                showAddSheet = true
                            }
                            .buttonStyle(TEKeycapButtonStyle(accent: true))
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                    }
                } else {
                    ForEach(Array(machineStore.machines.enumerated()), id: \.element.id) { index, machine in
                        let rt = connectionManager.runtime(for: machine.id)
                        machineRackUnit(index: index + 1, machine: machine, runtime: rt)
                    }
                }
            }
            .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: machineStore.machines.map(\.id))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 92)
        }
        .background(TE.chassis.ignoresSafeArea())
        .refreshable {
            await connectionManager.refreshAllMachines(probeFirst: true)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            let isSyncing = connectionManager.isVisiblyRefreshing(for: machineStore.machines)
            TETopBar(isLoading: false) {
                HStack(spacing: 7) {
                    TEBreathingLED(color: TE.orange, size: 6, active: isSyncing)
                    Text("NODES")
                        .font(TE.silkscreen(13.5, weight: .bold))
                        .tracking(2.2)
                        .foregroundStyle(TE.ink)
                }
            } trailing: {
                HStack(spacing: 6) {
                    Button {
                        TEHaptics.click()
                        showAddSheet = true
                    } label: {
                        Text("+ ADD")
                    }
                    .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))

                    Button {
                        TEHaptics.soft()
                        onOpenSettings()
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TE.ink)
                            .frame(width: 32, height: 30)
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
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showAddSheet) {
            MachineEditorSheet(existing: nil, machineStore: machineStore, spaceStore: spaceStore, keyStore: keyStore) { saved in
                Task {
                    await connectionManager.refreshMachine(saved, allowRetryOnStaleSocket: true, forceEdgeProbe: true)
                }
            }
        }
        .sheet(item: $editingMachine) { machine in
            MachineEditorSheet(existing: machine, machineStore: machineStore, spaceStore: spaceStore, keyStore: keyStore) { saved in
                Task {
                    await connectionManager.invalidateEdgeClient(machineID: saved.id)
                    await connectionManager.invalidateClient(machineID: saved.id)
                    await connectionManager.refreshMachine(saved, allowRetryOnStaleSocket: true, forceEdgeProbe: true)
                }
            }
        }
        .sheet(item: $quickBrowserRequest) { req in
            InAppBrowserSheet(
                request: req,
                connectionManager: connectionManager,
                onSendScreenshot: nil,
                onSendConsoleReport: nil
            )
        }
        .sheet(item: $portPromptMachine) { machine in
            TEPortForwardSheet(machineName: machine.name) { port in
                if let raw = URL(string: "http://127.0.0.1:\(port)/") {
                    let tsURL = LinkDetector.rewriteToTailscale(url: raw, isLocal: true, machine: machine)
                    quickBrowserRequest = BrowserLaunchRequest(
                        link: DetectedLink(id: raw.absoluteString, rawURL: raw, tailscaleURL: tsURL, isLocalService: true, localPort: port),
                        machine: machine
                    )
                }
            }
            .presentationDetents([.height(310)])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $actionMachine) { machine in
            TEActionDrawerSheet(
                code: osCode(machine.osHint),
                title: machine.name.uppercased(),
                actions: [
                    TEActionItem(title: "刷新连接状态", subtitle: "\(machine.username)@\(machine.host)", systemImage: "arrow.clockwise", tint: TE.green) {
                        Task { await connectionManager.probeOrReconnect(machine: machine) }
                    },
                    TEActionItem(title: "编辑节点配置", subtitle: "修改地址、端口、认证方式", systemImage: "pencil", tint: TE.blue) {
                        editingMachine = machine
                    },
                    TEActionItem(title: "删除节点", subtitle: "断开连接并从列表移除", systemImage: "trash", isDestructive: true) {
                        Task { await connectionManager.disconnect(machineID: machine.id, removeRuntime: true) }
                        onDeleteMachine(machine.id)
                        KnownHostsStore.shared.reset(host: machine.host, port: machine.port)
                        spaceStore.cleanupDeletedMachine(machine.id)
                        keyStore.deletePassword(for: machine.id)
                        machineStore.delete(id: machine.id)
                        Task { await CollieCaches.shared.removeMachine(machine.id) }
                    },
                ]
            )
            .presentationDetents([.height(320)])
            .presentationDragIndicator(.visible)
        }
    }

    private func machineRackUnit(index: Int, machine: MachineProfile, runtime: MachineRuntimeState) -> some View {
        let space = spaceStore.space(for: machine)
        return TEModuleCard {
            VStack(alignment: .leading, spacing: 0) {
                // Silkscreen unit header
                HStack(spacing: 8) {
                    TESilkscreenLabel(text: String(format: "NODE %02d // %@", index, osCode(machine.osHint)))
                    HStack(spacing: 4) {
                        TELEDDot(color: space.accentToken.color, size: 4.5)
                        Text(space.displayName.uppercased())
                            .font(TE.silkscreen(8, weight: .bold))
                            .foregroundStyle(space.accentToken.color)
                    }
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(space.accentToken.wash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Spacer()
                    HStack(spacing: 5) {
                        TEBreathingLED(
                            color: ledColor(runtime),
                            size: 6,
                            active: runtime.connectionState == .connecting
                        )
                        TESilkscreenLabel(text: shortStatus(runtime), color: ledColor(runtime))
                    }
                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: shortStatus(runtime))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(TE.well.opacity(0.65))

                TEHairline()

                NavigationLink {
                    MachineDetailView(
                        machine: machine,
                        machineStore: machineStore,
                        spaceStore: spaceStore,
                        keyStore: keyStore,
                        connectionManager: connectionManager,
                        onSelectTarget: onSelectTarget,
                        onLaunchAgent: onLaunchAgent
                    )
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(machine.name)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(TE.ink)
                                if let badge = runtime.activeTransport.shortBadge {
                                    Text(badge)
                                        .font(TE.silkscreen(8, weight: .bold))
                                        .foregroundStyle(runtime.activeTransport.isEdge ? TE.green : TE.inkSecondary)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 2)
                                        .background(
                                            (runtime.activeTransport.isEdge ? TE.green.opacity(0.14) : TE.well),
                                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        )
                                }
                            }
                            Text("\(machine.username)@\(machine.host)\(machine.port == 22 ? "" : ":\(machine.port)")\(machine.lanHost.isEmpty ? "" : " · LAN \(machine.lanHost)")")
                                .font(TE.mono(11.5))
                                .foregroundStyle(TE.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if case .failed(let msg) = runtime.connectionState {
                                Text(msg)
                                    .font(.caption2)
                                    .foregroundStyle(TE.red)
                                    .lineLimit(1)
                                    .transition(.opacity)
                            }
                        }

                        Spacer()

                        if let agents = runtime.snapshot?.agents, !agents.isEmpty {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: "%02d", agents.count))
                                    .font(.system(size: 18, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundStyle(TE.ink)
                                TESilkscreenLabel(text: "AGENTS")
                            }
                            .transition(.opacity)
                        }

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TE.inkMuted)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TERowButtonStyle())
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: runtime.snapshot?.agents.count ?? 0)

                TEHairline()

                // Tactile keycap action strip
                HStack(spacing: 8) {
                    if case .failed = runtime.connectionState {
                        Button {
                            TEHaptics.click()
                            Task { await connectionManager.probeOrReconnect(machine: machine) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption2.weight(.bold))
                                Text("RETRY")
                            }
                        }
                        .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                    } else if runtime.connectionState == .connected(herdrAvailable: true) || runtime.snapshot != nil {
                        Button {
                            TEHaptics.click()
                            onLaunchAgent(AgentLaunchContext(machineID: machine.id))
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.caption2.weight(.bold))
                                Text("AGENT")
                            }
                        }
                        .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                    }

                    Button {
                        TEHaptics.click()
                        onSelectTarget(.plainShell(machine: machine, initialDirectory: nil))
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "terminal")
                                .font(.caption2)
                            Text("SHELL")
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))

                    Button {
                        TEHaptics.click()
                        portPromptMachine = machine
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.right")
                                .font(.caption2)
                            Text("PORT")
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))

                    Spacer()

                    Button {
                        TEHaptics.soft()
                        actionMachine = machine
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TE.inkSecondary)
                            .frame(width: 30, height: 28)
                            .background(TE.well, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    }
                    .buttonStyle(TETactileButtonStyle())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
    }

    private func ledColor(_ runtime: MachineRuntimeState) -> Color {
        switch runtime.connectionState {
        case .disconnected: runtime.snapshot != nil ? TE.amber : TE.inkMuted
        case .connecting: TE.amber
        case .connected: TE.green
        case .failed: TE.red
        }
    }

    private func shortStatus(_ runtime: MachineRuntimeState) -> String {
        switch runtime.connectionState {
        case .disconnected: runtime.snapshot != nil ? "CACHED" : "OFFLINE"
        case .connecting: "SYNC"
        case .connected(true): "HERDR OK"
        case .connected(false): "SSH OK"
        case .failed: "OFFLINE"
        }
    }

    private func osCode(_ os: MachineOSHint) -> String {
        switch os {
        case .macOS: "MACOS"
        case .linux: "LINUX"
        case .windowsWSL: "WIN-WSL"
        }
    }
}

struct MachineDetailView: View {
    let machine: MachineProfile
    let machineStore: MachineStore
    let spaceStore: SpaceStore
    let keyStore: SSHKeyStore
    let connectionManager: SSHConnectionManager
    let onSelectTarget: (TerminalSessionTarget) -> Void
    var onLaunchAgent: (AgentLaunchContext) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showEditSheet = false
    @State private var browserRequest: BrowserLaunchRequest?
    @State private var showPortAlert = false

    var body: some View {
        let rt = connectionManager.runtime(for: machine.id)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                // Quick hardware actions
                VStack(spacing: 8) {
                    if rt.connectionState == .connected(herdrAvailable: true) || rt.snapshot != nil || rt.hasNativeSessions {
                        Button {
                            TEHaptics.click()
                            onLaunchAgent(AgentLaunchContext(machineID: machine.id))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.bold))
                                Text("LAUNCH NEW AGENT")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TEKeycapButtonStyle(accent: true))
                    }

                    HStack(spacing: 10) {
                        Button {
                            TEHaptics.click()
                            onSelectTarget(.plainShell(machine: machine, initialDirectory: nil))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "terminal")
                                Text("OPEN SHELL")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TEKeycapButtonStyle())

                        Button {
                            TEHaptics.click()
                            showPortAlert = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.up.right")
                                Text("LOCAL PORT")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TEKeycapButtonStyle())
                    }
                }

                if !rt.v2Sessions.isEmpty {
                    let visibleV2 = Array(rt.v2Sessions.prefix(25))
                    VStack(alignment: .leading, spacing: 8) {
                        TESilkscreenLabel(text: "NATIVE SESSIONS & HISTORY // \(String(format: "%02d", rt.v2Sessions.count))")
                        TEModuleCard {
                            VStack(spacing: 0) {
                                ForEach(Array(visibleV2.enumerated()), id: \.element.id) { idx, sess in
                                    Button {
                                        TEHaptics.click()
                                        onSelectTarget(.edgeSession(machine: machine, session: sess))
                                    } label: {
                                        HStack(spacing: 10) {
                                            TELEDDot(
                                                color: sess.status == .blocked || sess.status == .error
                                                    ? TE.orange
                                                    : (sess.status == .working ? TE.amber : (sess.status == .done || sess.active ? TE.green : TE.inkMuted)),
                                                size: 6,
                                                glow: sess.status == .blocked || sess.status == .working || sess.active
                                            )
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(sess.displayTitle)
                                                    .font(.system(size: 15, weight: .semibold))
                                                    .foregroundStyle(TE.ink)
                                                    .lineLimit(1)
                                                HStack(spacing: 6) {
                                                    Text(sess.active ? "\(sess.providerShortLabel) · LIVE" : "\(sess.providerShortLabel) · HISTORY")
                                                        .font(TE.silkscreen(8.5, weight: .bold))
                                                        .foregroundStyle(sess.active ? TE.orange : TE.blue)
                                                    if let proj = sess.projectName {
                                                        Text(proj)
                                                            .font(TE.mono(11))
                                                            .foregroundStyle(TE.inkSecondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                            }
                                            Spacer()
                                            TESilkscreenLabel(text: sess.active ? sess.status.rawValue : "RESUME")
                                            Image(systemName: "chevron.right")
                                                .font(.caption2)
                                                .foregroundStyle(TE.inkMuted)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(TERowButtonStyle())

                                    if idx < visibleV2.count - 1 {
                                        TEHairline().padding(.leading, 30)
                                    }
                                }
                            }
                        }
                    }
                }

                if let snapshot = rt.snapshot {
                    if !snapshot.agents.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: "HERDR AGENTS // \(String(format: "%02d", snapshot.agents.count))")
                            let wsMap = Dictionary(uniqueKeysWithValues: snapshot.workspaces.map { ($0.workspaceId, $0.label) })
                            TEModuleCard {
                                VStack(spacing: 0) {
                                    ForEach(Array(snapshot.agents.enumerated()), id: \.element.id) { idx, agent in
                                        Button {
                                            TEHaptics.click()
                                            onSelectTarget(
                                                .herdrAgent(
                                                    machine: machine,
                                                    agent: agent,
                                                    workspaceLabel: wsMap[agent.workspaceId] ?? agent.workspaceId
                                                )
                                            )
                                        } label: {
                                            HStack(spacing: 10) {
                                                TELEDDot(
                                                    color: agent.agentStatus == .blocked ? TE.orange : (agent.agentStatus == .done ? TE.green : TE.amber),
                                                    size: 6,
                                                    glow: agent.agentStatus == .blocked
                                                )
                                                VStack(alignment: .leading, spacing: 2) {
                                                    let wsLabel = wsMap[agent.workspaceId] ?? agent.workspaceId
                                                    let item = AggregatedAgentItem(
                                                        machine: machine,
                                                        workspaceLabel: wsLabel,
                                                        tabLabel: "",
                                                        agent: agent,
                                                        pane: snapshot.panes.first(where: { $0.paneId == agent.paneId })
                                                    )
                                                    let title = spaceStore.resolvedTitle(
                                                        for: item,
                                                        summary: CollieCaches.shared.sessions.summaries[item.cacheKey]
                                                    )
                                                    Text(title)
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .foregroundStyle(TE.ink)
                                                        .lineLimit(1)
                                                    Text("\(item.cliShortLabel) · \(wsLabel) · \(agent.paneId)")
                                                        .font(TE.mono(11))
                                                        .foregroundStyle(TE.inkSecondary)
                                                }
                                                Spacer()
                                                TESilkscreenLabel(text: agent.agentStatus.rawValue)
                                                Image(systemName: "chevron.right")
                                                    .font(.caption2)
                                                    .foregroundStyle(TE.inkMuted)
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 12)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(TERowButtonStyle())

                                        if idx < snapshot.agents.count - 1 {
                                            TEHairline().padding(.leading, 30)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if !snapshot.workspaces.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: "WORKSPACES & PANES")
                            ForEach(snapshot.workspaces) { ws in
                                let panes = snapshot.panes.filter { $0.workspaceId == ws.workspaceId }
                                TEModuleCard {
                                    VStack(alignment: .leading, spacing: 0) {
                                        HStack {
                                            TESilkscreenLabel(text: ws.label, color: TE.ink)
                                            Spacer()
                                            TESilkscreenLabel(text: "\(panes.count) PANES")
                                            Button {
                                                TEHaptics.click()
                                                let cwd = panes.compactMap(\.effectiveCwd).first
                                                onLaunchAgent(
                                                    AgentLaunchContext(
                                                        machineID: machine.id,
                                                        workspaceID: ws.workspaceId,
                                                        directory: cwd
                                                    )
                                                )
                                            } label: {
                                                HStack(spacing: 3) {
                                                    Image(systemName: "plus")
                                                        .font(.system(size: 9, weight: .bold))
                                                    Text("AGENT")
                                                }
                                                .font(TE.silkscreen(8.5, weight: .bold))
                                                .foregroundStyle(TE.orange)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3.5)
                                                .background(TE.orangeWash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                            }
                                            .buttonStyle(TETactileButtonStyle(pressedScale: 0.94))
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(TE.well.opacity(0.6))

                                        TEHairline()

                                        ForEach(Array(panes.enumerated()), id: \.element.id) { idx, pane in
                                            Button {
                                                TEHaptics.click()
                                                onSelectTarget(.herdrPane(machine: machine, pane: pane, workspaceLabel: ws.label))
                                            } label: {
                                                HStack {
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(pane.label ?? pane.paneId)
                                                            .font(TE.mono(13, weight: .medium))
                                                            .foregroundStyle(TE.ink)
                                                        if let cwd = pane.effectiveCwd {
                                                            Text(cwd)
                                                                .font(TE.mono(10.5))
                                                                .foregroundStyle(TE.inkSecondary)
                                                                .lineLimit(1)
                                                        }
                                                    }
                                                    Spacer()
                                                    Image(systemName: "chevron.right")
                                                        .font(.caption2)
                                                        .foregroundStyle(TE.inkMuted)
                                                }
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 11)
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(TERowButtonStyle())

                                            if idx < panes.count - 1 {
                                                TEHairline().padding(.leading, 14)
                                            }
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                                }
                            }
                        }
                    }
                } else {
                    TEModuleCard {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: "STATUS // \(rt.connectionState.statusLabel)")
                            if case .failed(let message) = rt.connectionState {
                                Text(message)
                                    .font(.footnote)
                                    .foregroundStyle(TE.red)
                            } else if case .connected(false) = rt.connectionState {
                                Text("SSH 已连通，未检测到运行中的 Herdr server，可直接使用上方 OPEN SHELL 与 LOCAL PORT。")
                                    .font(.footnote)
                                    .foregroundStyle(TE.inkSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    }
                }
            }
            .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: rt.snapshot != nil)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 92)
        }
        .background(TE.chassis.ignoresSafeArea())
        .background(TEInteractivePopEnabler())
        .refreshable {
            await connectionManager.probeOrReconnect(machine: machine)
        }
        .task {
            if !rt.connectionState.isConnected {
                await connectionManager.refreshMachine(machine)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TETopBar(isLoading: rt.connectionState == .connecting) {
                HStack(spacing: 10) {
                    Button {
                        TEHaptics.soft()
                        dismiss()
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

                    Text(machine.name.uppercased())
                        .font(TE.silkscreen(12, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                }
            } trailing: {
                HStack(spacing: 6) {
                    Button {
                        TEHaptics.click()
                        Task { await connectionManager.probeOrReconnect(machine: machine) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TE.ink)
                            .symbolEffect(.rotate, isActive: rt.connectionState == .connecting && !reduceMotion)
                            .frame(width: 30, height: 30)
                            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(TETactileButtonStyle())

                    Button("EDIT") {
                        TEHaptics.click()
                        showEditSheet = true
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showEditSheet) {
            MachineEditorSheet(existing: machine, machineStore: machineStore, spaceStore: spaceStore, keyStore: keyStore) { saved in
                Task {
                    await connectionManager.invalidateEdgeClient(machineID: saved.id)
                    await connectionManager.invalidateClient(machineID: saved.id)
                    await connectionManager.refreshMachine(saved, allowRetryOnStaleSocket: true, forceEdgeProbe: true)
                }
            }
        }
        .sheet(item: $browserRequest) { req in
            InAppBrowserSheet(
                request: req,
                connectionManager: connectionManager,
                onSendScreenshot: nil,
                onSendConsoleReport: nil
            )
        }
        .sheet(isPresented: $showPortAlert) {
            TEPortForwardSheet(machineName: machine.name) { port in
                if let raw = URL(string: "http://127.0.0.1:\(port)/") {
                    let tsURL = LinkDetector.rewriteToTailscale(url: raw, isLocal: true, machine: machine)
                    browserRequest = BrowserLaunchRequest(
                        link: DetectedLink(
                            id: raw.absoluteString,
                            rawURL: raw,
                            tailscaleURL: tsURL,
                            isLocalService: true,
                            localPort: port
                        ),
                        machine: machine
                    )
                }
            }
            .presentationDetents([.height(310)])
            .presentationDragIndicator(.visible)
        }
    }
}

struct MachineEditorSheet: View {
    let existing: MachineProfile?
    let machineStore: MachineStore
    let spaceStore: SpaceStore
    let keyStore: SSHKeyStore
    var onSaved: ((MachineProfile) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var osSwitchNS
    @Namespace private var authSwitchNS

    @State private var name = ""
    @State private var host = ""
    @State private var lanHost = ""
    @State private var tailscaleDomain = ""
    @State private var portText = "22"
    @State private var edgePortText = "\(MachineProfile.defaultEdgePort)"
    @State private var username = ""
    @State private var useKeyAuth = true
    @State private var selectedKeyID: UUID?
    @State private var password = ""
    @State private var herdrPath = ""
    @State private var osHint: MachineOSHint = .macOS
    @State private var spaceID: String = SpaceProfile.personalID
    @State private var remoteUploadDir = "/tmp/collie-uploads"
    @State private var resetFeedback: String?

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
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
                TESilkscreenLabel(text: existing == nil ? "NODE // NEW" : "NODE // EDIT", color: TE.ink)
            } trailing: {
                Button("SAVE") {
                    TEHaptics.click()
                    saveProfile()
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.45)
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: canSave)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    connectionSection
                    authSection
                    herdrSection
                    if let existing {
                        let sshFP = KnownHostsStore.shared.fingerprint(for: existing.host, port: existing.port)
                        let edgeFP = KnownHostsStore.shared.edgeFingerprint(for: existing.id)
                        if sshFP != nil || edgeFP != nil {
                            tofuSection(existing: existing, sshFingerprint: sshFP, edgeFingerprint: edgeFP)
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(TE.chassis.ignoresSafeArea())
        .onAppear {
            if let existing {
                name = existing.name
                host = existing.host
                lanHost = existing.lanHost
                tailscaleDomain = existing.tailscaleDomain
                portText = String(existing.port)
                edgePortText = String(existing.edgePort)
                username = existing.username
                herdrPath = existing.herdrPath
                osHint = existing.osHint
                spaceID = spaceStore.space(for: existing).id
                remoteUploadDir = existing.remoteUploadDir
                switch existing.authMethod {
                case .generatedKey(let keyID):
                    useKeyAuth = true
                    selectedKeyID = keyID
                case .password:
                    useKeyAuth = false
                    password = keyStore.loadPassword(for: existing.id) ?? ""
                }
            } else {
                if let key = try? keyStore.ensureDefaultKey() {
                    selectedKeyID = key.id
                }
                if spaceStore.selectedSpaceID != SpaceProfile.allSpaceID,
                   spaceStore.space(withID: spaceStore.selectedSpaceID) != nil {
                    spaceID = spaceStore.selectedSpaceID
                } else {
                    spaceID = spaceStore.spaces.first?.id ?? SpaceProfile.personalID
                }
            }
        }
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "CONNECTION // SSH")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(spacing: 0) {
                    teFieldRow(label: "NAME") {
                        TextField("DEV-MAC", text: $name)
                            .font(.body)
                            .foregroundStyle(TE.ink)
                    }
                    TEHairline().padding(.leading, 14)

                    teFieldRow(label: "HOST / IP") {
                        TextField("100.x.x.x", text: $host)
                            .font(TE.mono(14))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TEHairline().padding(.leading, 14)

                    teFieldRow(label: "LAN / WIREGUARD IP") {
                        TextField("192.168.1.x（可选，直连竞速优先）", text: $lanHost)
                            .font(TE.mono(13.5))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TEHairline().padding(.leading, 14)

                    teFieldRow(label: "MAGICDNS") {
                        TextField("host.tailxxx.ts.net（可选）", text: $tailscaleDomain)
                            .font(TE.mono(13))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TEHairline().padding(.leading, 14)

                    teFieldRow(label: "PORT") {
                        HStack {
                            TextField("22", text: $portText)
                                .font(TE.mono(14))
                                .foregroundStyle(TE.ink)
                                .keyboardType(.numberPad)
                            if osHint == .windowsWSL {
                                Button("WSL 3333") {
                                    TEHaptics.soft()
                                    portText = "3333"
                                }
                                .buttonStyle(TEKeycapButtonStyle(compact: true))
                                .transition(
                                    TEMotion.transition(
                                        .scale(scale: 0.9).combined(with: .opacity),
                                        reduceMotion: reduceMotion
                                    )
                                )
                            }
                        }
                        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: osHint == .windowsWSL)
                    }
                    TEHairline().padding(.leading, 14)

                    teFieldRow(label: "USER") {
                        TextField("dev", text: $username)
                            .font(TE.mono(14))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TEHairline().padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 8) {
                        TESilkscreenLabel(text: "SYSTEM OS")
                        HStack(spacing: 6) {
                            osSegment(.macOS, label: "MACOS")
                            osSegment(.linux, label: "LINUX")
                            osSegment(.windowsWSL, label: "WIN-WSL")
                        }
                    }
                    .padding(14)

                    TEHairline().padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 8) {
                        TESilkscreenLabel(text: "SPACE // 所属空间")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(spaceStore.spaces) { sp in
                                    let active = spaceID == sp.id
                                    Button {
                                        TEHaptics.soft()
                                        spaceID = sp.id
                                    } label: {
                                        HStack(spacing: 5) {
                                            TELEDDot(color: sp.accentToken.color, size: 5.5, glow: active)
                                            Text(sp.displayName.uppercased())
                                                .font(TE.silkscreen(9.5, weight: .bold))
                                                .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                                        }
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 8)
                                        .background(
                                            active ? TE.keycap : TE.well.opacity(0.6),
                                            in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                .strokeBorder(active ? sp.accentToken.color : TE.hairline, lineWidth: 0.75)
                                        )
                                    }
                                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.9))
                                }
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private var authSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "AUTH // CREDENTIALS")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 4) {
                        authSwitchButton(title: "ED25519 KEY", active: useKeyAuth) {
                            guard !useKeyAuth else { return }
                            TEHaptics.click()
                            TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) { useKeyAuth = true }
                        }
                        authSwitchButton(title: "PASSWORD", active: !useKeyAuth) {
                            guard useKeyAuth else { return }
                            TEHaptics.click()
                            TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) { useKeyAuth = false }
                        }
                    }
                    .padding(3)
                    .background(TE.well, in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous)
                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                    )

                    if useKeyAuth {
                        if keyStore.keys.isEmpty {
                            Button("GENERATE ED25519 KEY") {
                                TEHaptics.click()
                                if let created = try? keyStore.generateKey() {
                                    selectedKeyID = created.id
                                }
                            }
                            .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                        } else {
                            VStack(spacing: 6) {
                                ForEach(keyStore.keys) { key in
                                    let active = selectedKeyID == key.id
                                    Button {
                                        TEHaptics.soft()
                                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                            selectedKeyID = key.id
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 6, glow: active)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(key.label)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(TE.ink)
                                                Text(String(key.sha256Fingerprint.prefix(24)) + "…")
                                                    .font(TE.mono(10.5))
                                                    .foregroundStyle(TE.inkSecondary)
                                            }
                                            Spacer()
                                            if active {
                                                TESilkscreenLabel(text: "SELECTED", color: TE.orange)
                                                    .transition(.opacity)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .background(active ? TE.well : Color.clear, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                .strokeBorder(active ? TE.hairlineStrong : TE.hairline, lineWidth: 0.75)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.985, pressedOpacity: 0.9))
                                }
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            TESilkscreenLabel(text: "SSH PASSWORD (KEYCHAIN)")
                            SecureField("输入密码…", text: $password)
                                .font(TE.mono(14))
                                .foregroundStyle(TE.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(TE.well.opacity(0.7), in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                                )
                        }
                        .transition(.opacity)
                    }
                }
                .padding(14)
            }
        }
    }

    private var herdrSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "EDGE // HERDR // SFTP")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(spacing: 0) {
                    teFieldRow(label: "SONDE EDGE PORT（0 禁用）") {
                        TextField("7420", text: $edgePortText)
                            .font(TE.mono(14))
                            .foregroundStyle(TE.ink)
                            .keyboardType(.numberPad)
                    }
                    TEHairline().padding(.leading, 14)
                    teFieldRow(label: "HERDR BIN") {
                        TextField("留空自动探测", text: $herdrPath)
                            .font(TE.mono(13))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TEHairline().padding(.leading, 14)
                    teFieldRow(label: "UPLOAD DIR") {
                        TextField("/tmp/collie-uploads", text: $remoteUploadDir)
                            .font(TE.mono(13))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }
        }
    }

    private func tofuSection(existing: MachineProfile, sshFingerprint: String?, edgeFingerprint: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "TOFU // HOST FINGERPRINT")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 10) {
                    if let sshFingerprint {
                        VStack(alignment: .leading, spacing: 3) {
                            TESilkscreenLabel(text: "SSH HOST KEY")
                            Text(sshFingerprint)
                                .font(TE.mono(11))
                                .foregroundStyle(TE.inkSecondary)
                                .textSelection(.enabled)
                        }
                    }
                    if let edgeFingerprint {
                        VStack(alignment: .leading, spacing: 3) {
                            TESilkscreenLabel(text: "EDGE TLS CERT")
                            Text(edgeFingerprint)
                                .font(TE.mono(11))
                                .foregroundStyle(TE.inkSecondary)
                                .textSelection(.enabled)
                        }
                    }

                    Button("RESET HOST FINGERPRINT") {
                        TEHaptics.click()
                        KnownHostsStore.shared.reset(host: existing.host, port: existing.port)
                        KnownHostsStore.shared.resetEdgeFingerprint(for: existing.id)
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            resetFeedback = "已清除 SSH 与 Edge TLS 指纹，下次连接将重新记录"
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))

                    if let resetFeedback {
                        Text(resetFeedback)
                            .font(.caption)
                            .foregroundStyle(TE.orange)
                            .transition(
                                TEMotion.transition(
                                    .move(edge: .top).combined(with: .opacity),
                                    reduceMotion: reduceMotion
                                )
                            )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
    }

    private func teFieldRow<Field: View>(label: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            TESilkscreenLabel(text: label)
            field()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func osSegment(_ targetOS: MachineOSHint, label: String) -> some View {
        let active = osHint == targetOS
        return Button {
            guard !active else { return }
            TEHaptics.soft()
            TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                osHint = targetOS
            }
        } label: {
            HStack(spacing: 5) {
                TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                Text(label)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .fill(TE.keycap)
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )
                        .matchedGeometryEffect(id: "osSegmentPill", in: osSwitchNS)
                } else {
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .fill(TE.well.opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(TE.hairline, lineWidth: 0.75)
                        )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.9))
    }

    private func authSwitchButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                Text(title)
                    .font(TE.silkscreen(10, weight: .bold))
                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                        .fill(TE.keycap)
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )
                        .matchedGeometryEffect(id: "authSwitchPill", in: authSwitchNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.9))
    }

    private func saveProfile() {
        let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        let edgePort = Int(edgePortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? MachineProfile.defaultEdgePort
        let id = existing?.id ?? UUID()

        let auth: MachineAuthMethod
        if useKeyAuth {
            let keyID = selectedKeyID ?? (try? keyStore.ensureDefaultKey().id) ?? UUID()
            auth = .generatedKey(keyID: keyID)
        } else {
            auth = .password
            if !password.isEmpty {
                try? keyStore.savePassword(password, for: id)
            }
        }

        let profile = MachineProfile(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            lanHost: lanHost.trimmingCharacters(in: .whitespacesAndNewlines),
            tailscaleDomain: tailscaleDomain.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            edgePort: max(0, min(65535, edgePort)),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            authMethod: auth,
            herdrPath: herdrPath.trimmingCharacters(in: .whitespacesAndNewlines),
            osHint: osHint,
            remoteUploadDir: remoteUploadDir.trimmingCharacters(in: .whitespacesAndNewlines),
            spaceID: spaceID
        )
        machineStore.upsert(profile)
        onSaved?(profile)
        dismiss()
    }
}
