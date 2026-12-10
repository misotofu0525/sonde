# `sonded` v2 Protocol & ProviderAdapter Specification

> Status: Phase 0 probe completed (2026-12-09 on macOS ARM64). Ready for Phase 1 implementation.
>
> Goal: Decouple Sonde from Herdr TUI scraping by running structured headless CLI adapters (`agy`, `codex`, `claude`) plus `tmux`/PTY fallback directly inside `sonded`, while keeping Herdr as an optional legacy adapter and reserving first-class primitives for Phase 2 (`Run`, `Evidence`, `Approval`).

---

## 1. Phase 0 Empirical Probe Findings (Facts, 2026-12-09)

All probes were run on macOS ARM64 against the installed CLI binaries.

### 1.1 `agy` (`1.5.27`) — Primary Target
- **Chosen interface**: `agy acp --stdio` (Agent Client Protocol v1, JSON-RPC 2.0 NDJSON over stdio; also supports `--process-per-session`).
- **Verified capabilities (`initialize`)**:
  - `protocolVersion: 1`
  - `loadSession: true`
  - `promptCapabilities`: `image: true`, `audio: true`, `embeddedContext: true`
  - `sessionCapabilities`: `list`, `load`, `resume`, `close`, `fork`, `additionalDirectories`
- **Verified runtime behavior**:
  - `session/list` returns saved and currently active sessions (including an active TUI conversation) with `sessionId`, `cwd`, `title`, `updatedAt`. Note: `cwd` param was not filtered server-side in probe (returned all 94 sessions); `sonded` must filter/group by `cwd`.
  - `session/new` / `session/load` / `session/resume` return `modes` (`default`, `accept-edits`, `auto`, `plan`), `models` (20 entries), and `configOptions` (`model`, `thought_level`, `mode`), and emit `available_commands_update` with live slash commands/skills.
  - `session/set_config_option` switches `mode` (`auto`, etc.) live and returns updated `configOptions`.
  - `session/prompt` streams `usage_update`, `session_info_update`, `tool_call`, `tool_call_update` (with `kind`, `locations`, `rawInput`, `rawOutput`, and native `content: [{"type":"diff","path","oldText","newText"}]`), `agent_thought_chunk`, and `agent_message_chunk` (raw Markdown—immune to TUI table swallowing and border merging).
  - Server-initiated `session/request_permission` delivers full `toolCall` + `diff` preview + `options` (`allow`/`deny`); replying `{"outcome":{"outcome":"selected","optionId":"allow"}}` resumes execution seamlessly.
  - `session/cancel` notification interrupts an active `sleep 20` command and returns `{"stopReason":"cancelled"}`.
  - `session/load` replays conversation history as structured `user_message_chunk`, `tool_call` (with `rawOutput`/`diff`), and `agent_message_chunk` updates.
- **Unverified edge case (to test in Slice 1A)**: behavior when `agy acp` resumes a conversation that is concurrently open in an interactive desktop `agy` TUI.

### 1.2 `codex` (`codex-cli 0.172.0`)
- **Chosen interface**: `codex app-server --listen stdio://` (official JSON-RPC 2.0 server; full JSON Schema exported via `codex app-server generate-json-schema`).
- **Verified runtime behavior (ephemeral thread probe)**:
  - `initialize` + `initialized`, `account/read`, `model/list`, `thread/list`, `thread/read` (`deprecationNotice`: paginated threads should use `thread/turns/list` + `thread/items/list`).
  - `thread/start` (`cwd`, `ephemeral`, `approvalPolicy`, `sandbox`) + `turn/start` stream `thread/status/changed`, `turn/started`, `item/started`, `item/commandExecution/outputDelta`, `item/agentMessage/delta`, `item/completed`, `thread/tokenUsage/updated`, `account/rateLimits/updated`, `turn/completed`.
  - Server-initiated `item/commandExecution/requestApproval` (plus schema-verified `item/fileChange/requestApproval`, `item/permissions/requestApproval`, `item/tool/requestUserInput`) accepted `{"decision":"accept"}` and completed the turn cleanly.
  - Cancellation/steering methods in schema: `turn/interrupt`, `turn/steer`.

