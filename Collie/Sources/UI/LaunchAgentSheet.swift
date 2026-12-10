import SwiftUI

struct LaunchAgentSheet: View {
    let context: AgentLaunchContext
    let machineStore: MachineStore
    let connectionManager: SSHConnectionManager
    let onLaunched: (TerminalSessionTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var placementSwitchNS

    @State private var selectedMachineID: UUID?
    @State private var directoryText: String = "~"
    @State private var createDirIfMissing = false
    @State private var selectedKind: HerdrAgentKind = RecentLaunchDirsStore.lastKind
    @State private var showMoreKinds = false
    @State private var optionsByKind: [HerdrAgentKind: AgentLaunchOptions] = [:]
    @State private var useNewWorkspace = false
    @State private var selectedWorkspaceID: String?
    @State private var customAgentName: String = ""

    @State private var showDirectoryBrowser = false
    @State private var isLaunching = false
    @State private var launchProgressText = "正在准备启动…"
    @State private var errorMessage: String?
    @State private var initialPromptText = ""
    @State private var preferNativeSession = true
    @State private var launchTask: Task<Void, Never>?

    private var supportsNativeForCurrentKind: Bool {
        selectedRuntime.supportsNativeProvider(selectedKind.rawValue)
    }

    private var hasHerdrOnSelectedMachine: Bool {
        selectedRuntime.connectionState == .connected(herdrAvailable: true) || selectedRuntime.snapshot != nil
    }

    private var effectiveUseNativeSession: Bool {
        if supportsNativeForCurrentKind {
            return hasHerdrOnSelectedMachine ? preferNativeSession : true
        }
        return false
    }

    private var selectedMachine: MachineProfile? {
        if let id = selectedMachineID {
            return machineStore.machines.first(where: { $0.id == id })
        }
        return machineStore.machines.first
    }

    private var selectedRuntime: MachineRuntimeState {
        guard let machine = selectedMachine else { return MachineRuntimeState() }
        return connectionManager.runtime(for: machine.id)
    }

    private var currentWorkspaces: [HerdrWorkspace] {
        selectedRuntime.snapshot?.workspaces ?? []
    }

    private var existingAgentNames: Set<String> {
        guard let agents = selectedRuntime.snapshot?.agents else { return [] }
        return Set(agents.compactMap(\.name))
    }

    private var currentOptionsBinding: Binding<AgentLaunchOptions> {
        Binding(
            get: { optionsByKind[selectedKind] ?? AgentLaunchOptions() },
            set: { optionsByKind[selectedKind] = $0 }
        )
    }

    private var currentOptions: AgentLaunchOptions {
        optionsByKind[selectedKind] ?? AgentLaunchOptions()
    }

    private var resolvedArgs: [String] {
        currentOptions.resolvedArguments(for: selectedKind)
    }

    private var generatedDefaultName: String {
        AgentLaunchNameGenerator.generateUnique(
            kind: selectedKind,
            directory: directoryText,
            existingNames: existingAgentNames
        )
    }

    private var trimmedCustomName: String {
        customAgentName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveAgentName: String {
        trimmedCustomName.isEmpty ? generatedDefaultName : trimmedCustomName
    }

    private var customNameValidationError: String? {
        guard !trimmedCustomName.isEmpty else { return nil }
        if !AgentLaunchNameGenerator.isValid(trimmedCustomName) {
            return "需以小写字母开头，仅含 a-z / 0-9 / _ / -（最多 32 字符）"
        }
        if existingAgentNames.contains(where: { $0.caseInsensitiveCompare(trimmedCustomName) == .orderedSame }) {
            return "该节点已有同名运行中的 Agent"
        }
        return nil
    }

    private var canLaunch: Bool {
        guard !isLaunching,
              selectedMachine != nil,
              !directoryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              customNameValidationError == nil else {
            return false
        }
        return true
    }

    private var quickDirectories: [String] {
        guard let machine = selectedMachine else { return ["~"] }
        let remoteHome = selectedRuntime.remoteHomeDir
        var seen = Set<String>()
        var result: [String] = []

        func appendUnique(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let display = AgentLaunchCommandBuilder.displayPath(trimmed, remoteHome: remoteHome)
            if seen.insert(display).inserted {
                result.append(display)
            }
        }

        appendUnique(context.preselectedDirectory)

        for recent in RecentLaunchDirsStore.recentDirs(for: machine.id) {
            appendUnique(recent)
        }

        if let snapshot = selectedRuntime.snapshot {
            for agent in snapshot.agents {
                appendUnique(agent.effectiveCwd)
            }
            for pane in snapshot.panes {
                appendUnique(pane.effectiveCwd)
            }
        }

        appendUnique("~")
        return Array(result.prefix(10))
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                TETopBar(isLoading: isLaunching, isSheet: true) {
                    Button("CANCEL") {
                        TEHaptics.soft()
                        dismiss()
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                    .disabled(isLaunching)
                } center: {
                    TESilkscreenLabel(text: "AGENT // LAUNCH", color: TE.ink)
                } trailing: {
                    Button(isLaunching ? "BOOT…" : "LAUNCH") {
                        TEHaptics.click()
                        launchNow()
                    }
                    .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                    .disabled(!canLaunch)
                    .opacity(canLaunch ? 1 : 0.45)
                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: canLaunch)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if let errorMessage {
                            errorBanner(errorMessage)
                                .transition(
                                    TEMotion.transition(
                                        .move(edge: .top).combined(with: .opacity),
                                        reduceMotion: reduceMotion
                                    )
                                )
                        }

                        machineSection
                        directorySection
                        agentKindSection
                        if supportsNativeForCurrentKind {
                            runtimeModeSection
                        }
                        initialPromptSection
                        if effectiveUseNativeSession {
                            nativeOptionsSection
                        } else {
                            parametersSection
                            placementSection
                            commandPreviewSection
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(TE.chassis.ignoresSafeArea())

            if isLaunching {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .transition(.opacity)

                TELoaderModule(
                    code: effectiveUseNativeSession ? "SONDE // NATIVE" : "HERDR // BOOT",
                    title: launchProgressText,
                    detail: "\(selectedMachine?.name ?? "") · \(selectedKind.displayCode) @ \(directoryText)",
                    accent: TE.orange
                )
                .padding(.horizontal, 24)
                .transition(
                    TEMotion.transition(
                        .scale(scale: 0.96).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            }
        }
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: isLaunching)
        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: errorMessage)
        .sheet(isPresented: $showDirectoryBrowser) {
            if let machine = selectedMachine {
                RemoteDirectoryPickerSheet(
                    machine: machine,
                    initialPath: directoryText,
                    remoteHome: selectedRuntime.remoteHomeDir,
                    quickPaths: quickDirectories,
                    connectionManager: connectionManager
                ) { picked in
                    directoryText = AgentLaunchCommandBuilder.displayPath(picked, remoteHome: selectedRuntime.remoteHomeDir)
                    syncPlacementToDirectory()
                }
                .presentationDragIndicator(.visible)
            }
        }
        .onAppear {
            bootstrapInitialState()
        }
        .onChange(of: selectedMachineID) { _, _ in
            applyMachineDefaults()
        }
        .onDisappear {
            launchTask?.cancel()
            launchTask = nil
        }
    }

    // MARK: - Optional Initial Prompt

    private var initialPromptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TESilkscreenLabel(text: "INITIAL PROMPT // 首条指令（可选）")
                Spacer()
                if !initialPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("启动后自动派发")
                        .font(TE.silkscreen(8.5, weight: .semibold))
                        .foregroundStyle(TE.orange)
                }
            }
            .padding(.horizontal, 2)

            TEModuleCard {
                TextField("例如：先排查登录接口超时根因并给出修复方案…", text: $initialPromptText, axis: .vertical)
                    .font(.subheadline)
                    .foregroundStyle(TE.ink)
                    .lineLimit(2...5)
                    .padding(12)
            }
        }
    }

    // MARK: - 01 Target Machine

    private var machineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TESilkscreenLabel(text: "01 // TARGET NODE")
                Spacer()
                if selectedMachine != nil {
                    HStack(spacing: 5) {
                        TELEDDot(color: machineLEDColor(selectedRuntime.connectionState), size: 5, glow: selectedRuntime.connectionState == .connected(herdrAvailable: true))
                        TESilkscreenLabel(
                            text: machineStatusBadge(selectedRuntime.connectionState),
                            color: machineLEDColor(selectedRuntime.connectionState)
                        )
                    }
                }
            }
            .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 10) {
                    if machineStore.machines.isEmpty {
                        Text("尚未配置任何机器，请先在 02 NODES 添加节点。")
                            .font(.footnote)
                            .foregroundStyle(TE.inkSecondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(machineStore.machines) { machine in
                                    let active = selectedMachine?.id == machine.id
                                    let rt = connectionManager.runtime(for: machine.id)
                                    Button {
                                        guard !active else { return }
                                        TEHaptics.soft()
                                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                            selectedMachineID = machine.id
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            TELEDDot(
                                                color: active ? TE.orange : machineLEDColor(rt.connectionState),
                                                size: 5.5,
                                                glow: active
                                            )
                                            Text(machine.name)
                                                .font(TE.mono(12, weight: active ? .semibold : .medium))
                                                .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                                        }
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 8)
                                        .background(
                                            active ? TE.keycap : TE.well.opacity(0.65),
                                            in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                .strokeBorder(active ? TE.orange.opacity(0.75) : TE.hairline, lineWidth: active ? 1 : 0.75)
                                        )
                                    }
                                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                                }
                            }
                        }

                        if case .connected(false) = selectedRuntime.connectionState {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(TE.amber)
                                Text("该节点当前未检测到运行中的 Herdr server，若远端未启动 herdr 则无法创建新 Agent。")
                                    .font(.caption)
                                    .foregroundStyle(TE.inkSecondary)
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
    }

    // MARK: - 02 Directory (CWD)

    private var directorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "02 // DIRECTORY (CWD)")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("~/workspace/project", text: $directoryText)
                                .font(TE.mono(13.5, weight: .medium))
                                .foregroundStyle(TE.ink)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(TE.well.opacity(0.65), in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                                )
                                .onChange(of: directoryText) { _, _ in
                                    syncPlacementToDirectory()
                                }

                            Button {
                                TEHaptics.click()
                                showDirectoryBrowser = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "folder")
                                        .font(.caption2.weight(.semibold))
                                    Text("BROWSE")
                                }
                            }
                            .buttonStyle(TEKeycapButtonStyle(compact: true))
                            .disabled(selectedMachine == nil)
                        }

                        if !quickDirectories.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(quickDirectories, id: \.self) { dir in
                                        let active = directoryText.trimmingCharacters(in: .whitespacesAndNewlines) == dir
                                        let shortLabel = AgentLaunchNameGenerator.directoryBasename(from: dir) ?? dir
                                        Button {
                                            TEHaptics.soft()
                                            TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                                directoryText = dir
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                TELEDDot(color: active ? TE.blue : TE.inkMuted.opacity(0.45), size: 4.5, glow: active)
                                                Text(shortLabel)
                                                    .font(TE.mono(11, weight: active ? .semibold : .regular))
                                                    .foregroundStyle(active ? TE.blue : TE.inkSecondary)
                                                    .lineLimit(1)
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5.5)
                                            .background(
                                                active ? TE.blueWash : TE.well.opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                    .strokeBorder(active ? TE.blue.opacity(0.45) : TE.hairline, lineWidth: 0.75)
                                            )
                                        }
                                        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)

                    TEHairline().padding(.leading, 14)

                    Button {
                        TEHaptics.soft()
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            createDirIfMissing.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            TELEDDot(color: createDirIfMissing ? TE.green : TE.inkMuted.opacity(0.45), size: 6, glow: createDirIfMissing)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("AUTO MKDIR")
                                    .font(TE.silkscreen(9.5, weight: .bold))
                                    .foregroundStyle(TE.ink)
                                Text("若远端目录不存在，启动前自动创建 (mkdir -p)")
                                    .font(.caption)
                                    .foregroundStyle(TE.inkSecondary)
                            }
                            Spacer()
                            togglePill(isOn: createDirIfMissing, activeColor: TE.green)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TERowButtonStyle())
                }
                .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            }
        }
    }

    // MARK: - 03 Agent Kind

    private var agentKindSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TESilkscreenLabel(text: "03 // AGENT CLI")
                Spacer()
                TESilkscreenLabel(text: selectedKind.displayTitle, color: kindAccent(selectedKind))
            }
            .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(HerdrAgentKind.primaryKinds) { kind in
                            kindButton(kind)
                        }
                    }

                    Button {
                        TEHaptics.soft()
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            showMoreKinds.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            TESilkscreenLabel(
                                text: showMoreKinds ? "HIDE OTHER CLIS" : "MORE HERDR CLIS (\(HerdrAgentKind.extendedKinds.count))",
                                color: !selectedKind.isPrimary ? TE.orange : TE.inkSecondary
                            )
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(TE.inkMuted)
                                .rotationEffect(.degrees(showMoreKinds ? 90 : 0))
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showMoreKinds || !selectedKind.isPrimary {
                        let columns = [GridItem(.adaptive(minimum: 84), spacing: 6)]
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(HerdrAgentKind.extendedKinds) { kind in
                                kindButton(kind, compact: true)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .padding(14)
            }
        }
    }

    private func kindButton(_ kind: HerdrAgentKind, compact: Bool = false) -> some View {
        let active = selectedKind == kind
        let accent = kindAccent(kind)
        return Button {
            guard selectedKind != kind else { return }
            TEHaptics.click()
            TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                selectedKind = kind
            }
        } label: {
            HStack(spacing: 5) {
                TELEDDot(color: active ? accent : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                Text(kind.displayCode)
                    .font(TE.silkscreen(compact ? 9 : 10, weight: .bold))
                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 8 : 10)
            .padding(.horizontal, 4)
            .background(
                active ? TE.keycap : TE.well.opacity(0.6),
                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(active ? accent.opacity(0.8) : TE.hairline, lineWidth: active ? 1 : 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.9))
    }

    // MARK: - 04 Native Session Options

    private var nativeOptionsSection: some View {
        let modeGroup = AgentLaunchCatalog.modeChoices(for: selectedKind)
        let skipOn = currentOptions.enabledToggleIDs.contains("skip-perms")
        let hasCustom = currentOptions.modeChoiceID != "default" || skipOn

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TESilkscreenLabel(text: "04 // SESSION OPTIONS")
                Spacer()
                if hasCustom {
                    Button("RESET") {
                        TEHaptics.soft()
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            var next = currentOptions
                            next.modeChoiceID = "default"
                            next.enabledToggleIDs.remove("skip-perms")
                            optionsByKind[selectedKind] = next
                        }
                    }
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(TE.orange)
                }
            }
            .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    if let modeGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: modeGroup.title)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(modeGroup.choices) { choice in
                                        let active = currentOptions.modeChoiceID == choice.id
                                        let activeColor: Color = choice.isDangerous ? TE.red : TE.orange
                                        Button {
                                            TEHaptics.soft()
                                            TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                                var next = currentOptions
                                                next.modeChoiceID = choice.id
                                                optionsByKind[selectedKind] = next
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                TELEDDot(color: active ? activeColor : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                                                Text(choice.label)
                                                    .font(TE.silkscreen(9.5, weight: .bold))
                                                    .foregroundStyle(active ? (choice.isDangerous ? TE.red : TE.ink) : TE.inkSecondary)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(
                                                active ? TE.keycap : TE.well.opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                    .strokeBorder(active ? activeColor.opacity(0.75) : TE.hairline, lineWidth: active ? 1 : 0.75)
                                            )
                                        }
                                        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                                    }
                                }
                            }
                        }
                        .padding(14)
                        TEHairline().padding(.leading, 14)
                    }

                    Button {
                        TEHaptics.soft()
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            var next = currentOptions
                            if skipOn {
                                next.enabledToggleIDs.remove("skip-perms")
                            } else {
                                next.enabledToggleIDs.insert("skip-perms")
                            }
                            optionsByKind[selectedKind] = next
                        }
                    } label: {
                        HStack(spacing: 10) {
                            TELEDDot(color: skipOn ? TE.red : TE.inkMuted.opacity(0.45), size: 6, glow: skipOn)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("SKIP PERMS")
                                    .font(TE.silkscreen(9.5, weight: .bold))
                                    .foregroundStyle(skipOn ? TE.red : TE.ink)
                                Text("自动批准本会话所有工具权限（等效 --dangerously-skip-permissions）")
                                    .font(.caption)
                                    .foregroundStyle(TE.inkSecondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            togglePill(isOn: skipOn, activeColor: TE.red)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TERowButtonStyle())
                }
                .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            }
        }
    }

    // MARK: - 04 Launch Parameters

    private var parametersSection: some View {
        let modeGroup = AgentLaunchCatalog.modeChoices(for: selectedKind)
        let effortGroup = AgentLaunchCatalog.effortChoices(for: selectedKind)
        let toggles = AgentLaunchCatalog.toggles(for: selectedKind)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TESilkscreenLabel(text: "04 // LAUNCH PARAMETERS")
                Spacer()
                if !resolvedArgs.isEmpty {
                    Button("RESET") {
                        TEHaptics.soft()
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                            optionsByKind[selectedKind] = AgentLaunchOptions()
                        }
                    }
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(TE.orange)
                }
            }
            .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    if let modeGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: modeGroup.title)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(modeGroup.choices) { choice in
                                        let active = currentOptions.modeChoiceID == choice.id
                                        let activeColor: Color = choice.isDangerous ? TE.red : TE.orange
                                        Button {
                                            TEHaptics.soft()
                                            TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                                var next = currentOptions
                                                next.modeChoiceID = choice.id
                                                optionsByKind[selectedKind] = next
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                TELEDDot(color: active ? activeColor : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                                                Text(choice.label)
                                                    .font(TE.silkscreen(9.5, weight: .bold))
                                                    .foregroundStyle(active ? (choice.isDangerous ? TE.red : TE.ink) : TE.inkSecondary)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(
                                                active ? TE.keycap : TE.well.opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                    .strokeBorder(active ? activeColor.opacity(0.75) : TE.hairline, lineWidth: active ? 1 : 0.75)
                                            )
                                        }
                                        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                                    }
                                }
                            }
                        }
                        .padding(14)
                        TEHairline().padding(.leading, 14)
                    }

                    if let effortGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: effortGroup.title)
                            HStack(spacing: 5) {
                                ForEach(effortGroup.choices) { choice in
                                    let active = currentOptions.effortChoiceID == choice.id
                                    Button {
                                        TEHaptics.soft()
                                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                            var next = currentOptions
                                            next.effortChoiceID = choice.id
                                            optionsByKind[selectedKind] = next
                                        }
                                    } label: {
                                        Text(choice.label)
                                            .font(TE.silkscreen(9, weight: .bold))
                                            .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 7.5)
                                            .background(
                                                active ? TE.keycap : TE.well.opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                    .strokeBorder(active ? TE.blue.opacity(0.75) : TE.hairline, lineWidth: active ? 1 : 0.75)
                                            )
                                    }
                                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                                }
                            }
                        }
                        .padding(14)
                        TEHairline().padding(.leading, 14)
                    }

                    if selectedKind.supportsModelFlag {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                TESilkscreenLabel(text: "MODEL")
                                Spacer()
                                if !selectedKind.modelSuggestions.isEmpty {
                                    HStack(spacing: 5) {
                                        ForEach(selectedKind.modelSuggestions, id: \.self) { suggestion in
                                            let active = currentOptions.model.trimmingCharacters(in: .whitespacesAndNewlines) == suggestion
                                            Button(suggestion) {
                                                TEHaptics.soft()
                                                TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                                    var next = currentOptions
                                                    next.model = active ? "" : suggestion
                                                    optionsByKind[selectedKind] = next
                                                }
                                            }
                                            .font(TE.mono(10.5, weight: active ? .semibold : .regular))
                                            .foregroundStyle(active ? TE.orange : TE.inkSecondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(
                                                active ? TE.orangeWash : TE.well.opacity(0.7),
                                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            )
                                            .buttonStyle(TETactileButtonStyle(pressedScale: 0.95))
                                        }
                                    }
                                }
                            }

                            TextField(selectedKind.modelPlaceholder, text: currentOptionsBinding.model)
                                .font(TE.mono(13))
                                .foregroundStyle(TE.ink)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        TEHairline().padding(.leading, 14)
                    }

                    if !toggles.isEmpty {
                        ForEach(Array(toggles.enumerated()), id: \.element.id) { idx, toggle in
                            let isOn = currentOptions.enabledToggleIDs.contains(toggle.id)
                            let activeColor = toggle.isDangerous ? TE.red : TE.orange
                            Button {
                                TEHaptics.soft()
                                TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                    var next = currentOptions
                                    if isOn {
                                        next.enabledToggleIDs.remove(toggle.id)
                                    } else {
                                        next.enabledToggleIDs.insert(toggle.id)
                                    }
                                    optionsByKind[selectedKind] = next
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    TELEDDot(color: isOn ? activeColor : TE.inkMuted.opacity(0.45), size: 6, glow: isOn)
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(toggle.label)
                                            .font(TE.silkscreen(9.5, weight: .bold))
                                            .foregroundStyle(isOn && toggle.isDangerous ? TE.red : TE.ink)
                                        Text(toggle.detail)
                                            .font(.caption)
                                            .foregroundStyle(TE.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    togglePill(isOn: isOn, activeColor: activeColor)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10.5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(TERowButtonStyle())

                            if idx < toggles.count - 1 {
                                TEHairline().padding(.leading, 30)
                            }
                        }
                        TEHairline().padding(.leading, 14)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        TESilkscreenLabel(text: "EXTRA ARGS (RAW CLI FLAGS)")
                        TextField("例如 --add-dir ../shared --verbose", text: currentOptionsBinding.extraArgsText)
                            .font(TE.mono(13))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
                .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            }
        }
    }

    // MARK: - 05 Placement & Name

    private var placementSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "05 // WORKSPACE & IDENTITY")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 4) {
                            placementSwitchButton(title: "NEW TAB", active: !useNewWorkspace, enabled: !currentWorkspaces.isEmpty) {
                                guard useNewWorkspace, !currentWorkspaces.isEmpty else { return }
                                TEHaptics.click()
                                TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                                    useNewWorkspace = false
                                    if selectedWorkspaceID == nil {
                                        selectedWorkspaceID = currentWorkspaces.first?.workspaceId
                                    }
                                }
                            }
                            placementSwitchButton(title: "NEW WORKSPACE", active: useNewWorkspace, enabled: true) {
                                guard !useNewWorkspace else { return }
                                TEHaptics.click()
                                TEMotion.animate(TEMotion.switchPill, reduceMotion: reduceMotion) {
                                    useNewWorkspace = true
                                }
                            }
                        }
                        .padding(3)
                        .background(TE.well, in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous)
                                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                        )

                        if !useNewWorkspace && !currentWorkspaces.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(currentWorkspaces) { ws in
                                        let active = (selectedWorkspaceID ?? currentWorkspaces.first?.workspaceId) == ws.workspaceId
                                        Button {
                                            TEHaptics.soft()
                                            TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                                selectedWorkspaceID = ws.workspaceId
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                                                Text(ws.label)
                                                    .font(TE.mono(11.5, weight: active ? .semibold : .regular))
                                                    .foregroundStyle(active ? TE.ink : TE.inkSecondary)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6.5)
                                            .background(
                                                active ? TE.keycap : TE.well.opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                                    .strokeBorder(active ? TE.hairlineStrong : TE.hairline, lineWidth: 0.75)
                                            )
                                        }
                                        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)

                    TEHairline().padding(.leading, 14)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            TESilkscreenLabel(text: "AGENT NAME (OPTIONAL)")
                            Spacer()
                            TESilkscreenLabel(text: effectiveAgentName, color: customNameValidationError == nil ? TE.inkSecondary : TE.red)
                        }
                        TextField("留空自动命名：\(generatedDefaultName)", text: $customAgentName)
                            .font(TE.mono(13))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if let validationError = customNameValidationError {
                            Text(validationError)
                                .font(.caption2)
                                .foregroundStyle(TE.red)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
                .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            }
        }
    }

    // MARK: - OLED Command Preview

    private var commandPreviewSection: some View {
        let previewCmd = AgentLaunchCommandBuilder.previewCommandLine(kind: selectedKind, args: resolvedArgs)
        return VStack(alignment: .leading, spacing: 6) {
            TESilkscreenLabel(text: "COMMAND // OLED PREVIEW")
                .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    TELEDDot(color: TE.green, size: 5, glow: true)
                    Text(directoryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "~" : directoryText)
                        .font(TE.mono(10.5, weight: .medium))
                        .foregroundStyle(Color(white: 0.62))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(useNewWorkspace ? "NEW WS" : "NEW TAB")
                        .font(TE.silkscreen(8.5, weight: .bold))
                        .foregroundStyle(TE.orange)
                }

                Text("$ \(previewCmd)")
                    .font(TE.mono(12, weight: .medium))
                    .foregroundStyle(Color(white: 0.93))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(red: 0.082, green: 0.082, blue: 0.075), in: RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
            )
        }
    }

    // MARK: - Helpers

    private func errorBanner(_ message: String) -> some View {
        TEModuleCard {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(TE.red)
                    .frame(width: 4)
                VStack(alignment: .leading, spacing: 4) {
                    TESilkscreenLabel(text: "LAUNCH // ERROR", color: TE.red)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(TE.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                Spacer(minLength: 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
    }

    private func togglePill(isOn: Bool, activeColor: Color) -> some View {
        Text(isOn ? "ON" : "OFF")
            .font(TE.silkscreen(9, weight: .bold))
            .foregroundStyle(isOn ? .white : TE.inkMuted)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                isOn ? activeColor : TE.well,
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
    }

    private func placementSwitchButton(title: String, active: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                TELEDDot(color: active ? TE.orange : TE.inkMuted.opacity(0.4), size: 5, glow: active)
                Text(title)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(active ? TE.ink : (enabled ? TE.inkSecondary : TE.inkMuted))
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
                        .matchedGeometryEffect(id: "placementSwitchPill", in: placementSwitchNS)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .buttonStyle(TETactileButtonStyle(pressedScale: 0.96, pressedOpacity: 0.9))
    }

    private func kindAccent(_ kind: HerdrAgentKind) -> Color {
        switch kind {
        case .agy: TE.blue
        case .claude: TE.orange
        case .codex: TE.green
        case .gemini: TE.amber
        default: TE.inkSecondary
        }
    }

    private func machineLEDColor(_ state: MachineConnectionState) -> Color {
        switch state {
        case .connected(true): TE.green
        case .connected(false): TE.amber
        case .connecting: TE.amber
        case .failed: TE.red
        case .disconnected: TE.inkMuted
        }
    }

    private func machineStatusBadge(_ state: MachineConnectionState) -> String {
        switch state {
        case .connected(true): "HERDR OK"
        case .connected(false): "SSH ONLY"
        case .connecting: "SYNC…"
        case .failed: "ERROR"
        case .disconnected: "OFFLINE"
        }
    }

    private var runtimeModeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "RUNTIME // PROTOCOL")
            TEModuleCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button {
                            TEHaptics.soft()
                            preferNativeSession = true
                        } label: {
                            HStack(spacing: 5) {
                                TELEDDot(color: effectiveUseNativeSession ? TE.orange : TE.inkMuted, size: 5, glow: effectiveUseNativeSession)
                                Text("SONDE NATIVE")
                                    .font(TE.silkscreen(9, weight: .bold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TEKeycapButtonStyle(accent: effectiveUseNativeSession, compact: true))

                        if hasHerdrOnSelectedMachine {
                            Button {
                                TEHaptics.soft()
                                preferNativeSession = false
                            } label: {
                                HStack(spacing: 5) {
                                    TELEDDot(color: !effectiveUseNativeSession ? TE.orange : TE.inkMuted, size: 5, glow: !effectiveUseNativeSession)
                                    Text("HERDR PANE")
                                        .font(TE.silkscreen(9, weight: .bold))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(TEKeycapButtonStyle(accent: !effectiveUseNativeSession, compact: true))
                        }
                    }

                    Text(
                        effectiveUseNativeSession
                            ? "直连 sonded v2 原生结构化协议（无 TUI 抓屏、原生 Diff 与 Allow/Deny 审批，不依赖 Herdr）。"
                            : "在 Herdr 中打开传统终端 Pane，可切换 READ/TERM 模式。"
                    )
                    .font(.caption)
                    .foregroundStyle(TE.inkSecondary)
                }
                .padding(12)
            }
        }
    }

    private func bootstrapInitialState() {
        if let preID = context.preselectedMachineID,
           machineStore.machines.contains(where: { $0.id == preID }) {
            selectedMachineID = preID
        } else if let nativeOnline = machineStore.machines.first(where: {
            connectionManager.runtime(for: $0.id).hasNativeSessions
        }) {
            selectedMachineID = nativeOnline.id
        } else if let herdrOnline = machineStore.machines.first(where: {
            connectionManager.runtime(for: $0.id).connectionState == .connected(herdrAvailable: true)
        }) {
            selectedMachineID = herdrOnline.id
        } else if let withSnap = machineStore.machines.first(where: {
            connectionManager.runtime(for: $0.id).snapshot != nil
        }) {
            selectedMachineID = withSnap.id
        } else {
            selectedMachineID = machineStore.machines.first?.id
        }

        applyMachineDefaults(initialContext: context)
    }

    private func applyMachineDefaults(initialContext: AgentLaunchContext? = nil) {
        let rt = selectedRuntime
        if let preDir = initialContext?.preselectedDirectory, !preDir.isEmpty {
            directoryText = AgentLaunchCommandBuilder.displayPath(preDir, remoteHome: rt.remoteHomeDir)
        } else if let firstQuick = quickDirectories.first {
            directoryText = firstQuick
        } else {
            directoryText = "~"
        }

        let workspaces = rt.snapshot?.workspaces ?? []
        if let preWS = initialContext?.preselectedWorkspaceID,
           workspaces.contains(where: { $0.workspaceId == preWS }) {
            useNewWorkspace = false
            selectedWorkspaceID = preWS
        } else if workspaces.isEmpty {
            useNewWorkspace = true
            selectedWorkspaceID = nil
        } else {
            useNewWorkspace = false
            selectedWorkspaceID = rt.snapshot?.focusedWorkspaceId ?? workspaces.first?.workspaceId
            syncPlacementToDirectory()
        }
    }

    private func syncPlacementToDirectory() {
        guard !useNewWorkspace,
              let snapshot = selectedRuntime.snapshot,
              !snapshot.workspaces.isEmpty else { return }
        let normalizedInput = directoryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedInput.isEmpty else { return }
        if let matchingPane = snapshot.panes.first(where: { pane in
            guard let cwd = pane.effectiveCwd else { return false }
            let disp = AgentLaunchCommandBuilder.displayPath(cwd, remoteHome: selectedRuntime.remoteHomeDir)
            return disp == normalizedInput || cwd == normalizedInput
        }) {
            selectedWorkspaceID = matchingPane.workspaceId
        }
    }

    private func launchNow() {
        guard let machine = selectedMachine, canLaunch else { return }
        errorMessage = nil
        isLaunching = true

        let trimmedDir = directoryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = initialPromptText.trimmingCharacters(in: .whitespacesAndNewlines)

        if effectiveUseNativeSession {
            let selectedMode: String? = currentOptions.modeChoiceID == "default" ? nil : currentOptions.modeChoiceID
            let selectedModel = currentOptions.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let skipPerms = currentOptions.enabledToggleIDs.contains("skip-perms")
            launchProgressText = "正在创建原生 \(selectedKind.displayCode) 会话…"
            launchTask?.cancel()
            launchTask = Task {
                do {
                    let detail = try await connectionManager.createV2Session(
                        provider: selectedKind.rawValue,
                        cwd: trimmedDir,
                        model: selectedModel.isEmpty ? nil : selectedModel,
                        mode: selectedMode,
                        skipPermissions: skipPerms,
                        initialPrompt: trimmedPrompt.isEmpty ? nil : trimmedPrompt,
                        on: machine
                    )
                    guard !Task.isCancelled else { return }
                    RecentLaunchDirsStore.record(trimmedDir, for: machine.id)
                    RecentLaunchDirsStore.lastKind = selectedKind
                    isLaunching = false
                    TEHaptics.click()
                    dismiss()
                    onLaunched(.edgeSession(machine: machine, session: detail.summary))
                } catch {
                    isLaunching = false
                    if !SSHErrorFormatter.isCancellation(error) {
                        errorMessage = SSHErrorFormatter.userMessage(for: error)
                    }
                }
            }
            return
        }

        launchProgressText = "正在校验远端目录…"

        let placement: AgentLaunchPlacement
        if useNewWorkspace || currentWorkspaces.isEmpty {
            placement = .newWorkspace
        } else {
            let ws = currentWorkspaces.first(where: { $0.workspaceId == selectedWorkspaceID }) ?? currentWorkspaces[0]
            placement = .newTab(workspaceId: ws.workspaceId, workspaceLabel: ws.label)
        }

        let request = AgentLaunchRequest(
            machine: machine,
            kind: selectedKind,
            directory: trimmedDir,
            createDirectoryIfMissing: createDirIfMissing,
            placement: placement,
            agentName: effectiveAgentName,
            args: resolvedArgs,
            initialPrompt: trimmedPrompt.isEmpty ? nil : trimmedPrompt
        )

        launchTask?.cancel()
        launchTask = Task {
            do {
                let outcome = try await connectionManager.launchAgent(request: request) { status in
                    launchProgressText = status
                }
                guard !Task.isCancelled else { return }
                isLaunching = false
                TEHaptics.click()
                dismiss()
                onLaunched(outcome.target)
            } catch {
                isLaunching = false
                if !SSHErrorFormatter.isCancellation(error) {
                    errorMessage = SSHErrorFormatter.userMessage(for: error)
                }
            }
        }
    }
}

// MARK: - Remote Directory Picker Sheet

struct RemoteDirectoryPickerSheet: View {
    let machine: MachineProfile
    let initialPath: String
    let remoteHome: String?
    let quickPaths: [String]
    let connectionManager: SSHConnectionManager
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentPath: String = "~"
    @State private var subdirectories: [String] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var loadTask: Task<Void, Never>?
    @State private var requestNonce = 0

    private var displayCurrentPath: String {
        AgentLaunchCommandBuilder.displayPath(currentPath, remoteHome: remoteHome)
    }

    private var parentPath: String? {
        guard currentPath != "/" && !currentPath.isEmpty else { return nil }
        let trimmed = currentPath.hasSuffix("/") && currentPath.count > 1
            ? String(currentPath.dropLast())
            : currentPath
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        if slash == trimmed.startIndex { return "/" }
        return String(trimmed[..<slash])
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isLoading: isLoading, isSheet: true) {
                Button("CANCEL") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: "REMOTE // DIRS", color: TE.ink)
            } trailing: {
                Button("SELECT") {
                    TEHaptics.click()
                    onSelect(currentPath)
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                .disabled(isLoading)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        guard let parent = parentPath else { return }
                        TEHaptics.soft()
                        loadDirectory(parent)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.turn.left.up")
                                .font(.caption2.weight(.bold))
                            Text("UP")
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                    .disabled(parentPath == nil || isLoading)
                    .opacity(parentPath == nil ? 0.45 : 1)

                    Text(displayCurrentPath)
                        .font(TE.mono(12.5, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(TE.hairline, lineWidth: 0.75)
                        )
                }

                if !quickPaths.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(quickPaths, id: \.self) { path in
                                let label = AgentLaunchNameGenerator.directoryBasename(from: path) ?? path
                                Button(label) {
                                    TEHaptics.soft()
                                    loadDirectory(path)
                                }
                                .buttonStyle(TEKeycapButtonStyle(compact: true))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            TEHairline()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let errorMessage {
                        TEModuleCard {
                            VStack(alignment: .leading, spacing: 8) {
                                TESilkscreenLabel(text: "DIR // ERROR", color: TE.red)
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(TE.inkSecondary)
                                Button("GO TO HOME (~)") {
                                    TEHaptics.click()
                                    loadDirectory("~")
                                }
                                .buttonStyle(TEKeycapButtonStyle(compact: true))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                        }
                    } else if isLoading && subdirectories.isEmpty {
                        TELoaderModule(code: "SSH // LS", title: "读取远端目录…", detail: displayCurrentPath, accent: TE.blue)
                    } else if subdirectories.isEmpty {
                        TEModuleCard {
                            VStack(alignment: .leading, spacing: 6) {
                                TESilkscreenLabel(text: "DIR // LEAF")
                                Text("当前目录没有子文件夹，可直接点击右上角 SELECT 使用此目录。")
                                    .font(.footnote)
                                    .foregroundStyle(TE.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                        }
                    } else {
                        TEModuleCard {
                            VStack(spacing: 0) {
                                ForEach(Array(subdirectories.enumerated()), id: \.element) { idx, name in
                                    let childPath = currentPath == "/" ? "/\(name)" : "\(currentPath)/\(name)"
                                    HStack(spacing: 10) {
                                        Button {
                                            TEHaptics.soft()
                                            loadDirectory(childPath)
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: "folder.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(TE.blue)
                                                Text(name)
                                                    .font(TE.mono(13.5, weight: .medium))
                                                    .foregroundStyle(TE.ink)
                                                    .lineLimit(1)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(TE.inkMuted)
                                            }
                                            .padding(.vertical, 12)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(TERowButtonStyle())

                                        Button("USE") {
                                            TEHaptics.click()
                                            onSelect(childPath)
                                            dismiss()
                                        }
                                        .buttonStyle(TEKeycapButtonStyle(compact: true))
                                    }
                                    .padding(.horizontal, 14)

                                    if idx < subdirectories.count - 1 {
                                        TEHairline().padding(.leading, 38)
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .onAppear {
            loadDirectory(initialPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "~" : initialPath)
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    private func loadDirectory(_ path: String) {
        loadTask?.cancel()
        requestNonce &+= 1
        let nonce = requestNonce
        isLoading = true
        errorMessage = nil
        loadTask = Task {
            do {
                let listing = try await connectionManager.listRemoteDirectories(at: path, on: machine)
                guard !Task.isCancelled, nonce == requestNonce else { return }
                currentPath = listing.resolvedPath
                subdirectories = listing.subdirectories
                isLoading = false
            } catch {
                guard !Task.isCancelled, nonce == requestNonce else { return }
                if !SSHErrorFormatter.isCancellation(error) {
                    errorMessage = SSHErrorFormatter.userMessage(for: error)
                }
                isLoading = false
            }
        }
    }
}
