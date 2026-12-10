# Sonde Product Strategy & Post-Herdr Evolution

> Recorded: 2026-12-09. Captures product positioning, open-source differentiation, analysis of multi-agent orchestration vs. autonomous/verification-first engineering, and the post-Herdr `sonded` v2 direction.
>
> Epistemic discipline: **Facts** reflect verified local/runtime measurements or dated public sources; **Judgments** and **Hypotheses** remain revisable as real usage evolves.

---

## 1. Current Baseline (Facts, 2026-12-09)

- **Transport & Speed (Plan A shipped in Build 21)**:
  - Go Edge Agent `sonded` (~6.6 MB static binary, zero external runtime dependencies) runs on macOS (`LaunchAgent`) and Linux / Windows WSL (`systemd --user`), cross-built for `darwin/arm64`, `linux/amd64`, and `linux/arm64`.
  - Uses TLS 1.3 (ECDSA P-256 self-signed + TOFU pinning), zero-extra-RTT Ed25519 request signing verified against `~/.ssh/authorized_keys`, HTTP/2 file transfer/upload/tunneling, WebSocket push/delta updates, native `creack/pty`, and Happy Eyeballs multi-endpoint racing (LAN/WireGuard first, Tailscale fallback) with SSH fallback.
  - Verified on physical iPhone over cellular + WireGuard (`EDGE · 112ms`) after fixing iOS ATS blocking Tailscale CGNAT (`-9802`).
- **Observed Bottleneck & Ceiling**:
  - Coupling to **Herdr** creates high adoption friction for open-source users and causes TUI scraping fragility (e.g., `herdr pane read` + `agy` TUI swallowing large Markdown table replies into blank lines; `ReaderFormatter` row-merging on divider-less Unicode box tables).
  - Major local coding CLIs already expose structured headless interfaces: `agy` (`agy acp --stdio`), `claude` (`--print --output-format stream-json` + `~/.claude/projects/`), and `codex` (`codex app-server` + `~/.codex/sessions/`), plus `tmux`.

---

## 2. Open-Source Positioning & Wedge (Judgments)

Goal: evolve Sonde into a high-reputation open-source native iOS app.

### Core Differentiation
1. **Zero-Cloud P2P Private Compute**: No hosted relay or SaaS account. Directly connects iPhone to personal machines (Mac, Linux, Windows/WSL, home GPU rigs) over LAN / WireGuard / Tailscale with a single ~6 MB `sonded` binary and automatic SSH fallback.
2. **Teenage Engineering Hardware Instrument Aesthetics**: OP-1 / OP-XY industrial design language positioned as a **Pocket Ops Deck / telemetry console** rather than a generic chat-bubble wrapper or shrunk desktop IDE.
3. **Mobile Last-Mile Verification Loop**: Native `localhost` tunnel WebView preview (`WebView` + `WebPage`), screenshot & JS console feedback back to the agent, native image/video/PDF artifact inspection, and lightweight diff/approval ergonomics.

### Explicit Non-Goals
- Do **not** compete head-on with heavy desktop ADEs (e.g., Orca, T3 Code) on centralized multi-agent DAG / fan-out orchestration canvases.
- Do **not** build a heavy proprietary workflow/cron scheduler inside `sonded`.

---

## 3. Cross-Vendor Multi-Agent Orchestration: Signal vs. Noise

### Judgment
- **For an individual power user**: Cross-vendor orchestration on the same task (e.g., wiring Claude + Codex + Gemini into one shared workflow graph) is largely a **transitional artifact / pseudo-need**.
  - **SOTA concentration**: When one model/CLI holds a clear capability lead, power users concentrate ~90% of work on that current SOTA CLI (e.g., `agy`).
  - **Native absorption**: Leading CLIs already build native subagents, swarms, and plan/review loops that share prompt caches, tool schemas, and compaction rules; cross-vendor stitching adds translation tax and context loss.
  - **Real concurrency is vendor-agnostic**: Parallel branches/worktrees and background pipelines hinge on task isolation, status tracking, and verification—not mixing vendors.
- **For an open-source community (hard constraint)**: Supporting **pluggable single backends ("Bring Your Own CLI")** *is* a real requirement.
  - Community subscriptions are split across `Claude Code`, `Codex`, `agy`, etc., and SOTA leadership rotates every 3–6 months.
  - Architecture rule: **One thin `ProviderAdapter` interface supporting multiple CLIs individually; zero cross-vendor orchestration UI.**

### Failure Conditions / Counter-Examples
- Low-frequency adversarial second-opinion review on high-risk code (security, payments, core architecture) and steep cost/capability tiering (cheap batch model vs. frontier decision model) remain valid point use cases, better handled by lightweight command templates than an orchestration canvas.

---

## 4. Shift Toward Automations & Higher-Order Engineering (Lauren Tan / `@poteto` Paradigm)

Inspired by Lauren Tan's (`@poteto`, SpaceX/xAI Grok Bot, `pstack`) late-2026 engineering evolution and the 5-tier engineer abstraction model discussed on 2026-12-09:

