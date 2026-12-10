# Sonde Development Notes

Chronological engineering log for toolchain/SDK findings, major architectural pivots, TestFlight release configuration, and real-device verification status. (Renamed from Collie to Sonde on 2026-11-26; internal target, bundle ID, and storage identifiers stay `Collie` / `com.misotofu.collie`.)

- Current design spec: [docs/DESIGN.md](DESIGN.md)
- Current architecture spec: [docs/ARCHITECTURE.md](ARCHITECTURE.md)

## 2026-11-24 — M0 Verification & V1 Build

### M0 Findings (Verified)
- **Herdr 0.9.5 (protocol 22)**:
  - Direct Unix socket JSON-RPC (`~/.config/herdr/herdr.sock`) and `herdr api snapshot` both return `{"id": ..., "result": {"type": "session_snapshot", "snapshot": {workspaces, tabs, panes, agents, focused_*}}}`.
  - `herdr agent attach <target> [--takeover]` resolves targets against Herdr's agent registry (`agent_not_found` for non-agent panes). Non-agent panes therefore use `herdr pane read` + `herdr pane send-text`/`send-keys` in Reader mode and an interactive shell in `pane.effectiveCwd` in Terminal mode.
  - `pane.graphics.*` socket APIs were removed upstream; image display relies on output path detection (resolved against `foreground_cwd`/`cwd`/`$HOME`) + SFTP download.
- **Dependencies & Toolchain (Xcode 26.2 / iOS 26.2 SDK / Swift 6)**:
  - `Citadel` (`0.12.1`) and `SwiftTerm` (`1.20.0`) both resolve and compile cleanly under Xcode 26.2 / Swift 6.
  - **Tuist quirk**: integrating `SwiftTerm` via `Tuist/Package.swift` (`.external`) caused Tuist to generate duplicate `Shaders.metal` compile/link tasks in `SwiftTerm_SwiftTerm.bundle`. Integrating both packages via native Xcode SwiftPM in `Project.swift` (`packages: [.remote(...)]` + `.package(product:)`) resolved this cleanly. Keep `Tuist/Package.swift` empty.
  - **iOS 26.2 WebKit API**: `WebPage.BackForwardList` exposes `backList` / `forwardList` arrays (not `backItem` / `forwardItem`). `WebPage.exported(as: .image(...))` and `callJavaScript(...)` compile cleanly.
  - **Swift 6 concurrency**: `Citadel`'s `SSHClient` / `TTYStdinWriter` predate Swift 6 `Sendable` annotations; wrapped via `@preconcurrency import Citadel` and `SendableSSHClient` / `SendableTTYWriter` (Citadel dispatches internally onto its NIO `EventLoop`).

## 2026-11-24 — Teenage Engineering Redesign & Mobile Polish (Builds 5–7+)

Major post-V1 changes landed between `10dd353` and `bb15ad7`:
- **Visual pivot (`10dd353`, `f79fc8c`, `29f5bab`)**: replaced initial iOS 26 Liquid Glass UI and native `Menu` / `UIAlertController` popovers with the Teenage Engineering OP-1/OP-XY industrial design system (`TEDesign.swift`, `ReaderStyler.swift`, `TETopBar`, `TEFloatingMenuCard`, `TEActionDrawerSheet`, `TEPortForwardSheet`).
- **Dual-mode Reader + Terminal polish (`803412e`, `ef8898f`, `f054371`)**:
  - Reflowed Reader with content-stable FNV-1a block IDs, `NSCache` inline/code stylers, single-`~` escaping (prevents accidental GFM strikethrough on `~/...`), middle-dot bullet & wrapped POSIX path joining, and filtering of transient `└ Tip:` lines.
  - Added adaptive polling (`380ms` / `1000ms` / `2200ms`) + `StreamingRevealText` trailing-fade text reveal + `TEReaderSkeletonView` / `TELoaderModule` latency smoothing.
  - Replaced lightbox image view with `UIScrollView`-backed `ZoomableImageView` (aspect-fit `1.0x`, pinch `6.0x`, double-tap zoom).
- **Per-CLI slash commands (`529d482`)**: added `SlashCommandCatalog` supporting `agy` (Antigravity CLI), `claude`, `codex`, `grok`, `gemini`, and `generic`.
- **Keyboard & composer ergonomics (`fbad870`, `ddd6f0d`, `b97f94e`, `bb15ad7`)**:
  - Moved `+` tools (`相册`, `剪贴板`, `端口`, `/ <CLI>`) inline inside the composer without dismissing the keyboard.
  - Kept composer geometry constant (always-mounted `hardwareKeyStrip` + 2-line IME floor `minHeight: 42`) to eliminate first-open stutter and Chinese IME line jumps.
  - Introduced `TEKeyboardLayoutContainer` pinning `TerminalSessionHostedContent` directly to UIKit `view.keyboardLayoutGuide.topAnchor` (`host.safeAreaRegions = [.container]`) for 1:1 tracking with system and third-party keyboards (e.g. WeChat Keyboard).
- **Simulator `DEBUG` preview hooks**: launch with `-seedDemo`, `-route feed|nodes|setup|reader`, and optionally `-showSlashDemo` to inspect screens without live SSH.

## 2026-11-25 — Claude Code transcript parsing

