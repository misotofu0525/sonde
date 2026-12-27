#!/usr/bin/env bash
set -euo pipefail

# Build and optionally install `sonded` (Sonde Edge Agent) on macOS (LaunchAgent)
# or Linux/WSL (systemd --user).
#
# Usage:
#   scripts/install-sonded.sh build              # cross-compile darwin/arm64 + linux/amd64 + linux/arm64 into Agent/sonded/dist/
#   scripts/install-sonded.sh install-local      # install binary to ~/.local/bin/sonded and load LaunchAgent / systemd user service

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
AGENT_DIR="$ROOT_DIR/Agent/sonded"
DIST_DIR="$AGENT_DIR/dist"
BIN_DEST="${HOME}/.local/bin/sonded"
PORT="${SONDE_PORT:-7420}"

build_all() {
  mkdir -p "$DIST_DIR"
  cd "$AGENT_DIR"
  echo "Building sonded binaries..."
  CGO_ENABLED=0 GOOS=darwin  GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$DIST_DIR/sonded-darwin-arm64" ./cmd/sonded
  CGO_ENABLED=0 GOOS=linux   GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "$DIST_DIR/sonded-linux-amd64"  ./cmd/sonded
  CGO_ENABLED=0 GOOS=linux   GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$DIST_DIR/sonded-linux-arm64"  ./cmd/sonded
  ls -lh "$DIST_DIR"
}

install_local() {
  mkdir -p "$(dirname "$BIN_DEST")" "${HOME}/.config/sonde" "${HOME}/Library/Logs" 2>/dev/null || true
  cd "$AGENT_DIR"
  echo "Building local sonded -> $BIN_DEST"
  CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$BIN_DEST" ./cmd/sonded
  chmod 755 "$BIN_DEST"

  if [[ "$(uname -s)" == "Darwin" ]]; then
    PLIST="${HOME}/Library/LaunchAgents/com.misotofu.sonded.plist"
    mkdir -p "$(dirname "$PLIST")"
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.misotofu.sonded</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_DEST}</string>
    <string>--listen</string>
    <string>:${PORT}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${HOME}/.local/bin</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${HOME}/Library/Logs/sonded.log</string>
  <key>StandardErrorPath</key>
  <string>${HOME}/Library/Logs/sonded.log</string>
</dict>
</plist>
EOF
    launchctl bootout "gui/$(id -u)/com.misotofu.sonded" 2>/dev/null || true
    # bootout returns before the old process is gone, and bootstrap fails with an I/O error until it is.
    for attempt in {1..20}; do
      launchctl print "gui/$(id -u)/com.misotofu.sonded" >/dev/null 2>&1 || break
      sleep 0.5
    done
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "Loaded LaunchAgent: $PLIST"
    sleep 0.5
    "$BIN_DEST" --print-fingerprint
  else
    UNIT_DIR="${HOME}/.config/systemd/user"
    UNIT_FILE="${UNIT_DIR}/sonded.service"
    mkdir -p "$UNIT_DIR"
    cat > "$UNIT_FILE" <<EOF
[Unit]
Description=Sonde Edge Agent (sonded)
After=network-online.target

[Service]
ExecStart=${BIN_DEST} --listen :${PORT}
Restart=always
RestartSec=2
Environment=PATH=/usr/local/bin:/usr/bin:/bin:${HOME}/.local/bin

[Install]
WantedBy=default.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now sonded.service
    echo "Started systemd user service: $UNIT_FILE"
    "$BIN_DEST" --print-fingerprint
  fi
}

case "${1:-build}" in
  build) build_all ;;
  install-local) install_local ;;
  *)
    echo "Usage: $0 {build|install-local}"
    exit 1
    ;;
esac