### Key Principles Worth Internalizing
1. **Software production system as the engineering object**:
   - Level 1: Write code → Level 2: Direct agents to write code → Level 3: Build autonomous execution & verification environments → Level 4: Continuously improve the production system → Level 5: Reshape organizational collaboration.
2. **Compound engineering judgment into deterministic constraints**:
   - Push recurring corrections down from unstructured text (`AGENTS.md`, `SKILL.md`, ad-hoc chat) into deterministic checks: type systems, illegal-state-unrepresentable models, custom lints, property-based/fuzz/mutation tests, runtime verification, observability, and continuous anti-pattern bots (e.g., `Samwise` pattern).
   - *Evidence before confidence*: a green build does not prove a feature works; agents must supply runtime proof.
3. **"Centralized software factories are planned economies; bet on individual excellence instead"**:
   - **High execution freedom, unified quality standards.**
   - This reinforces Sonde's rejection of centralized multi-agent factory UIs: empower an autonomous individual to run whatever CLI/scripts/automations they choose, while centering mobile review on deterministic verification evidence.

### What This Means for Mobile Tooling (Hypothesis)
- Pure "remote terminal babysitting" (Level 2) loses leverage as workflows become autonomous and asynchronous.
- Yet general chat tools (Slack / Feishu / IM) remain poor at three things even at Level 3–4:
  1. **Evidence Review**: Inspecting interactive `localhost` previews, E2E screenshots/videos, structured test/benchmark results, and concise diff summaries.
  2. **Chief-of-Staff Entry + Exception-First Drill-Down**: Keeping one primary coordinator channel pinned on top while surfacing only blocked approvals, failed checks, or ready deliverables—with one-tap drill-down into the underlying worker context when intervention is needed.
  3. **Personal Private-Compute Fleet**: Giving solo builders and small teams an open-source mobile control plane over their own machines without enterprise cloud sandboxes.

### Reality Checks / Guardrails
- **Non-deterministic domains remain dual-track**: Taste, visual craft, creative exploration, and real-device/cellular physics (as proved by Sonde Build 20's real-device ATS `-9802` failure) cannot be fully captured by static checks. Future workflow is **dual-track**: asynchronous evidence-backed automations alongside high-frequency direct SOTA CLI dialogue.
- **Open-source cold-start paradox**: Most developers today are still at Level 1–2. Sonde must win initial adoption via **zero-friction setup, blazing speed, and industrial craft** for everyday remote CLI sessions, while quietly baking Level 3–4 primitives (`Run`, `Evidence`, `Artifact`, `Approval`) into the underlying protocol.

---

## 5. Post-Herdr Roadmap (`sonded` v2 Draft)

### Phase 0 — Headless CLI Protocol Probe (Prerequisite)
- Empirically verify exact NDJSON framing, session resume, cancellation, and permission/approval flows for:
  - `agy --input-format stream-json --output-format stream-json` (+ `transcript.jsonl`)
  - `claude --print --input-format stream-json --output-format stream-json`
  - `codex app-server`
- Decide exact boundary between native structured stream adapters and `tmux`/PTY fallback.

### Phase 1 — Herdr-Free Core Runtime
- Extend `sonded` to manage sessions directly via pluggable `ProviderAdapter` (`agy`, `claude`, `codex`, `tmux`/PTY), keeping `herdr` as an optional legacy adapter rather than a hard requirement.
- Replace scraped TUI table/reply heuristics with native structured events (messages, tool calls, diffs, thinking, approvals) for supported CLIs, eliminating TUI reply-swallowing and table-reflow bugs.

### Phase 2 — Automation Runs & Evidence Primitives
- Keep `sonded` scheduler-agnostic: expose a minimal local ingestion interface (HTTP hook + CLI wrapper) so any external automation (`cron`, `launchd`, CLI schedules, CI scripts, personal anti-pattern bots) can report into Sonde.
- Promote first-class objects in protocol & UI:
  - **Run**: background/scheduled execution with status, duration, machine, and optional drill-down session handle.
  - **Evidence / Artifact Bundle**: structured check pass/fail summary, preview URLs (`localhost` tunnelable), screenshots/videos/PDFs, and diff stats.
  - **Approval / Exception Feed**: exception-first `01 FEED` surfacing blocked/failed/ready items while collapsing routine silent passes; optional pinned Chief-of-Staff channel.

---

## 6. Known Follow-Up Items (Captured 2026-12-09)

- `Collie/Sources/Models/ReaderFormatter.swift`: fix adjacent row merging on divider-less `agy` Unicode box tables.
- `Collie/Sources/UI/MachinesView.swift` (`MachineEditorSheet.saveProfile()`): invalidate/re-race existing Edge connection immediately after editing `lanHost`/`edgePort`, and consider periodic LAN upgrade when connected via Tailscale.
- Verify `Agent/sonded/dist/sonded-linux-amd64` deployment on Linux / Windows WSL hosts.
