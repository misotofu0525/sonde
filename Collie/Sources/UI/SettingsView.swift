import SwiftUI
import UIKit

struct SettingsView: View {
    let keyStore: SSHKeyStore
    var isPresentedAsSheet: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("collie.compressUploads") private var compressUploads = true
    @AppStorage(SessionContentCache.persistDefaultsKey) private var persistSessions = true
    @AppStorage(NotificationManager.enabledDefaultsKey) private var notificationsEnabled = false
    @State private var cacheUsage = CollieCaches.Usage()
    @State private var isClearingCache = false
    @State private var copiedHint: String?
    @State private var copiedButtonToken: String?
    @State private var keyError: String?
    @State private var actionKey: StoredSSHKey?
    @State private var showSnippetsManager = false

    private var appVersionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                keychainSection
                alertsAndSnippetsSection
                mediaSection
                cacheSection
                systemSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 92)
        }
        .background(TE.chassis.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            TETopBar(isSheet: isPresentedAsSheet) {
                HStack(spacing: 7) {
                    TELEDDot(color: TE.inkSecondary, size: 6)
                    Text("SETUP")
                        .font(TE.silkscreen(13.5, weight: .bold))
                        .tracking(2.2)
                        .foregroundStyle(TE.ink)
                }
            } center: {
                if isPresentedAsSheet {
                    TESilkscreenLabel(text: "SONDE-01")
                }
            } trailing: {
                if isPresentedAsSheet {
                    Button("DONE") {
                        TEHaptics.soft()
                        dismiss()
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                } else {
                    TESilkscreenLabel(text: "SONDE-01")
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $actionKey) { key in
            TEActionDrawerSheet(
                code: "KEYCHAIN",
                title: key.label.uppercased(),
                actions: [
                    TEActionItem(title: "复制公钥", subtitle: "authorized_keys 单行公钥", systemImage: "doc.on.doc", tint: TE.ink) {
                        UIPasteboard.general.string = key.publicKeyAuthorizedLine
                        showCopied("COPIED PUBLIC KEY")
                    },
                    TEActionItem(title: "复制一键安装命令", subtitle: "自动写入远端 ~/.ssh/authorized_keys", systemImage: "terminal", tint: TE.blue) {
                        UIPasteboard.general.string = key.authorizedKeysInstallCommand
                        showCopied("COPIED INSTALL CMD")
                    },
                    TEActionItem(title: "删除此密钥", subtitle: "从本机 Keychain 移除", systemImage: "trash", isDestructive: true) {
                        keyStore.deleteKey(id: key.id)
                    },
                ]
            )
            .presentationDetents([.height(320)])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSnippetsManager) {
            PromptSnippetsSheet(cliCode: nil, store: PromptSnippetStore.shared) { text, _ in
                UIPasteboard.general.string = text
                showCopied("COPIED SNIPPET")
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var alertsAndSnippetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "ALERTS & WORKFLOW")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(spacing: 0) {
                    Toggle(isOn: $notificationsEnabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Agent 阻塞 / 完工通知")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TE.ink)
                            Text("状态变为 ATTN 或 DONE 时提醒，支持通知栏一键批准")
                                .font(.caption)
                                .foregroundStyle(TE.inkSecondary)
                        }
                    }
                    .tint(TE.orange)
                    .padding(14)
                    .onChange(of: notificationsEnabled) { _, enabled in
                        NotificationManager.shared.isEnabled = enabled
                    }

                    TEHairline().padding(.leading, 14)

                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("常用指令模板（Snippets）")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TE.ink)
                            Text("已配置 \(PromptSnippetStore.shared.snippets.count) 条快捷指令，会话内 + 栏一键调用")
                                .font(.caption)
                                .foregroundStyle(TE.inkSecondary)
                        }
                        Spacer(minLength: 8)
                        Button("MANAGE") {
                            TEHaptics.soft()
                            showSnippetsManager = true
                        }
                        .buttonStyle(TEKeycapButtonStyle(compact: true))
                    }
                    .padding(14)

                    TEHairline().padding(.leading, 14)

                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("外部深链（Bark / ntfy）")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TE.ink)
                            Text("sonde://session?machine=m4&pane=p1")
                                .font(TE.mono(10.5))
                                .foregroundStyle(TE.inkMuted)
                        }
                        Spacer(minLength: 8)
                        Button("COPY") {
                            TEHaptics.click()
                            UIPasteboard.general.string = "sonde://session?machine=m4&pane=p1"
                            showCopied("COPIED DEEP LINK")
                        }
                        .buttonStyle(TEKeycapButtonStyle(compact: true))
                    }
                    .padding(14)
                }
            }
        }
    }

    private var keychainSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TESilkscreenLabel(text: "KEYCHAIN // ED25519")
                Spacer()
                Text(String(format: "%02d KEYS", keyStore.keys.count))
                    .font(TE.silkscreen(10, weight: .semibold))
                    .tracking(1.1)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(TE.inkSecondary)
            }
            .padding(.horizontal, 2)

            if keyStore.keys.isEmpty {
                TEModuleCard {
                    VStack(alignment: .leading, spacing: 10) {
                        TESilkscreenLabel(text: "KEY // NONE")
                        Text("尚未生成 SSH 密钥")
                            .font(.headline)
                            .foregroundStyle(TE.ink)
                        Text("私钥仅保存在本机 Keychain，不会离开设备。把公钥写入各台机器的 ~/.ssh/authorized_keys 即可免密直连。")
                            .font(.footnote)
                            .foregroundStyle(TE.inkSecondary)
                            .lineSpacing(3)
                        Button("GENERATE ED25519") {
                            TEHaptics.click()
                            generateKey()
                        }
                        .buttonStyle(TEKeycapButtonStyle(accent: true))
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            } else {
                ForEach(Array(keyStore.keys.enumerated()), id: \.element.id) { idx, key in
                    TEModuleCard {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 8) {
                                TELEDDot(color: TE.green, size: 6, glow: true)
                                TESilkscreenLabel(text: String(format: "KEY %02d // ED25519", idx + 1))
                                Spacer()
                                Button {
                                    TEHaptics.soft()
                                    actionKey = key
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(TE.inkSecondary)
                                        .frame(width: 28, height: 22)
                                }
                                .buttonStyle(TETactileButtonStyle())
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(TE.well.opacity(0.6))

                            TEHairline()

                            VStack(alignment: .leading, spacing: 10) {
                                Text(key.label)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(TE.ink)

                                Text(key.sha256Fingerprint)
                                    .font(TE.mono(11))
                                    .foregroundStyle(TE.inkSecondary)
                                    .textSelection(.enabled)

                                HStack(spacing: 8) {
                                    let keyToken = "pub-\(key.id.uuidString)"
                                    let cmdToken = "cmd-\(key.id.uuidString)"
                                    let isKeyCopied = copiedButtonToken == keyToken
                                    let isCmdCopied = copiedButtonToken == cmdToken

                                    Button {
                                        TEHaptics.click()
                                        UIPasteboard.general.string = key.publicKeyAuthorizedLine
                                        showCopied("COPIED PUBLIC KEY", token: keyToken)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: isKeyCopied ? "checkmark" : "doc.on.doc")
                                                .font(.caption2.weight(isKeyCopied ? .bold : .regular))
                                                .foregroundStyle(isKeyCopied ? TE.green : TE.ink)
                                                .contentTransition(.symbolEffect(.replace))
                                            Text(isKeyCopied ? "COPIED" : "COPY KEY")
                                                .foregroundStyle(isKeyCopied ? TE.green : TE.ink)
                                        }
                                    }
                                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: isKeyCopied)

                                    Button {
                                        TEHaptics.click()
                                        UIPasteboard.general.string = key.authorizedKeysInstallCommand
                                        showCopied("COPIED INSTALL CMD", token: cmdToken)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: isCmdCopied ? "checkmark" : "terminal")
                                                .font(.caption2.weight(isCmdCopied ? .bold : .regular))
                                                .foregroundStyle(isCmdCopied ? TE.green : TE.ink)
                                                .contentTransition(.symbolEffect(.replace))
                                            Text(isCmdCopied ? "COPIED" : "INSTALL CMD")
                                                .foregroundStyle(isCmdCopied ? TE.green : TE.ink)
                                        }
                                    }
                                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: isCmdCopied)
                                }
                            }
                            .padding(14)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                    }
                    .transition(.opacity)
                }

                HStack {
                    Button {
                        TEHaptics.click()
                        generateKey()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.bold))
                            Text("NEW KEY")
                        }
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))

                    Spacer()

                    if let copiedHint {
                        TESilkscreenLabel(text: copiedHint, color: TE.orange)
                            .transition(
                                TEMotion.transition(
                                    .scale(scale: 0.94, anchor: .trailing).combined(with: .opacity),
                                    reduceMotion: reduceMotion
                                )
                            )
                    } else if let keyError {
                        Text(keyError)
                            .font(.caption2)
                            .foregroundStyle(TE.red)
                            .transition(.opacity)
                    }
                }
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: copiedHint)
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: keyError)
                .padding(.top, 2)

                Text("私钥仅存本机 Keychain，不会离开设备。")
                    .font(.caption)
                    .foregroundStyle(TE.inkSecondary)
                    .padding(.horizontal, 2)
            }
        }
        .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: keyStore.keys.map(\.id))
    }

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "MEDIA // SFTP")
                .padding(.horizontal, 2)

            TEModuleCard {
                Toggle(isOn: $compressUploads) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("上传图片前自动压缩")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(TE.ink)
                        Text("缩放至长边 1600px JPEG，弱网传输更稳")
                            .font(.caption)
                            .foregroundStyle(TE.inkSecondary)
                    }
                }
                .tint(TE.orange)
                .padding(14)
            }
        }
    }

    private var cacheSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "CACHE // ON DEVICE")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(spacing: 0) {
                    Toggle(isOn: $persistSessions) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("离线保留会话内容")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(TE.ink)
                            Text("加密存本机，冷启动秒开；关闭会立即删除")
                                .font(.caption)
                                .foregroundStyle(TE.inkSecondary)
                        }
                    }
                    .tint(TE.orange)
                    .padding(14)
                    .onChange(of: persistSessions) { _, enabled in
                        guard !enabled else { return }
                        Task {
                            await CollieCaches.shared.sessions.removePersisted()
                            await reloadCacheUsage()
                        }
                    }
                    TEHairline().padding(.leading, 14)
                    specRow(label: "SESSIONS", value: AttachmentNaming.sizeText(Int64(cacheUsage.sessionBytes)))
                    TEHairline().padding(.leading, 14)
                    specRow(label: "FILES", value: AttachmentNaming.sizeText(cacheUsage.fileBytes))
                    TEHairline().padding(.leading, 14)
                    specRow(label: "DRAFTS", value: String(format: "%02d", cacheUsage.draftCount))
                    TEHairline().padding(.leading, 14)
                    HStack {
                        Text("草稿和待发附件不会被清除")
                            .font(.caption)
                            .foregroundStyle(TE.inkSecondary)
                        Spacer(minLength: 8)
                        Button(isClearingCache ? "CLEARING…" : "CLEAR CACHE") {
                            TEHaptics.click()
                            isClearingCache = true
                            Task {
                                await CollieCaches.shared.clear()
                                await reloadCacheUsage()
                                isClearingCache = false
                            }
                        }
                        .buttonStyle(TEKeycapButtonStyle(compact: true))
                        .disabled(isClearingCache)
                    }
                    .padding(14)
                }
            }
        }
        .task { await reloadCacheUsage() }
    }

    private func reloadCacheUsage() async {
        cacheUsage = await CollieCaches.shared.usage()
    }

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: "SYSTEM // UNIT SPEC")
                .padding(.horizontal, 2)

            TEModuleCard {
                VStack(spacing: 0) {
                    specRow(label: "MODEL", value: "SONDE-01")
                    TEHairline().padding(.leading, 14)
                    specRow(label: "VERSION", value: appVersionLabel)
                    TEHairline().padding(.leading, 14)
                    specRow(label: "TRANSPORT", value: "TAILSCALE + SSH P2P")
                }
            }
        }
    }

    private func specRow(label: String, value: String) -> some View {
        HStack {
            TESilkscreenLabel(text: label)
            Spacer()
            Text(value)
                .font(TE.mono(12, weight: .medium))
                .foregroundStyle(TE.ink)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func generateKey() {
        do {
            _ = try keyStore.generateKey(label: "Sonde iPhone \(keyStore.keys.count + 1)")
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func showCopied(_ message: String, token: String? = nil) {
        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
            copiedHint = message
            copiedButtonToken = token
        }
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            if copiedButtonToken == token && token != nil {
                TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                    copiedButtonToken = nil
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if copiedHint == message {
                TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                    copiedHint = nil
                }
            }
        }
    }
}
