# Sonde Technical Architecture

Sonde (`com.misotofu.sonde`) is a peer-to-peer iOS 26+ client (Swift 6, `@Observable`, Swift Concurrency) that connects directly to remote machines over LAN / WireGuard / Tailscale via `sonded` or direct SSH fallback.

## 1. Transport & Connection Lifecycle (`Sonde/Sources/SSH/`)

- **Library**: `orlandos-nl/Citadel` (`0.12.1`, built on `swift-nio-ssh`), integrated via native Xcode SwiftPM in `Project.swift`.
- **Single-connection multiplexing (`SSHConnectionManager`)**:
  - Maintains one `SendableSSHClient` per `MachineProfile.id` (wrapping `Citadel.SSHClient` safely for Swift 6 via `@preconcurrency import Citadel`).
  - Reuses the same SSH connection across:
    1. One-shot exec commands (`herdr api snapshot`, `herdr pane read`, `herdr pane send-text`, `herdr pane send-keys`, `mkdir -p`).
    2. Interactive PTY (`herdr agent attach --takeover` or plain shell).
    3. SFTP uploads & downloads (`withSFTP`).
    4. Local TCP port forwarding (`LocalPortForwardTunnel`).
- **Authentication & host trust**:
  - `SSHKeyStore`: generates Curve25519/Ed25519 keys, stores raw private keys (`com.misotofu.sonde.ssh-ed25519`) and optional per-machine passwords (`com.misotofu.sonde.ssh-password`) in iOS Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Exports RFC 8709 OpenSSH wire public keys, SHA256 fingerprints, and one-line `authorized_keys` install commands. Key metadata is persisted in `UserDefaults`.
  - `KnownHostsStore` / `TOFUHostKeyValidator`: Trust-On-First-Use SHA256 host key fingerprint verification per `host:port` (stored in `UserDefaults`). Rejects unexpected key changes until explicitly reset in `MachineEditorSheet`.
- **Foreground reconnect & cold-launch cache**:
  - `ContentView` triggers `connectionManager.handleSceneActive()` on launch and whenever `scenePhase == .active`.
  - `refreshMachine` combines `$HOME` lookup and `herdr api snapshot` into a **single SSH exec round-trip** (`__SONDE_HOME__=...` prefix + snapshot JSON, 6s timeout).
  - If an existing socket stalls or errors after background suspension (`allowRetryOnStaleSocket: true`), Sonde immediately drops the dead client/tunnels and retries once.
  - Snapshots are persisted to `Caches/Sonde/snapshots_cache.json` (`isStaleCache = true` on cold boot until live refresh succeeds) so `01 FEED` renders immediately on launch.
  - Machine profiles are stored as JSON in `Application Support/Sonde/machines.json` (`MachineStore`).

## 2. Herdr CLI Integration (Protocol v22)

Sonde strictly uses documented Herdr CLI commands (no reverse-engineered private socket wire frames) and gracefully falls back to plain SSH when `herdr` is absent (`.connected(herdrAvailable: false)`).

- **Binary resolution (`MachineProfile.herdrCommandPrefix`)**: uses custom `herdrPath` if configured, otherwise auto-probes `PATH`, `/opt/homebrew/bin/herdr`, `$HOME/.local/bin/herdr`, and `/usr/local/bin/herdr`.
- **Snapshot (`HerdrModels.swift`)**:
  - Command: `herdr api snapshot`
  - Decodes `{"id": ..., "result": {"type": "session_snapshot", "snapshot": {version, protocol, focused_*, workspaces, tabs, panes, agents}}}`.
  - Lenient decoding: unknown `agent_status` values fall back to `.unknown`; `pane.effectiveCwd` / `agent.effectiveCwd` prefer `foreground_cwd` over `cwd`; `agent.attachTarget` prefers `name` over `pane_id`.
