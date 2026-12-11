# Sonde

Native iOS 26+ peer-to-peer mobile control deck for coding agents (`agy`, `claude`, `codex`, `herdr`) and remote terminals across your own macOS, Linux, and Windows/WSL machines over LAN, WireGuard, or Tailscale.

No cloud relay. No SaaS account. Dressed in a Teenage Engineering (OP-1 / OP-XY) industrial hardware design system.

## Architecture

- **iOS App (`Sonde/`)**: Native SwiftUI + UIKit (iOS 26+, Swift 6) client with native structured session Reader, live `SwiftTerm` PTY fallback, Happy Eyeballs multi-endpoint racing (LAN / WireGuard ahead of Tailscale), HTTP/2 file transfer, zoomable lightbox, and built-in `WebView` + `WebPage` loopback tunnel preview.
- **Edge Agent (`Agent/sonded/`)**: Single ~6.6 MB static Go binary listening on `:7420` (TLS 1.3 self-signed + TOFU pinning, Ed25519 request signing verified against `~/.ssh/authorized_keys` or `~/.config/sonde/authorized_keys`). Runs structured CLI providers (`agy acp --stdio`, protocol v2) plus optional legacy `herdr.sock` bridging, HTTP/2 file transfer, TCP port tunneling, and native PTY.
- **Zero-Daemon SSH Fallback**: Hosts without `sonded` remain reachable over direct SSH (`Citadel`).

---

## Quickstart: Set Up `sonded` on a Host

Prerequisites on the host machine:
- Go (`go` 1.22+)
- `agy` CLI installed and logged in (and/or `herdr` for legacy TUI sessions)

### 1. Clone and install `sonded`

```bash
git clone https://github.com/misotofu0525/sonde.git
cd sonde
./scripts/install-sonded.sh install-local
```

This compiles `sonded` to `~/.local/bin/sonded` and registers it as a background service:
- **macOS**: LaunchAgent `~/Library/LaunchAgents/com.misotofu.sonded.plist` (logs at `~/Library/Logs/sonded.log`)
- **Linux / WSL**: `systemd --user` unit `~/.config/systemd/user/sonded.service`

Use `SONDE_PORT=7420` (default) to override the listening port before running `install-local`.

### 2. Authorize your Sonde iOS Ed25519 key

Copy your Ed25519 public key from Sonde iOS (`03 SETUP → SSH KEYS`) and append it to either `~/.ssh/authorized_keys` or `~/.config/sonde/authorized_keys` (the latter works even if `sshd` is not enabled):

```bash
mkdir -p ~/.config/sonde
chmod 700 ~/.config/sonde
echo '<your ssh-ed25519 public key>' >> ~/.config/sonde/authorized_keys
chmod 600 ~/.config/sonde/authorized_keys
```

`sonded` hot-reloads key files automatically when their mtime changes (no restart required).

### 3. Optional: Environment overrides (proxy / custom `PATH`)

Because macOS `LaunchAgent` and Linux `systemd --user` do not inherit interactive shell exports, `sonded` probes your login shell (`$SHELL -lc 'env -0'`) and additionally reads `~/.config/sonde/env.json` if present:

```json
{
  "HTTP_PROXY": "http://127.0.0.1:7890",
  "HTTPS_PROXY": "http://127.0.0.1:7890",
  "PATH": "/opt/homebrew/bin:/usr/local/bin"
}
```

Restart the service after editing `env.json`:
- macOS: `launchctl kickstart -k gui/$(id -u)/com.misotofu.sonded`
- Linux: `systemctl --user restart sonded.service`

### 4. Verify `sonded` is healthy

```bash
~/.local/bin/sonded --version
~/.local/bin/sonded --print-fingerprint
curl -sk https://127.0.0.1:7420/v1/health
```

Expected `/v1/health` response includes `"ok":true`, `"protocol":2`, `"capabilities":["sessions_v2","approvals_v2","runs_v2"]`, and `"providers":["agy"]` (when `agy` is found in `PATH`).

### 5. Connect from Sonde iOS

Open Sonde iOS → `02 NODES` → `+`:
- **HOST / IP**: Host's Tailscale IP (`100.x.x.x`), MagicDNS hostname, or LAN IP
- **LAN / WIREGUARD IP** (optional): Direct LAN or WireGuard IP for Happy Eyeballs priority
- **EDGE PORT**: `7420` (default)
- **USER**: Local username on the host (needed for SSH fallback; `sonded` authenticates via your Ed25519 key)

On first connection, verify the TLS certificate SHA-256 fingerprint matches `sonded --print-fingerprint` (TOFU pinning).

---

## Building the iOS App

Requirements: macOS with Xcode 26+, iOS 26 SDK, and [Tuist](https://tuist.io).

```bash
# Generate Xcode workspace (Simulator builds work without a Team ID)
tuist generate --no-open

# Or pass your Apple Developer Team ID (and optional custom Bundle ID) for physical device builds
TUIST_DEVELOPMENT_TEAM=YOUR_TEAM_ID TUIST_BUNDLE_ID=com.yourname.sonde tuist generate --no-open

# Run unit tests on iOS Simulator
xcodebuild -workspace Sonde.xcworkspace \
  -scheme Sonde \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -skipPackagePluginValidation \
  test
```

To inspect the UI in iOS Simulator without a live remote host, pass launch arguments:
- `-seedDemo -route feed` (also `nodes`, `setup`, `reader`, `launch`)

### Running `sonded` Go tests

```bash
cd Agent/sonded
go test -count=1 -race ./...
```

---

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — iOS client modules, transport, caching tiers, media & browser loop
- [docs/SONDED_V2_SPEC.md](docs/SONDED_V2_SPEC.md) — `sonded` v2 protocol & `ProviderAdapter` specification
- [docs/DESIGN.md](docs/DESIGN.md) — Teenage Engineering visual language & interaction invariants
- [docs/STRATEGY.md](docs/STRATEGY.md) — Product positioning and post-Herdr roadmap
- [docs/NOTES.md](docs/NOTES.md) — Toolchain quirks, TestFlight configuration, and engineering log