- Claude Code 2.1.332 ran as a fullscreen (alternate-screen) TUI in the observed panes: `herdr pane read --lines 2000` returned only the ~50-row viewport **while the agent was working**. Corrected later the same day: when the agent is **idle**, herdr collects the app's own history (`--lines 320` ≈ 1.0 s, `700` ≈ 2.4 s; `2000` fell back to one screen) and restores the viewport. See `herdr --skill` on alternate-screen rows. Idle polling therefore probes `--source visible` first (25 ms).
- To collect real renderings without API calls: run `claude --resume <id> --fork-session --settings '{"disableAllHooks":true}' --strict-mcp-config` in an isolated, very tall `tmux -L` pane and `capture-pane -p` (never send a prompt). Captures contain private transcripts — keep them out of the repo and write sanitized fixtures.

## TestFlight Release Setup

- Configure local signing and App Store Connect IDs via environment variables or a gitignored `scripts/signing.local.env`:
  - `TUIST_DEVELOPMENT_TEAM` (Apple Developer Team ID)
  - `SONDE_ASC_APP_ID` (App Store Connect App ID)
  - `SONDE_TF_GROUP_ID` (TestFlight Internal Beta Group UUID)
  - `SONDE_PROVISIONING_PROFILE` (optional distribution profile name; defaults to `Collie AppStore`)
- Manual signing template lives in `scripts/ExportOptions.plist` (avoids Xcode Apple ID session expiry during export; `scripts/ship-tf.sh` substitutes `YOUR_TEAM_ID` into a temporary plist at runtime).
- Release flow: bump `CURRENT_PROJECT_VERSION` in `Project.swift` (currently `21`, marketing version `0.1.0`) and run `scripts/ship-tf.sh <N>`.

## 2026-12-09 — `sonded` Edge Agent, Happy Eyeballs, ATS CGNAT Fix & Strategy Pivot (Builds 20–21)

- **Go Edge Agent (`Agent/sonded/`)**: built ~6.6 MB single-binary HTTPS/HTTP2/WSS daemon (`:7420`) with auto-generated 10-year ECDSA P-256 TLS 1.3 cert + TOFU pinning, zero-extra-RTT Ed25519 request signing against `~/.ssh/authorized_keys`, direct `herdr.sock` JSON-RPC + debounced event push + prefix-delta pane updates, HTTP/2 file transfer/upload/TCP tunneling, and native `creack/pty`. Supports macOS LaunchAgent (`com.misotofu.sonded`) and Linux/WSL `systemd --user` (`sonded.service`), cross-built for `darwin/arm64`, `linux/amd64`, and `linux/arm64`.
- **Happy Eyeballs & Foreground Recovery (`55369e4`)**: races `lanHost` (LAN / WireGuard) ahead of Tailscale IP with 2.8s cap, gates foreground refreshes on `awaitForegroundRecovery()` to avoid stale-socket hangs, and preserves automatic SSH fallback when `sonded` is absent.
- **iOS ATS CGNAT Quirk (`82cd2ea`, Build 21)**: iOS ATS `NSAllowsLocalNetworking = true` does **not** treat Tailscale CGNAT (`100.64.0.0/10`) as local, and setting `NSAllowsLocalNetworking` causes iOS 10+ to ignore `NSAllowsArbitraryLoads = true`, causing `-9802` ATS system-trust failures on self-signed certs. Resolved by setting only `"NSAllowsArbitraryLoads": true` in `Project.swift` while enforcing strict TLS 1.3 + per-machine TOFU pinning in `SondeEdgeTrustDelegate`.
- **Real-device verification (Build 21)**: verified live on physical iPhone over cellular + WireGuard (`EDGE · 112ms`, Happy Eyeballs selected LAN/WireGuard endpoint over Tailscale relay, HTTP/2 screenshot uploads succeeded).
- **Post-Herdr strategy**: documented open-source positioning, pluggable single-CLI architecture ("Bring Your Own CLI" without cross-vendor orchestration), and automation/evidence-first `sonded` v2 direction in [docs/STRATEGY.md](STRATEGY.md).
- **Known issues logged**:
  - `ReaderFormatter.swift` merges adjacent rows in divider-less `agy` Unicode box tables; `herdr` + `agy` TUI can also drop long replies containing wide Markdown tables into blank lines (motivates moving to native structured streams in `sonded` v2).
  - `MachineEditorSheet.saveProfile()` does not immediately disconnect/re-race an active Edge socket after adding `lanHost`.
  - Pre-existing headless Simulator test failure: `Expanding any collapsible card keeps row height...` (4 parameterized cases in `CollieTests.swift`) lacks accessibility tree elements in headless Simulator; 95/96 tests including `liveSwiftToGoSondedEndToEnd()` pass.

## Verification Status (Simulator vs Real Device)

- **Verified via unit tests & Simulator**:
  - Core logic unit tests in `Collie/Tests/CollieTests.swift` (Herdr snapshot decoding, combined `$HOME` + snapshot parsing, link/Tailscale rewriting, image path resolution, RFC 8709 Ed25519 encoding, shell escaping, wheel accumulator, Reader formatting/reflow/IDs/tip filtering, inline tilde escaping, code language detection, per-CLI slash commands).
  - UI layouts & Demo screens via Simulator (`-seedDemo` / `-route`).
- **Requires physical iPhone / live host verification**:
  - Cellular ↔ Wi-Fi / Tailscale / WireGuard handoff reconnect latency.
  - Third-party keyboard (e.g. WeChat Keyboard) interactive drag-to-dismiss feel on physical hardware after `bb15ad7`.
  - Real-device file transfer latency, PhotosPicker / clipboard paste, and `WebPage.exported(as: .image(...))` on complex local web apps (Vite / ComfyUI on remote hosts).