### 1.3 `claude` (`2.1.332 (Claude Code)`)
- **Chosen interface**: `claude -p --input-format stream-json --output-format stream-json --verbose --include-partial-messages --replay-user-messages --permission-prompt-tool stdio`.
- **Verified local control channel**:
  - `control_request` (`subtype: "initialize"`) returns `commands` (123 entries), `models` (14 entries with `supportedEffortLevels`), `current_permission_mode`, `account`, `capabilities`.
  - `control_request` (`set_permission_mode`, `set_model`, `interrupt`) all returned `subtype: "success"`.
  - History discovery: `~/.claude/projects/*/*.jsonl` contains `user`, `assistant`, `ai-title`, `system` records with `text`, `thinking`, `tool_use`, `tool_result` blocks. Background sessions are machine-readable via `claude agents --json`.
- **Unverified edge case (blocked on local auth)**: During Phase 0 probing, the local Claude OAuth token was expired and a local SessionStart hook failed, causing `system:api_retry`. Full live turn streaming + reverse `can_use_tool` approval callback need one live verification run after re-authenticating Claude.

### 1.4 `tmux` (`3.6a`) & LaunchAgent Environment Constraint
- `tmux` is installed and requires zero daemon setup when running shell/TUI fallback sessions; `sonded` v1 already provides native `creack/pty`.
- **Critical ops constraint discovered**: macOS `LaunchAgent` does not inherit interactive shell `PATH` (`~/.local/bin`) or proxy env vars (`http_proxy`/`https_proxy`). `sonded` must resolve a login-shell environment snapshot (plus optional `~/.config/sonde/env.json` override) before spawning any CLI provider.

---

## 2. Architecture Overview

### Core Design Rules
1. **Normalize at the edge (`sonded`), not in iOS**: Each CLI's evolving wire format stays isolated in one Go `ProviderAdapter`. CLI updates require only updating `sonded`, never an App Store / TestFlight release.
2. **One thin adapter interface, zero cross-vendor orchestration**: Each provider owns its own session discovery, turn lifecycle, approvals, and cancellation.
3. **Backward-compatible capability negotiation on `/v1/ws`**: Reuse the existing TLS 1.3 + Ed25519 + Happy Eyeballs WebSocket connection. Server advertises `"protocol": 2` and `"capabilities": ["sessions_v2", "approvals_v2", "runs_v2"]` in `hello`; v1 clients continue working unchanged.
4. **Monotonic `seq` event log per session**: Replace full-pane text checksum scraping with an ordered, append-only event stream (`seq: uint64`) backed by an in-memory ring buffer so reconnects replay cleanly via `since_seq`.
5. **Lazy process lifecycle**:
   - `agy`: single `agy acp --stdio --process-per-session` front process (lazy-started on first request; per-session isolation handled by ACP workers).
   - `codex`: single lazy-started `codex app-server --listen stdio://` multiplexed across threads, idle-reaped after inactivity when no turns are running.
   - `claude`: fast filesystem index over `~/.claude/projects/*/*.jsonl` for listing/history; one `claude -p ... stream-json` subprocess per actively running/open session.
   - `tmux`: CLI inspection + native `creack/pty` attach (`tmux attach -t ...`).
   - `herdr`: optional legacy adapter mounted only when `herdr.sock` is reachable.

---

## 3. Go `ProviderAdapter` Interface

Package layout under `Agent/sonded/internal/`:
- `internal/envsnap/` — Login-shell `PATH` & proxy env loader + `~/.config/sonde/env.json` overrides.
- `internal/session/` — Canonical domain types (`Session`, `Event`, `ApprovalRequest`, `ConfigOption`, `Run`, `EvidenceBundle`), `ProviderAdapter` interface, and `Manager` (registry, event ring buffers, WS fan-out).
- `internal/provider/agy/` — `AgyACPAdapter` (`agy acp --stdio --process-per-session`).
- `internal/provider/codex/` — `CodexAdapter` (`codex app-server --listen stdio://`).
- `internal/provider/claude/` — `ClaudeAdapter` (`stream-json` + `~/.claude/projects` indexer).
- `internal/provider/tmux/` — `TmuxAdapter` (persistent shell sessions over `creack/pty`).
- `internal/herdr/` — Existing optional Herdr adapter (retained for backward compatibility).