- **Pane read (conditional)**: one exec hashes `pane read --source visible` (`cksum`, POSIX sh) and answers `SONDE_SAME` when the screen has not changed; only otherwise runs `pane read --source recent-unwrapped --lines N`. For an **idle fullscreen agent** herdr serves a deep read by scrolling the app's own history and restoring the viewport (~1 s per 320 lines measured on 2026-11-25), so it must never run on every idle poll. While the agent **works** only one screen is available; `TranscriptStitcher` joins it onto known history. Both probes (SSH `cksum`, `sonded` `Checksum`) hash only letters and digits above Claude's `/snow to turn off` hint, otherwise every snow frame would trigger a deep read. A burst that ended on a visible-only read is backfilled once the screen has been still for ~1.2 s (`sonded`), and the app asks for the history itself when a gap line is still showing after the agent rests (`scheduleEdgeBackfillIfNeeded`), which also covers older `sonded` builds.
- **Text & key input**:
  - `herdr pane send-text <pane_id> <quoted_text>` (+ `&& [sleep 0.15 &&] herdr pane send-keys <pane_id> enter` when `submit == true`; the brief 150ms settle pause applies only to `/slash` commands so interactive TUI slash popups like Codex's `/` menu settle before `enter`).
  - `herdr pane send-keys <pane_id> <key...>` for shortcut strip keys and live `READ`-mode interactive panel operations (`sendKeySequence`, e.g. `down down`, `left`/`right`, `enter`, `esc`, `y`/`p`).
- **Live PTY attach**:
  - Herdr agent target: `exec sh -lc '<herdr> agent attach <target> --takeover'`.
  - Non-agent Herdr pane / plain shell: opens an interactive shell (`cd <effectiveCwd>` if available); note `herdr agent attach` only resolves registered agents (`agent_not_found` on plain panes), so non-agent Herdr panes send text/keys via `pane send-text`/`send-keys` in Reader mode or run an interactive shell in Terminal mode.

## 3. Dual-Mode Session Pipeline (`Sonde/Sources/Terminal/`)

`TerminalSessionController` manages two display modes (`SessionDisplayMode`) for Herdr targets (`herdrAgent`, `herdrPane`) and defaults to `.reader` (while `.plainShell` always uses `.terminal`):

### `READ` Mode (Default for Herdr)
1. **Serialized adaptive polling & progressive history expansion**: `refreshReaderOutput` serializes SSH `pane read` calls (`isRefreshInFlight` + `pendingRefreshRequested`) so concurrent polls and post-send refreshes never apply out-of-order. Polls `readPaneOutput(..., lines: readerLineWindow, ansi: false)` (starting at `320`, stepping `320 → 700 → 1200 → 2000` on top pull-to-load via `loadOlderReaderHistory()`, detecting `BUFFER // START` when `herdr` returns fewer lines than requested) at `280ms` during active output/send, `480ms` while working/thinking, `1100ms` (< 18s), and `2200ms` when idle. `historyRevision` is tracked separately from `streamRevision` so prepending older blocks preserves the top visible reading anchor without triggering tail auto-scroll.
2. **Off-main-thread formatting (`ReaderFormatter`)**:
   - Normalizes ANSI (`ANSIScrubber`) and NBSP (`\u{00A0}`), extracts live bottom modals (`agy`, `codex`, and `claude` `▔`-anchored overline / `╌`-fenced Bash approval / inline slash modals) **before** bottom TUI chrome stripping consumes their footers, then strips prompt box chrome, shortcut footers, Braille dot-matrix art, Codex idle placeholder/model bars, Claude `◐ /effort` / `⏵⏵`/`⏸` mode bars, and leading shell launch echoes.
   - Parses structured TUI blocks across `agy`, `codex`, and `claude`: startup banners + callouts (`.sessionBanner`), compaction dividers/receipts (stripping Claude `PostCompact` shell hook dumps), command receipts, turn summaries (`Worked for ...` / `✻ Brewed for ...`), rounded box & warning callouts (`.systemEvent`), inline/modal telemetry meters, `/context` visual grids, & MCP inventories (`.metricPanel`), and live operable pickers/sliders/approvals/viewers (`.interactivePanel`, with `keysForSelectingOption` / `keysForSelectingSliderStep` computing minimal key sequences).
   - Claude Code screens are cleaned by `ClaudeScreen.flatten` before stitching, before the busy check and before parsing: start-screen snow (only above its own `/snow to turn off` hint) is removed, the right-hand plan panel is split off at its `│` column and moved below the transcript as marked rows, and everything from the prompt box down is chrome whatever its footer says. The background-agent roster under the box becomes a `.subagentGroup`.
   - `ClaudeDialogParser` reads the dialogs that replace the prompt box (AskUserQuestion, plan approval, folder trust, `/effort`, and any `❯` cursor list such as `/theme` or `/skills`). Keycaps are derived from the dialog's own footer. Questions answer with one digit; cursor lists move first and confirm with a second tap.
   - Claude Code transcripts go through `ClaudeTranscriptParser` first. It parses by column (0 = event glyph, 2 = prose / collapsed summary / `⎿` result, 4+ = wrapped tool arguments, 5+ = result body) rather than by line prefix: tool headers + results + compound summaries fold into `.statusGroup`, Edit/Write results become `.fileChange`, and output whose header scrolled off a fullscreen viewport is recovered at buffer start. Claude prose uses the pane width (read off the prompt-box rule) to tell forced wraps from real line breaks.
   - Filters transient CLI tips (`└ Tip: ...`, `⎿ Tip: ...`), desktop TUI hints (`(ctrl+o to expand)`), and TUI blockquote vertical rails (`│ ` / `┃ `) without swallowing real box-drawing tables, folds `... N more actions ...` and Codex `• Ran`/`• Loading` + `└` sub-results into `.statusGroup`, and requires a following line before classifying an implicit section heading so partial streaming lines at EOF never snap.
   - Reflows desktop hard-wrapped lines into structured `ReaderBlock`s with CJK-aware and wrapped-POSIX-path-aware line joining.
3. **Stable identity reconciliation (`ReaderStreamReconciler`)**:
   - Anchors identical blocks via LCS on `contentKey` (surviving top scrollback trimming and keeping carried-over IDs permanently stable once finished).
   - Reconciles unmatched gaps by carrying over previous IDs onto growing paragraphs, bullets, headings, code blocks, ticking `statusGroup` timers, and live `interactivePanel` / `metricPanel` cursor/scroll updates so SwiftUI updates views in-place without destroying/recreating them or collapsing expanded status groups.
   - Flags only genuinely new blocks (`insertedBlockIDs`, suppressing entrance fade when an echoed `.userPrompt` replaces `pendingOutgoingText`) and increments `streamRevision` only when visible tail output grows.
4. **Optimistic submission & live modal interaction**: `sendComposerText` sets `pendingOutgoingText` for normal prompts (skipping optimistic bubbles for `/slash` commands so modals open cleanly) and triggers quick follow-up polls (`500ms`, `1200ms`, `1500ms`); `sendKeySequence` dispatches multi-key TUI navigation/selection bursts in one SSH command with rapid `150ms` & `470ms` refresh polls.

### `TERM` Mode (Live PTY via `SwiftTerm`)
1. Opens `xterm-256color` PTY over Citadel (`withPTY`) and syncs terminal dimensions (`changeSize`).
2. `PTYByteBufferCoalescer` batches incoming SSH chunks to ~60fps (`16ms` window) before feeding `SwiftTerm` on `@MainActor`.
3. `SondeTerminalView` (subclass of `SwiftTerm.TerminalView`) suppresses SwiftTerm's default `panMouseGesture` (which hijacks drags as left-click selection), preserves native `UIScrollView` scrollback in normal buffer, and translates vertical swipes in alternate-screen / mouse-mode TUIs into throttled wheel/arrow bursts (`TerminalWheelAccumulator`, max ~9 Hz, capped at 4 ticks per burst) to avoid flooding high-RTT links.
4. Multi-line composer text in live PTY mode uses bracketed paste (`\e[200~...\e[201~`).

### Background Artifact Detection (`OutputDetectors.swift`)
- Both modes feed recent text (debounced `350ms` on `.utility` detached task) into:
  - `LinkDetector`: strips ANSI, extracts HTTP(S) URLs, classifies loopback/wildcard hosts (`localhost`, `127.0.0.1`, `0.0.0.0`, `::1`, `*.localhost`) as `isLocalService`, and builds a rewritten `tailscaleURL` using `machine.effectiveTailscaleHost`.
  - `ImagePathDetector`: extracts absolute (`/a/b.png`), home-relative (`~/a/b.png`), and cwd-relative (`./output/frame.png`, `dir/img.webp`) paths (ignoring HTTP image URLs) and normalizes them against `effectiveCwd` and `remoteHomeDir`.

## 4. Media & In-App Browser Feedback Loops

### SFTP Media (`Sonde/Sources/Media/`)
- **Upload**: `ImageUploadEncoder` optionally resizes to 1600px longest edge JPEG (quality `0.82`, toggled via `@AppStorage("sonde.compressUploads")`).
  - Photo picker & clipboard paste upload to `machine.remoteUploadDir` (default `/tmp/sonde-uploads`) and stage as removable chips (`pendingAttachments`) prepended when the user hits Send.
  - Browser screenshots upload and insert/submit immediately with a prompt prefix.
- **Download / Lightbox (`RemoteImageLightboxView`)**: expands `~/` using cached `remoteHomeDir` (or SFTP `getRealPath(".")`), enforces a `25 MB` max size guard, and renders in `ZoomableImageView` with Save to Photos and `ShareLink`.

### Local Port Forwarding & Built-In Browser (`LocalPortForwarder.swift`, `InAppBrowserSheet.swift`)
- When opening a loopback link (`isLocalService == true`), `SSHConnectionManager.ensureLocalTunnel` binds an ephemeral local NIO `ServerBootstrap` listener on `127.0.0.1:0` and bridges every accepted socket bidirectionally to Citadel's `createDirectTCPIPChannel(targetHost: "127.0.0.1", targetPort: remotePort)`.
- `InAppBrowserSheet` rewrites the URL to `http://127.0.0.1:<localPort>` for iOS 26 `WebView(page)`, while preserving the original `displayHostPort` and `tailscaleURL` for Copy / Open in Safari.
- **Agent feedback actions**:
  - Screenshot capture via `WebPage.exported(as: .image(...))` → SFTP upload → send to active agent.
  - JS console/error capture via `page.callJavaScript(...)` (injects `window.__sondeConsoleHooked` capturing `console.error`, `console.warn`, `window.error`, `unhandledrejection`) → send formatted report to active agent.

### Storage tiers (`Sonde/Sources/Cache/`)

| Tier | Holds | Rules |
| --- | --- | --- |
| Memory (`SessionContentCache`, `ReaderViewState`) | blocks, reading position, expanded cards | 8 sessions LRU; first frame on revisit; recents warmed at launch |
| Disk, Caches (`ProtectedDiskStore` 40 MB, `RemoteFileCache` 300 MB) | raw session text, remote files | `.completeFileProtection`, LRU, one directory per machine, cleared from SETUP and on machine deletion; session text can be turned off |
| Remote | conditional reads | nothing transferred when the checksum matches |
| Drafts, Application Support (`DraftStore`) | unsent text + staged attachment copies | not cache: survives clearing; 30 days |

- A session record carries an identity (`agent_session` value, else `terminal_id`); a different conversation in the same pane invalidates it.
- `SessionContentState`: `.cached` content is shown without interactive panels, live modals or spinners (`CachedSessionPresentation`). Key presses are refused until live content arrives; a prompt first syncs, and is handed back to the composer when the host is unreachable or the agent turns out to be waiting for a choice.
- Remote files are revalidated by size + mtime on every open (agents overwrite screenshots in place); offline falls back to the last copy; a deleted file is never served from cache.
- Prefetch: after a FEED refresh, blocked agents then recent sessions (max 3, foreground only, off in Low Power Mode, never the session on screen).

### Attachments (`Sonde/Sources/Media/`)
- **Outgoing** (`AttachmentQueue`): photos + videos (10 at once), any file, pasteboard image/PDF/long text. Copied into the draft outbox first, uploaded two at a time by pipelined SFTP (`SFTPTransfer`, 12 × 32 KB in flight) under collision-free unquoted-safe names, 200 MB cap, retry/remove/preview per chip. A partial upload is removed from the host. Chips stay recoverable until the prompt has been delivered.
- **Incoming** (`RemoteFileDetector` → `ArtifactsSheet` → `RemoteFilePreviewView`): images, PDF/Office/CSV, media, archives, text. Text/Markdown/CSV and images use native viewers; everything else Quick Look. Over 25 MB asks first. Source files have their own cap so they cannot crowd out deliverables.

## 5. Per-CLI Slash Command Catalog (`SlashCommandCatalog.swift`)

`AgentCLIProfile.detect(from:)` resolves the active agent CLI (`agy` / Antigravity, `claude`, `codex`, `grok`, `gemini`, or `generic`) from `agent.agent` (or pane label) and serves tailored slash command suggestions in the composer tray.

## 6. Unit Test Invariants (`Sonde/Tests/SondeTests.swift`)

Swift Testing (`@Suite("Sonde Core Logic")`) guards observable invariants without requiring live SSH:
- Herdr 0.9.5 snapshot envelope decoding & lenient unknown-status fallback.
- Combined `$HOME` + `herdr api snapshot` output parsing (both Herdr and SSH-only hosts).
- ANSI stripping, loopback link detection, and Tailscale MagicDNS URL rewriting.
- Absolute / home-relative / cwd-relative image path detection & HTTP URL exclusion.
- RFC 8709 OpenSSH Ed25519 wire public key encoding and `ShellEscaping.quote`.
- `TerminalWheelAccumulator` delta-to-tick conversion & remainder carry.
- `ReaderFormatter` reflow, bottom TUI chrome stripping, middle-dot bullets, wrapped POSIX paths, content-stable block IDs across scroll, and transient `Tip:` filtering vs real box-drawing tables.
- `ReaderInlineStyler` single-tilde escaping (no accidental strikethrough on `~/...` paths) and `ReaderCodeHighlighter` language detection.
- `SlashCommandCatalog` per-CLI routing and dismissal once arguments begin.
