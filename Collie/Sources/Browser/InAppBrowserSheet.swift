import SwiftUI
import UIKit
import WebKit

struct BrowserLaunchRequest: Identifiable, Hashable {
    let id = UUID()
    let link: DetectedLink
    let machine: MachineProfile
}

struct InAppBrowserSheet: View {
    let request: BrowserLaunchRequest
    let connectionManager: SSHConnectionManager
    let onSendScreenshot: ((Data, String) -> Void)?
    let onSendConsoleReport: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var page = WebPage()
    @State private var addressText = ""
    @State private var activeTunnelLocalPort: Int?
    @State private var activeTunnelRemotePort: Int?
    @State private var setupError: String?
    @State private var isSettingUp = true
    @State private var toastMessage: String?
    @State private var isExporting = false
    @State private var captureFullPage = false
    @State private var showAddressEditor = false
    @State private var showActionsDrawer = false
    @State private var navigationTask: Task<Void, Never>?
    @State private var toastTask: Task<Void, Never>?
    @FocusState private var isAddressFocused: Bool

    private static let consoleHookScript = """
    if (!window.__collieConsoleHooked) {
        window.__collieConsoleHooked = true;
        window.__collieErrors = [];
        const pushEntry = (level, args) => {
            try {
                const msg = Array.from(args).map(a => typeof a === 'object' ? JSON.stringify(a) : String(a)).join(' ');
                window.__collieErrors.push(`[${level}] ${msg}`);
                if (window.__collieErrors.length > 40) window.__collieErrors.shift();
            } catch (_) {}
        };
        const origError = console.error;
        console.error = function(...args) { pushEntry('console.error', args); return origError.apply(this, args); };
        const origWarn = console.warn;
        console.warn = function(...args) { pushEntry('console.warn', args); return origWarn.apply(this, args); };
        window.addEventListener('error', (e) => pushEntry('window.error', [e.message, e.filename + ':' + e.lineno]));
        window.addEventListener('unhandledrejection', (e) => pushEntry('unhandledrejection', [e.reason]));
    }
    return {
        url: location.href,
        title: document.title,
        errors: window.__collieErrors || []
    };
    """

    /// Translates the live `page.url` (which may point at `127.0.0.1:<localTunnelPort>/subpath`)
    /// back into the remote Tailscale URL & host:port label so navigation updates the address bar, copy, Safari, and reports.
    private var currentTailscaleURL: URL {
        guard let live = page.url else { return request.link.tailscaleURL }
        if let localPort = activeTunnelLocalPort,
           let remotePort = activeTunnelRemotePort,
           live.host()?.lowercased() == "127.0.0.1",
           live.port == localPort,
           var comps = URLComponents(url: live, resolvingAgainstBaseURL: false) {
            let tsHost = request.machine.effectiveTailscaleHost
            comps.host = tsHost.isEmpty ? "127.0.0.1" : tsHost
            comps.port = remotePort
            return comps.url ?? live
        }
        return live
    }