```go
type ProviderID string

const (
    ProviderAgy    ProviderID = "agy"
    ProviderCodex  ProviderID = "codex"
    ProviderClaude ProviderID = "claude"
    ProviderTmux   ProviderID = "tmux"
    ProviderHerdr  ProviderID = "herdr"
)

type ProviderCapabilities struct {
    StructuredStream bool `json:"structured_stream"`
    Approvals        bool `json:"approvals"`
    Cancel           bool `json:"cancel"`
    Images           bool `json:"images"`
    Audio            bool `json:"audio"`
    ConfigOptions    bool `json:"config_options"`
    PTYAttach        bool `json:"pty_attach"`
}

type ProviderAdapter interface {
    ID() ProviderID
    Available(ctx context.Context) (bool, string) // available, version or binary path
    Capabilities() ProviderCapabilities

    ListSessions(ctx context.Context, opts ListOptions) ([]SessionSummary, error)
    CreateSession(ctx context.Context, req CreateSessionRequest) (SessionDetail, error)
    OpenSession(ctx context.Context, nativeID string, cwd string, sink EventSink) (SessionDetail, error)
    CloseSession(ctx context.Context, nativeID string) error

    SendPrompt(ctx context.Context, nativeID string, req PromptRequest) error
    CancelTurn(ctx context.Context, nativeID string) error
    RespondApproval(ctx context.Context, nativeID string, approvalID string, optionID string) error
    SetConfig(ctx context.Context, nativeID string, configID string, value string) ([]ConfigOption, error)
}
```

---

## 4. Canonical Domain & Wire Schema (`sessions_v2`)

### 4.1 Session Summary & Detail
- `id`: `"<provider>:<native_id>"` (e.g. `"agy:00000000-0000-4000-8000-000000000001"`)
- `provider`: `"agy" | "codex" | "claude" | "tmux" | "herdr"`
- `native_id`: provider-native UUID/name
- `cwd`: absolute working directory
- `title`: display title (auto-updated from `session_info_update` / `ai-title` / `preview`)
- `status`: `"idle" | "working" | "blocked" | "done" | "error"`
- `model`, `mode`, `effort`: current active values
- `pending_approvals`: `[]ApprovalRequest` (non-empty forces `status = "blocked"`)
- `usage`: `{used_tokens, context_window, input_tokens, output_tokens, cached_tokens}`
- `config_options`: `[]ConfigOption` (`id`, `name`, `category`, `current_value`, `options: [{value, name}]`)
- `commands`: `[]SlashCommand` (`name`, `description`, `argument_hint`)
- `updated_at`: RFC 3339 timestamp
- `capabilities`: `ProviderCapabilities`

### 4.2 Ordered Session Events (`Event`)
Every event carries `{session_id, seq, timestamp, type, payload}`:
- `user_message`: `{item_id, text, attachments?: [{kind, path, mime}]}`
- `thinking_delta` / `thinking`: `{item_id, delta?, text?}`
- `assistant_delta` / `assistant_message`: `{item_id, delta?, text?}` (raw Markdown)
- `tool_call`: `{call_id, kind: "read"|"edit"|"execute"|"search"|"mcp"|"other", name, title, status: "pending"|"in_progress"|"completed"|"failed", input?, output?, locations?: [string], diff?: {path, old_text, new_text}}`
- `approval_requested`: `{approval_id, call_id?, kind, title, detail?, command_preview?, diff?: {path, old_text, new_text}, options: [{id, label, kind: "allow_once"|"allow_always"|"reject_once"|"other"}]}`
- `approval_resolved`: `{approval_id, selected_option_id, outcome}`
- `usage_updated`: `{used_tokens, context_window, input_tokens?, output_tokens?, cached_tokens?}`
- `session_meta`: `{title?, status?, config_options?, commands?}`
- `turn_completed`: `{stop_reason: "end_turn"|"cancelled"|"error", error?}`
- `evidence_attached` *(Phase 2 hook-ready)*: `{run_id?, title, status: "pass"|"fail"|"info", checks?: [{name, passed, summary}], preview_urls?: [string], artifacts?: [{path, kind, label}], diff_summary?: string}`

