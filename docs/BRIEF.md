# Sonde Brief

Started 2026-11-24 (renamed from **Collie** to **Sonde** on 2026-11-26; internal repo/target/bundle id intentionally stay `Collie` / `com.misotofu.collie`).

For detailed current implementation specs, see:
- Product strategy & post-Herdr roadmap: [docs/STRATEGY.md](STRATEGY.md)
- Design & interaction rules: [docs/DESIGN.md](DESIGN.md)
- Technical architecture & modules: [docs/ARCHITECTURE.md](ARCHITECTURE.md)
- Engineering log, SDK quirks & TestFlight setup: [docs/NOTES.md](NOTES.md)

## Problem & Goal

Sonde is a native iOS 26+ peer-to-peer client for connecting directly over LAN / WireGuard / Tailscale to personal development machines (macOS, Linux, Windows/WSL), built around four core capabilities:

1. **Effortless multi-machine agent control**: unified view (`01 FEED` / `02 NODES`) across macOS, Linux, and Windows/WSL hosts running `sonded` or `herdr`, highlighting `blocked` agents that need input, with graceful fallback to plain SSH shell on machines without an agent daemon.
2. **Smooth mobile reading + live terminal**: dual-mode session defaulting to a 120fps native **Reader (`READ`)** view (reflowed prose, OLED syntax-highlighted code/diff cards, collapsible tool steps, per-CLI `/` command palette, 1:1 UIKit keyboard tracking) with one-tap switch to a live **Terminal (`TERM`)** PTY via `SwiftTerm`.
3. **Image send & display**: pick/paste photos on iPhone → optional 1600px JPEG compression → upload to remote temp path → stage as attachment chips and send to active session; detect local image paths in output (resolved against `foreground_cwd` / `cwd` / `$HOME`) → inspect in a `UIScrollView` pinch-zoomable lightbox.
4. **Automatic Tailscale link rewriting & built-in browser loop**: detect `localhost:<port>`, `127.0.0.1:<port>`, `0.0.0.0:<port>`, and `*.ts.net` URLs in output. Open inside the native SwiftUI `WebView` + `WebPage` browser via local port forwarding (`127.0.0.1:<local>` → remote `127.0.0.1:<port>`) so loopback-only dev servers (Vite, ComfyUI, etc.) open without exposing `0.0.0.0` or editing `allowedHosts`; also support one-tap copy/open via MagicDNS (`*.ts.net`), screenshot → send to agent, and JS console error capture → send to agent.

## Visual Direction

- **Current (V1.1+, since commit `10dd353`)**: **Teenage Engineering (OP-1 / OP-XY) industrial hardware aesthetic** — anodized aluminum light (`#ECECE8`) & matte charcoal dark (`#111110`), `0.75pt` hairlines, silkscreen monospace labels, tactile keycaps, breathing hardware LEDs, and OP-1 four-encoder signal colors (`#FF4D00` safety orange, cobalt blue, signal ochre, phosphor mint). Full spec in [docs/DESIGN.md](DESIGN.md).
- **Historical note**: the initial M0/V1 prototype used iOS 26 Liquid Glass, which was replaced due to circular toolbar truncation and low visual hierarchy on mobile terminal/agent screens. Native iOS 26 APIs (`WebView` / `WebPage`, `PhotosPicker`, `ShareLink`, `NavigationStack`, `keyboardLayoutGuide`) remain underneath.

## Target Machines & Network Quirks

- Peer-to-peer topology: iPhone connects directly to each host over LAN, WireGuard, or Tailscale (MagicDNS `*.ts.net` supported) with zero central cloud relay.
- Sonde's generated Ed25519 public key is added to each host's `~/.ssh/authorized_keys` (supports OpenSSH key options such as `from="..."` and `no-agent-forwarding`). Password auth (Keychain-stored) is supported as an SSH fallback.
- macOS hosts need Remote Login (`sshd`, key-only) enabled if using SSH fallback; `sonded` runs as a LaunchAgent (`:7420`) over TLS 1.3 + TOFU pinning.
- Windows/WSL2 setups running WSL `sshd` on a dedicated port (e.g. `3333`) can connect directly into Linux paths and localhost forwarding (editor provides a one-tap `WSL 3333` preset).

## Milestone Status

- **M0 — Assumption & Protocol Verification**: **Done** (Herdr `0.9.5` protocol v22 verified; `Citadel 0.12.1` + `SwiftTerm 1.20.0` integrated cleanly via `Project.swift` under Xcode 26.2 / Swift 6).
- **M1 — Core Connection & Multi-Machine Navigation**: **Done** (Machine CRUD, Keychain Ed25519 + password auth, TOFU host keys, `01 FEED` + `02 NODES` + `03 SETUP`, snapshot cache, foreground reconnect).
- **M2 — Session, Composer & Media**: **Done** (Dual-mode `READ` + `TERM`, TE industrial redesign, per-CLI slash command palette, `TEKeyboardLayoutContainer` 1:1 keyboard tracking, inline `+` tools, SFTP upload staging + zoomable SFTP lightbox).
- **M3 — Link Rewriting & Built-in Browser**: **Done** (`LinkDetector`, NIO/Citadel `LocalPortForwardTunnel`, iOS 26 `WebView` + `WebPage` `InAppBrowserSheet` with screenshot & JS console feedback to agent).
- **TestFlight Distribution**: **Active** (Internal group live, up to Build 21 via `scripts/ship-tf.sh`; includes `sonded` Go Edge Agent + Happy Eyeballs multi-endpoint racing).

## Open Questions / Deferred

- Optional push notifications when backgrounded (decoupled side-channel via Bark/ntfy + URL scheme deep link `collie://...`).
- Optional structured Markdown reader directly from Claude/Codex/Antigravity session JSONL files (currently Reader parses `herdr pane read --source recent-unwrapped`, which works across all CLIs with zero host-side setup).
- Dedicated iPad `NavigationSplitView` adaptive layout pass (target family already includes iPad, but current root layout is optimized primarily for iPhone portrait).
