# Sonde

Native iOS 26+ peer-to-peer mobile client and Go Edge Agent (`sonded`) for accessing coding agents (`agy`, `claude`, `codex`, `herdr`) and remote terminals across macOS, Linux, and Windows/WSL over LAN, WireGuard, or Tailscale. Dressed in a **Teenage Engineering (OP-1 / OP-XY) industrial hardware design system**.

> **Naming invariant**: User-facing display name, Xcode target/scheme (`Sonde`), default `bundleId` (`com.misotofu.sonde`, overridable via `TUIST_BUNDLE_ID`), Keychain services (`com.misotofu.sonde.*`), `UserDefaults` keys (`sonde.*`), and sandbox folders (`Application Support/Sonde`, `Caches/Sonde`) all use **Sonde**.

## Documentation routing (Read on demand)

Read only the documents relevant to your task before editing:

| Task scope | Read first |
| --- | --- |
| Any UI, view, sheet, menu, composer, keyboard, animation, or Reader typography change | [docs/DESIGN.md](docs/DESIGN.md) and `Sonde/Sources/Design/TEDesign.swift` |
| SSH, Herdr commands, dual-mode Reader/Terminal pipeline, SFTP media, port forwarding, Browser, or Models | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Product goals, target machines / Tailscale quirks, milestone status, deferred scope | [docs/BRIEF.md](docs/BRIEF.md) |
| Product strategy, open-source positioning, post-Herdr `sonded` v2 & automation/evidence direction | [docs/STRATEGY.md](docs/STRATEGY.md) |
| `sonded` v2 `ProviderAdapter` protocol spec & Phase 0 CLI probe findings (`agy`/`codex`/`claude`/`tmux`) | [docs/SONDED_V2_SPEC.md](docs/SONDED_V2_SPEC.md) |
| Toolchain/SDK quirks (Tuist `Shaders.metal`, Swift 6 `@preconcurrency`, iOS 26 WebKit), TestFlight release, device vs Simulator verification status | [docs/NOTES.md](docs/NOTES.md) |
| Native `WebView` / `WebPage` or SwiftUI `@Observable` / performance patterns | `swiftui-expert-skill` (`references/webkit-integration.md` and general SwiftUI refs; **do not** apply `liquid-glass.md` to Sonde's TE chrome) |

## Non-negotiable invariants

### Design & interaction
- **Teenage Engineering industrial UI everywhere** (`TE.*` in `Sonde/Sources/Design/TEDesign.swift`): anodized aluminum light (`#ECECE8`) / matte charcoal dark (`#111110`), `0.75pt` hairlines, silkscreen monospace labels, tactile keycaps, and OP-1 four-encoder signal colors (`TE.orange` `#FF4D00`, `TE.blue`, `TE.amber`, `TE.green`, `TE.red`).
- **Do not regress to iOS 26 Liquid Glass chrome or native popovers**: keep `.toolbar(.hidden, for: .navigationBar)` + `TEInteractivePopEnabler` (preserves edge-swipe-back), use `TETopBar`, the 3-channel hardware bottom bar (`01 FEED` / `02 NODES` / `03 SETUP`), `TEFloatingMenuCard` (for top-bar `···` menus), `TEActionDrawerSheet`, and `TEPortForwardSheet` instead of `TabView`, native `Menu`, or `UIAlertController`.
- **Keep native platform capabilities underneath**: iOS 26 SwiftUI `WebView` + `WebPage`, `NavigationStack`, `PhotosPicker`, `ShareLink`, `UIScrollView` zoomable lightbox, `SwiftTerm`, and UIKit `UITableView` (`UIHostingConfiguration`) + pinned subview dock with stateless keyboard sync.
- **Zero-jitter session keyboard & composer**:
  - Host `TerminalSessionView` inside `TEChatSessionContainer` (pinned subview `dockContainerView` + full-screen `UITableView` with `UIHostingConfiguration`, `selfSizingInvalidation = .disabled` with `TERowExpansion` driving card expand/collapse row heights, and stateless `keyboardWillChangeFrame` + 1pt `TEKeyboardTrackerView` KVO during interactive drags) for Frame-0 push/pop, zero keyboard-dismiss disappear/reappear, zero `UICollectionViewCompositionalLayout` crashes, and 1:1 tracking across system & third-party keyboards (e.g. WeChat Keyboard), rotations, and background/foreground resumes.
  - Keep composer resting geometry constant: always-mounted single-row `hardwareKeyStrip` + 2-line IME floor (`minHeight: 42`, `.lineLimit(2...5)`, `.transaction { $0.animation = nil }`).
  - Expand `+` insert tools inline inside the composer bar without dismissing the keyboard.

### Session & Reader
- **Dual-mode sessions (`READ` / `TERM`)**: Herdr agents/panes default to native 120fps `READ` mode (`herdr pane read --source recent-unwrapped --format text` + `ReaderFormatter`) with instant switching to live `TERM` PTY (`SwiftTerm` + `herdr agent attach --takeover`). Plain SSH shells open directly in `TERM`.
- **Reader stability**: preserve content-stable block IDs via `ReaderStreamReconciler`, `NSCache` styler/highlighter caches (`ReaderInlineStyler`, `ReaderCodeHighlighter`), single-tilde escaping (so `~/...` paths never render as GFM strikethrough), structured TUI/Markdown table parsing (`TEReaderTableView`), subagent rack cards (`TESubagentGroupView`), and stripping of bottom TUI chrome + transient `└ Tip:` lines.

### Transport, Herdr & security
- **Peer-to-peer SSH only**: zero remote sidecar daemon. Reach macOS, Linux, and Windows/WSL directly over Tailscale SSH.
- **Single-connection multiplexing**: reuse one Citadel `SSHClient` per host for Herdr exec commands, interactive PTY, SFTP upload/download, and `DirectTCPIP` local port forwarding.
- **No private Herdr wire coupling**: use Herdr's documented CLI (`herdr api snapshot`, `herdr pane read`, `herdr pane send-text`, `herdr pane send-keys`, `herdr agent attach`, protocol v22).
- **Credentials stay local**: Ed25519 private keys and SSH passwords live only in iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`); host keys use TOFU validation (`KnownHostsStore`). Never log keys, passwords, or secrets.
- **Foreground reconnect is first-class**: on `scenePhase == .active`, probe/refresh all hosts, drop & retry stale sockets once, and serve cached snapshots (`snapshots_cache.json`) for instant cold launch.

## Module layout

- `Sonde/Sources/App` — `CollieMigration` (one-time copy of pre-rename `collie.*` files, defaults and Keychain items; needed when updating an install that keeps bundle id `com.misotofu.collie`), `SondeApp`, `ContentView` (3-channel TE hardware bar, `NavigationStack` routing, `scenePhase` reconnect, `DEBUG` demo seeding).
- `Sonde/Sources/Design` — `TEDesign.swift` (tokens, haptics, hardware primitives, `TEInteractivePopEnabler`), `ReaderStyler.swift` (inline semantic styler + OLED code/diff highlighter), `TERowExpansion.swift` (the only row expand/collapse mechanism), `TEReaderModules.swift` (`TEReaderTableView` industrial tables, `TESubagentGroupView` multi-agent rack cards).
- `Sonde/Sources/Models` — `MachineProfile`, `MachineStore`, `HerdrModels` (protocol v22 snapshot decoding), `EdgeSessionModels` (`sonded` v2 protocol), `StructuredSessionReducer`, `OutputDetectors` (ANSI scrubber, `LinkDetector` + Tailscale rewriting, `ImagePathDetector`), `ReaderFormatter` (TUI/Markdown table parser, subagent parser, `ReaderStreamReconciler`), `OutgoingQueue` (sent prompts stay on screen until the agent echoes them; `ReaderRevealPace` sets how fast new output flows in), `ClaudeScreen` (snow / side-panel / prompt-box / narrow-table cleanup before stitching and parsing), `ClaudeDialogParser` (Claude Code questions, plan approval, trust, cursor lists), `ClaudeTranscriptParser` (column-based Claude Code tool/diff/result parser), `SlashCommandCatalog` (per-CLI catalogs: `agy`, `claude`, `codex`, `grok`, `gemini`, `generic`).
- `Sonde/Sources/Edge` — `SondeEdgeClient` (TLS 1.3 + Ed25519 + WebSocket v1/v2 + HTTP/2 file transfer), `SondeEdgeAuth`, `EdgeTCPTunnel`.
- `Sonde/Sources/SSH` — `SSHConnectionManager` (connection pool, Edge + SSH fallback, Herdr exec RPCs, SFTP, tunnel management, snapshot cache), `SSHKeyStore` (Keychain Ed25519 + password store, RFC 8709 wire export), `KnownHostsStore` (TOFU), `LocalPortForwarder` (NIO loopback ↔ DirectTCPIP bridge), `SFTPTransfer` (pipelined transfers).
- `Sonde/Sources/Terminal` — `TerminalSessionController` (native v2 + dual-mode `READ` adaptive polling + `TERM` PTY lifecycle + staged image uploads), `TEChatContainerView` (pinned subview dock + full-screen `UITableView` with `UIHostingConfiguration`, `selfSizingInvalidation = .disabled`, O(1) overlay passthrough, and stateless keyboard/tracker sync), `TerminalSessionView` (Reader cells, OLED code blocks, `StreamingRevealText`, composer dock, slash tray, channel switcher, artifacts sheet), `SwiftTermRepresentable` (`SondeTerminalView` with throttled TUI wheel pan gestures).
- `Sonde/Sources/Cache` — `SondeCaches` (tiers), `SessionContentCache`, `ProtectedDiskStore`, `RemoteFileCache`, `DraftStore`, `TranscriptStitcher`. Read the storage-tier table in `docs/ARCHITECTURE.md` before caching anything new; never cache agent status or pending choices.
- `Sonde/Sources/Media` — `AttachmentQueue`/`AttachmentImport` (staging + upload), `ArtifactsSheet`, `FilePreview` (native + Quick Look viewers), `FileKind`, `ZoomableImageView`.
- `Sonde/Sources/Browser` — `InAppBrowserSheet` (iOS 26 `WebView` + `WebPage`, SSH/Edge tunnel for loopback URLs, Tailscale URL copy/Safari handoff, screenshot & JS console capture back to agent).
- `Sonde/Sources/UI` — `SpaceDeckView` (`01 FEED`), `MachinesView` (`02 NODES`, `MachineDetailView`, `MachineEditorSheet`), `SettingsView` (`03 SETUP`), `LaunchAgentSheet`.
- `Sonde/Tests` — `SondeTests.swift` (Swift Testing unit tests for core invariants).
- `Agent/sonded` — Go Edge Agent (`sonded` v2: `agy` ACP adapter, optional `herdr.sock` bridge, HTTP/2 file transfer, PTY).
- `scripts` — `install-sonded.sh`, `ship-tf.sh`, `ExportOptions.plist` (TestFlight archive/export/upload).

## Build, verify & release

- **Dependencies**: external SPM packages (`Citadel 0.12.1`, `SwiftTerm 1.20.0`) are declared natively in `Project.swift` (NOT `Tuist/Package.swift`, to avoid Tuist's duplicate `SwiftTerm` `Shaders.metal` build error — see `docs/NOTES.md`).
- **Regenerate project** after adding/removing files or editing `Project.swift`:
  ```bash
  tuist generate --no-open
  ```
- **Build & test** via XcodeBuildMCP (`.xcodebuildmcp/config.yaml`) or CLI:
  ```bash
  xcodebuild -workspace Sonde.xcworkspace -scheme Sonde -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -skipPackagePluginValidation test
  ```
- **Simulator UI preview (`DEBUG` launch arguments)**:
  - `-seedDemo` — seeds sample nodes & Reader output without live SSH.
  - `-route feed|nodes|setup|reader` — launches directly into the specified screen.
  - `-readerFixture <path>` — with `-seedDemo -route reader`, renders a captured pane text file from the host instead of the built-in sample.
  - `-replayFrames <path>` — with `-seedDemo -route reader`, plays `[[ms, "screen text"], …]` through the live pipeline (`"### SENT …"` acts as a sent prompt); use it to judge sending and reveal motion.
  - `-showSlashDemo` — opens the slash command autocomplete tray inside Reader.
- **TestFlight upload**: bump `CURRENT_PROJECT_VERSION` in `Project.swift` and run `scripts/ship-tf.sh <build-number>`.
- **Verification discipline**: keep unit tests focused on observable behavior and invariants (`HerdrSessionSnapshot` decoding, link/Tailscale URL rewriting, image path resolution, `ReaderFormatter` reflow/IDs/filtering, `SlashCommandCatalog`, `TerminalWheelAccumulator`, RFC 8709 key encoding). Simulator cannot verify real Surge/Tailscale cellular handoff, third-party keyboard physics, or real-device SFTP latency; state explicitly what was verified on Simulator vs real device.
- **Reporting**: respond in Chinese with what changed, what was verified (and result), and remaining blockers / unknowns / risks.