### 4.3 WebSocket Client → Server Messages (v2)
- `v2_list_sessions`: `{req_id, provider?, cwd?, limit?}` → `rpc_response` with `{providers: [...], sessions: [...]}`
- `v2_create_session`: `{req_id, provider, cwd, model?, mode?}` → `rpc_response` with `{session}`
- `v2_subscribe_session`: `{req_id, session_id, cwd?, since_seq?}` → `rpc_response` with `{session, snapshot_seq, events: [...]}` + live pushes (`type: "v2_event"`)
- `v2_unsubscribe_session`: `{session_id}`
- `v2_send_prompt`: `{req_id, session_id, text, attachments?: [{kind, path, mime}]}` → `rpc_response`
- `v2_cancel_turn`: `{req_id, session_id}` → `rpc_response`
- `v2_respond_approval`: `{req_id, session_id, approval_id, option_id}` → `rpc_response`
- `v2_set_config`: `{req_id, session_id, config_id, value}` → `rpc_response` with `{config_options}`

### 4.4 Server → Client Push Messages (v2)
- `v2_sessions_changed`: pushed whenever any session's status, title, or pending approval set changes (replaces 15s polling for Feed badges).
- `v2_event`: `{session_id, event}` pushed immediately on every provider event.

### 4.5 Mapping to Existing iOS `ReaderBlock` UI (Zero Chrome Rewrite)
| `sonded` v2 Event | Existing Sonde TE `ReaderBlock` |
| --- | --- |
| `user_message` | `.userPrompt` |
| `assistant_message` (Markdown) | Existing Markdown block parser → `.heading`, `.paragraph`, `.bulletItem`, `.blockquote`, `.codeBlock`, `.table` |
| `thinking` | Collapsible `.statusGroup` / thinking block |
| `tool_call` (with `diff`) | `.fileChange` (native old/new diff card) |
| `tool_call` (execute/read/search/mcp) | `.statusGroup` (live `in_progress` → `completed` step + expandable output) |
| `approval_requested` | `.interactivePanel(kind: .approval)` wired directly to `v2_respond_approval` (no simulated keystrokes!) |
| `usage_updated` | Top telemetry bar / `.metricPanel` |
| `evidence_attached` | `.systemEvent` / Artifacts & Preview sheet entries |

---

## 5. Phase 1 Delivery Slices

### Slice 1A — `sonded` v2 Core + `AgyACPAdapter` (First Vertical Slice)
- Build `internal/envsnap`, `internal/session` (`Manager`, ring buffers, canonical events), and `internal/provider/agy` (`AgyACPAdapter` using `agy acp --stdio --process-per-session`).
- Wire `v2_*` handlers into `internal/server/server.go` alongside existing v1/Herdr endpoints.
- Verify with Go unit tests (`go test -race ./...`) + a live integration test against local `agy acp` (including `session/new`, `session/prompt`, `session/request_permission`, `diff` extraction, `session/cancel`, and `session/load`).
- Explicitly probe concurrent desktop-TUI + ACP behavior on the same `sessionId` and codify safe handling (read-only vs explicit takeover).

### Slice 1B — iOS Native v2 Session Support
- Extend `SondeEdgeClient` and `SSHConnectionManager` to negotiate `sessions_v2` and cache v2 session lists alongside optional Herdr snapshots.
- Add `TerminalSessionTarget.edgeSession(...)` and a deterministic `StructuredSessionReducer` mapping `Event[]` → `ReaderBlock[]` with stable IDs and native `v2_respond_approval`, `v2_cancel_turn`, `v2_set_config`, and dynamic slash commands.
- Surface native sessions in `01 FEED` and `02 NODES` (with "+ NEW SESSION" picker for `agy` / `codex` / `claude` / `tmux` without requiring Herdr).
- Add Swift Testing unit tests for reducer stability, diff/approval mapping, and reconnect `since_seq` deduplication.

### Slice 1C — `CodexAdapter`, `ClaudeAdapter`, `TmuxAdapter`
- Implement `internal/provider/codex` (`codex app-server --listen stdio://`), `internal/provider/claude` (`stream-json` + `~/.claude/projects` indexer), and `internal/provider/tmux`.
- Re-verify `ClaudeAdapter` live end-to-end once local Claude auth is refreshed.
- Prepare open-source single-command install (`curl ... | sh` / `brew install`) with zero Herdr prerequisite.