    private var currentDisplayHostPort: String {
        guard let live = page.url else { return request.link.displayHostPort }
        if let localPort = activeTunnelLocalPort,
           let remotePort = activeTunnelRemotePort,
           live.host()?.lowercased() == "127.0.0.1",
           live.port == localPort {
            let path = live.path
            let suffix = (path.isEmpty || path == "/") ? "" : path
            return "127.0.0.1:\(remotePort)\(suffix)"
        }
        let host = live.host() ?? live.absoluteString
        let portStr = live.port.map { ":\($0)" } ?? ""
        let path = (live.path.isEmpty || live.path == "/") ? "" : live.path
        return "\(host)\(portStr)\(path)"
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isLoading: isSettingUp || page.isLoading, isSheet: true) {
                Button("DONE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                Button {
                    TEHaptics.soft()
                    addressText = currentTailscaleURL.absoluteString
                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                        showAddressEditor.toggle()
                        isAddressFocused = showAddressEditor
                    }
                } label: {
                    HStack(spacing: 6) {
                        if activeTunnelLocalPort != nil {
                            TELEDDot(color: TE.green, size: 6, glow: true)
                        } else if isSettingUp {
                            TEBreathingLED(color: TE.amber, size: 6)
                        }
                        Text(currentDisplayHostPort)
                            .font(TE.mono(11.5, weight: .medium))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: 205)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(TE.well, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                            .strokeBorder(showAddressEditor ? TE.orange.opacity(0.6) : TE.hairlineStrong, lineWidth: 0.75)
                    )
                }
                .buttonStyle(TETactileButtonStyle(pressedScale: 0.96))
            } trailing: {
                Button {
                    TEHaptics.soft()
                    TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                        showActionsDrawer.toggle()
                    }
                } label: {
                    Image(systemName: showActionsDrawer ? "xmark" : "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(showActionsDrawer ? TE.orange : TE.ink)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 32, height: 30)
                        .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                .strokeBorder(showActionsDrawer ? TE.orange.opacity(0.6) : TE.hairlineStrong, lineWidth: 0.75)
                        )
                }
                .buttonStyle(TETactileButtonStyle())
            }

            if showAddressEditor {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        TextField("http://127.0.0.1:3000 或 https://...", text: $addressText)
                            .font(TE.mono(12.5))
                            .foregroundStyle(TE.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .focused($isAddressFocused)
                            .onSubmit {
                                Task { await loadManualAddressAsync() }
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) { showAddressEditor = false }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                    .strokeBorder(TE.orange.opacity(0.65), lineWidth: 0.75)
                            )

                        Button("GO") {
                            TEHaptics.click()
                            Task { await loadManualAddressAsync() }
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) { showAddressEditor = false }
                        }
                        .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(TE.chassis)

                    TEHairline()
                }
                .transition(
                    TEMotion.transition(
                        .move(edge: .top).combined(with: .opacity),
                        reduceMotion: reduceMotion
                    )
                )
            }

            ZStack(alignment: .topTrailing) {
                ZStack(alignment: .top) {
                    TE.chassis.ignoresSafeArea()

                    if isSettingUp {
                        VStack {
                            Spacer()
                            TELoaderModule(
                                code: request.link.isLocalService ? "SSH // PORT FORWARD" : "WEB // CONNECTING",
                                title: currentDisplayHostPort,
                                detail: request.link.isLocalService
                                    ? "正在经 \(request.machine.name) 建立加密本地端口隧道…"
                                    : "正在加载页面…"
                            )
                            .padding(.horizontal, 20)
                            Spacer()
                        }
                    } else if let setupError {
                        VStack(spacing: 12) {
                            Spacer()
                            TEModuleCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    TESilkscreenLabel(text: "BROWSER // ERROR", color: TE.red)
                                    Text(setupError)
                                        .font(.footnote)
                                        .foregroundStyle(TE.inkSecondary)
                                    Button("RETRY") {
                                        TEHaptics.click()
                                        Task { await prepareAndLoad(url: request.link.rawURL, isLocal: request.link.isLocalService, remotePort: request.link.localPort) }
                                    }
                                    .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                            }
                            .padding(.horizontal, 20)
                            Spacer()
                        }
                    } else {
                        WebView(page)
                            .webViewBackForwardNavigationGestures(.enabled)
                            .webViewTextSelection(.enabled)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: isSettingUp)
                .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: setupError != nil)

                if showActionsDrawer {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .onTapGesture {
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) { showActionsDrawer = false }
                        }
                        .transition(.opacity)

                    TEFloatingMenuCard(
                        header: "BROWSER // ACTIONS",
                        actions: [
                            TEActionItem(title: "复制当前链接", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = currentTailscaleURL.absoluteString
                                showToast("COPIED URL")
                            },
                            TEActionItem(title: "在 Safari 中打开", systemImage: "safari", tint: TE.blue) {
                                openURL(currentTailscaleURL)
                            },
                            TEActionItem(
                                title: captureFullPage ? "截图模式：整页长图" : "截图模式：当前视口",
                                subtitle: "点击切换",
                                systemImage: captureFullPage ? "rectangle.portrait.arrowtriangle.2.outward" : "viewfinder",
                                tint: TE.orange
                            ) {
                                captureFullPage.toggle()
                                showToast(captureFullPage ? "SHOT // FULL PAGE" : "SHOT // VIEWPORT")
                            },
                            TEActionItem(title: "输入新地址", systemImage: "link") {
                                addressText = currentTailscaleURL.absoluteString
                                TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) {
                                    showAddressEditor = true
                                    isAddressFocused = true
                                }
                            },
                        ],
                        onDismiss: {
                            TEMotion.animate(TEMotion.surface, reduceMotion: reduceMotion) { showActionsDrawer = false }
                        }
                    )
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

            bottomHardwareBar
        }
        .background(TE.chassis.ignoresSafeArea())
        .task {
            await prepareAndLoad(
                url: request.link.rawURL,
                isLocal: request.link.isLocalService,
                remotePort: request.link.localPort
            )
        }
        .onDisappear {
            navigationTask?.cancel()
            navigationTask = nil
            toastTask?.cancel()
            toastTask = nil
            if let remotePort = activeTunnelRemotePort {
                let machine = request.machine
                let mgr = connectionManager
                Task { await mgr.closeLocalTunnel(to: remotePort, on: machine) }
            }
        }
    }

    private var bottomHardwareBar: some View {
        VStack(spacing: 0) {
            if let toastMessage {
                Text(toastMessage)
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .foregroundStyle(TE.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                            .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
                    .padding(.bottom, 8)
                    .transition(
                        TEMotion.transition(
                            .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .bottom)),
                            reduceMotion: reduceMotion
                        )
                    )
            }

            TEHairline()

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    navKey("chevron.backward", disabled: page.backForwardList.backList.isEmpty) {
                        if let back = page.backForwardList.backList.last {
                            _ = page.load(back)
                        }
                    }
                    navKey("chevron.forward", disabled: page.backForwardList.forwardList.isEmpty) {
                        if let fwd = page.backForwardList.forwardList.first {
                            _ = page.load(fwd)
                        }
                    }
                    navKey("arrow.clockwise", disabled: false) {
                        _ = page.reload()
                    }
                }

                Spacer()

                if onSendConsoleReport != nil {
                    Button {
                        TEHaptics.click()
                        Task { await captureConsoleAndSend() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "ant")
                                .font(.caption2)
                            Text("LOGS")
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                }

                if onSendScreenshot != nil {
                    Button {
                        TEHaptics.click()
                        Task { await captureScreenshotAndSend() }
                    } label: {
                        if isExporting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                                .frame(width: 48, height: 14)
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: "camera.viewfinder")
                                    .font(.caption2)
                                Text(captureFullPage ? "FULL" : "SHOT")
                            }
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                    .disabled(isExporting)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(TE.chassis)
        }
        .animation(TEMotion.resolve(TEMotion.surface, reduceMotion: reduceMotion), value: toastMessage)
    }

    private func navKey(_ systemName: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            TEHaptics.soft()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(disabled ? TE.inkMuted : TE.ink)
                .frame(width: 34, height: 32)
                .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                )
        }
        .buttonStyle(TETactileButtonStyle())
        .disabled(disabled)
        .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: disabled)
    }

    private func prepareAndLoad(url: URL, isLocal: Bool, remotePort: Int?) async {
        isSettingUp = true
        setupError = nil

        do {
            let targetURL: URL
            if isLocal, let remotePort {
                if let prevPort = activeTunnelRemotePort, prevPort != remotePort {
                    await connectionManager.closeLocalTunnel(to: prevPort, on: request.machine)
                }
                let localPort = try await connectionManager.ensureLocalTunnel(to: remotePort, on: request.machine)
                activeTunnelLocalPort = localPort
                activeTunnelRemotePort = remotePort
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                components?.host = "127.0.0.1"
                components?.port = localPort
                targetURL = components?.url ?? url
            } else {
                if let prevPort = activeTunnelRemotePort {
                    await connectionManager.closeLocalTunnel(to: prevPort, on: request.machine)
                    activeTunnelRemotePort = nil
                    activeTunnelLocalPort = nil
                }
                targetURL = LinkDetector.rewriteToTailscale(url: url, isLocal: false, machine: request.machine)
            }

            addressText = currentTailscaleURL.absoluteString
            isSettingUp = false
            _ = page.load(URLRequest(url: targetURL))

            navigationTask?.cancel()
            navigationTask = Task {
                do {
                    for try await event in page.navigations {
                        if Task.isCancelled { break }
                        // Hook as early as `.committed` so initial page scripts and hydration errors are captured,
                        // and re-ensure on `.finished`.
                        if event == .committed || event == .finished {
                            _ = try? await page.callJavaScript(Self.consoleHookScript)
                        }
                    }
                } catch {
                    // Navigation stream terminates on sheet dismiss.
                }
            }
        } catch {
            if SSHErrorFormatter.isCancellation(error) { return }
            setupError = SSHErrorFormatter.userMessage(for: error)
            isSettingUp = false
        }
    }

    private func loadManualAddressAsync() async {
        var raw = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if !raw.contains("://") {
            raw = "http://" + raw
        }
        guard let url = URL(string: raw), let host = url.host() else {
            showToast("INVALID URL")
            return
        }
        let isLocal = LinkDetector.isLocalHost(host)
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        await prepareAndLoad(url: url, isLocal: isLocal, remotePort: isLocal ? port : nil)
    }

    private func captureScreenshotAndSend() async {
        guard let onSendScreenshot else { return }
        isExporting = true
        defer { isExporting = false }

        do {
            let region: WebPage.ExportedContentConfiguration.Region
            if captureFullPage {
                region = .contents
            } else if let metrics = try? await page.callJavaScript(
                "return { w: window.innerWidth || 0, h: window.innerHeight || 0 };"
            ) as? [String: Any],
                      let w = (metrics["w"] as? NSNumber)?.doubleValue,
                      let h = (metrics["h"] as? NSNumber)?.doubleValue,
                      w > 0, h > 0
            {
                region = .rect(CGRect(x: 0, y: 0, width: w, height: h))
            } else {
                region = .contents
            }
            let pngData = try await page.exported(as: .image(region: region, snapshotWidth: 1024))
            let ts = Int(Date().timeIntervalSince1970)
            onSendScreenshot(pngData, "browser-\(ts).png")
            showToast("SENT TO AGENT // DONE")
        } catch {
            showToast("SHOT FAILED: \(error.localizedDescription)")
        }
    }

    private func captureConsoleAndSend() async {
        guard let onSendConsoleReport else { return }
        do {
            let result = try await page.callJavaScript(Self.consoleHookScript)
            var lines: [String] = ["[Sonde 内置浏览器页面报告]"]
            lines.append("URL: \(currentTailscaleURL.absoluteString)")
            if let dict = result as? [String: Any] {
                if let title = dict["title"] as? String, !title.isEmpty {
                    lines.append("Title: \(title)")
                }
                if let errors = dict["errors"] as? [String], !errors.isEmpty {
                    lines.append("Console / Runtime Errors:")
                    lines.append(contentsOf: errors)
                } else {
                    lines.append("Console Errors: (未捕获到页面错误)")
                }
            }
            onSendConsoleReport(lines.joined(separator: "\n"))
            showToast("SENT CONSOLE LOGS")
        } catch {
            showToast("LOG FAILED: \(error.localizedDescription)")
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled && toastMessage == message {
                toastMessage = nil
            }
        }
    }
}
