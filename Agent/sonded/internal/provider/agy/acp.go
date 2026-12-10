package agy

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"mime"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/misotofu/sonde/sonded/internal/envsnap"
	"github.com/misotofu/sonde/sonded/internal/session"
)

const maxInlineAttachmentBytes = 12 * 1024 * 1024

// ACPAdapter implements session.ProviderAdapter using `agy acp --stdio --process-per-session`.
type ACPAdapter struct {
	env    *envsnap.Snapshot
	bin    string
	extra  []string // optional extra flags (used in tests)
	home   string

	procMu sync.Mutex
	proc   *acpProcess

	stateMu        sync.Mutex
	sinks          map[string]session.EventSink
	segments       map[string]*segmentTracker
	activeTurns    map[string]bool
	pendingPerms   map[string]pendingPermission
	skipPerms      map[string]bool
	lastConfigOpts map[string][]session.ConfigOption
	permSeq        atomic.Uint64
	itemSeq        atomic.Uint64
}

type pendingPermission struct {
	nativeID string
	rpcID    json.RawMessage
	options  []session.ApprovalOption
}

type segmentTracker struct {
	lastKind string
	itemID   string
}

type acpProcess struct {
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	stdout *bufio.Reader
	stderr io.ReadCloser

	writeMu sync.Mutex

	rpcMu   sync.Mutex
	nextID  uint64
	pending map[string]chan rpcResult
	closed  bool
	doneCh  chan struct{}
}

type rpcResult struct {
	result json.RawMessage
	err    error
}

type rpcEnvelope struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *rpcErrorObj    `json:"error,omitempty"`
}

type rpcErrorObj struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

func NewACPAdapter(env *envsnap.Snapshot, explicitBin string) *ACPAdapter {
	home, _ := os.UserHomeDir()
	bin := strings.TrimSpace(explicitBin)
	if bin == "" && env != nil {
		if found, err := env.LookPath("agy"); err == nil {
			bin = found
		}
	}
	return &ACPAdapter{
		env:            env,
		bin:            bin,
		home:           home,
		sinks:          make(map[string]session.EventSink),
		segments:       make(map[string]*segmentTracker),
		activeTurns:    make(map[string]bool),
		pendingPerms:   make(map[string]pendingPermission),
		skipPerms:      make(map[string]bool),
		lastConfigOpts: make(map[string][]session.ConfigOption),
	}
}

// NewCustomACPAdapter lets unit tests inject a mock command (e.g. a helper Go test binary).
func NewCustomACPAdapter(env *envsnap.Snapshot, bin string, extraArgs ...string) *ACPAdapter {
	a := NewACPAdapter(env, bin)
	a.extra = append([]string(nil), extraArgs...)
	return a
}

func (a *ACPAdapter) ID() session.ProviderID {
	return session.ProviderAgy
}

func (a *ACPAdapter) Available(_ context.Context) (bool, string) {
	if a.bin == "" {
		return false, ""
	}
	if _, err := os.Stat(a.bin); err != nil {
		return false, ""
	}
	return true, a.bin
}

func (a *ACPAdapter) Capabilities() session.ProviderCapabilities {
	return session.ProviderCapabilities{
		StructuredStream: true,
		Approvals:        true,
		Cancel:           true,
		Images:           true,
		Audio:            true,
		ConfigOptions:    true,
		PTYAttach:        false,
	}
}

func (a *ACPAdapter) ensureProcess(ctx context.Context) (*acpProcess, error) {
	a.procMu.Lock()
	defer a.procMu.Unlock()

	if a.proc != nil {
		select {
		case <-a.proc.doneCh:
			a.proc = nil
		default:
			return a.proc, nil
		}
	}

	if a.bin == "" {
		return nil, errors.New("agy binary not found")
	}

	var args []string
	if len(a.extra) > 0 {
		args = append(args, a.extra...)
	} else {
		args = []string{"acp", "--stdio", "--process-per-session"}
	}

	cmd := exec.Command(a.bin, args...)
	if a.home != "" {
		cmd.Dir = a.home
	}
	if a.env != nil {
		cmd.Env = a.env.Environ()
	}

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, fmt.Errorf("agy acp stdin pipe: %w", err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, fmt.Errorf("agy acp stdout pipe: %w", err)
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		return nil, fmt.Errorf("agy acp stderr pipe: %w", err)
	}

	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("start agy acp: %w", err)
	}

	proc := &acpProcess{
		cmd:     cmd,
		stdin:   stdin,
		stdout:  bufio.NewReaderSize(stdout, 256*1024),
		stderr:  stderr,
		pending: make(map[string]chan rpcResult),
		doneCh:  make(chan struct{}),
	}

	go a.readLoop(proc)
	go a.drainStderr(proc)

	initCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	_, err = proc.call(initCtx, "initialize", map[string]any{
		"protocolVersion": 1,
		"clientCapabilities": map[string]any{
			"fs":       map[string]any{"readTextFile": false, "writeTextFile": false},
			"terminal": false,
		},
		"clientInfo": map[string]any{
			"name":    "sonded",
			"version": "0.2.0",
		},
	})
	if err != nil {
		proc.kill()
		return nil, fmt.Errorf("agy acp initialize: %w", err)
	}

	a.proc = proc
	return proc, nil
}

func (a *ACPAdapter) Shutdown() error {
	a.procMu.Lock()
	proc := a.proc
	a.proc = nil
	a.procMu.Unlock()
	if proc != nil {
		proc.kill()
	}
	return nil
}

func (p *acpProcess) kill() {
	p.writeMu.Lock()
	_ = p.stdin.Close()
	p.writeMu.Unlock()
	if p.cmd != nil && p.cmd.Process != nil {
		_ = p.cmd.Process.Kill()
	}
}

func (p *acpProcess) writeLine(v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	raw = append(raw, '\n')
	p.writeMu.Lock()
	defer p.writeMu.Unlock()
	_, err = p.stdin.Write(raw)
	return err
}

func (p *acpProcess) call(ctx context.Context, method string, params any) (json.RawMessage, error) {
	p.rpcMu.Lock()
	if p.closed {
		p.rpcMu.Unlock()
		return nil, errors.New("agy acp process closed")
	}
	p.nextID++
	idNum := p.nextID
	idKey := strconv.FormatUint(idNum, 10)
	ch := make(chan rpcResult, 1)
	p.pending[idKey] = ch
	p.rpcMu.Unlock()

	err := p.writeLine(map[string]any{
		"jsonrpc": "2.0",
		"id":      idNum,
		"method":  method,
		"params":  params,
	})
	if err != nil {
		p.rpcMu.Lock()
		delete(p.pending, idKey)
		p.rpcMu.Unlock()
		return nil, err
	}

	select {
	case <-ctx.Done():
		p.rpcMu.Lock()
		delete(p.pending, idKey)
		p.rpcMu.Unlock()
		return nil, ctx.Err()
	case res := <-ch:
		return res.result, res.err
	}
}

func (p *acpProcess) notify(method string, params any) error {
	return p.writeLine(map[string]any{
		"jsonrpc": "2.0",
		"method":  method,
		"params":  params,
	})
}

func (p *acpProcess) respondResult(rawID json.RawMessage, result any) error {
	return p.writeLine(map[string]any{
		"jsonrpc": "2.0",
		"id":      rawID,
		"result":  result,
	})
}

func (p *acpProcess) respondError(rawID json.RawMessage, code int, msg string) error {
	return p.writeLine(map[string]any{
		"jsonrpc": "2.0",
		"id":      rawID,
		"error": map[string]any{
			"code":    code,
			"message": msg,
		},
	})
}

func (a *ACPAdapter) drainStderr(proc *acpProcess) {
	r := bufio.NewReader(proc.stderr)
	for {
		line, err := r.ReadString('\n')
		if strings.TrimSpace(line) != "" {
			log.Printf("[agy-acp stderr] %s", strings.TrimSpace(line))
		}
		if err != nil {
			return
		}
	}
}

func (a *ACPAdapter) readLoop(proc *acpProcess) {
	defer func() {
		_ = proc.cmd.Wait()
		proc.rpcMu.Lock()
		proc.closed = true
		for id, ch := range proc.pending {
			ch <- rpcResult{err: errors.New("agy acp process exited unexpectedly")}
			delete(proc.pending, id)
		}
		proc.rpcMu.Unlock()
		close(proc.doneCh)

		// Fail any active turns and clear pending approvals tied to this dead process.
		a.stateMu.Lock()
		active := make([]string, 0, len(a.activeTurns))
		for sid := range a.activeTurns {
			active = append(active, sid)
		}
		a.activeTurns = make(map[string]bool)
		a.pendingPerms = make(map[string]pendingPermission)
		sinks := make(map[string]session.EventSink, len(active))
		for _, sid := range active {
			if s, ok := a.sinks[sid]; ok {
				sinks[sid] = s
			}
		}
		a.stateMu.Unlock()

		for _, s := range sinks {
			s(session.EventTurnCompleted, session.TurnCompletedPayload{
				StopReason: "error",
				Error:      "agy acp worker exited",
			})
		}
	}()

	for {
		line, err := proc.stdout.ReadBytes('\n')
		if len(line) > 0 {
			trimmed := bytes.TrimSpace(line)
			if len(trimmed) > 0 {
				a.handleFrame(proc, trimmed)
			}
		}
		if err != nil {
			return
		}
	}
}

func normalizeRPCIDKey(raw json.RawMessage) string {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return ""
	}
	var s string
	if err := json.Unmarshal(trimmed, &s); err == nil {
		return s
	}
	return string(trimmed)
}

func (a *ACPAdapter) handleFrame(proc *acpProcess, raw []byte) {
	var env rpcEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		log.Printf("[agy-acp] invalid json frame: %v", err)
		return
	}

	hasID := len(bytes.TrimSpace(env.ID)) > 0 && string(bytes.TrimSpace(env.ID)) != "null"
	hasMethod := env.Method != ""

	switch {
	case hasMethod && hasID:
		// Server-initiated JSON-RPC request (e.g. session/request_permission).
		a.handleServerRequest(proc, env)
	case hasMethod && !hasID:
		// Notification (e.g. session/update).
		if env.Method == "session/update" {
			a.handleSessionUpdate(env.Params)
		}
	case hasID && !hasMethod:
		// Response to one of our outgoing RPC calls.
		key := normalizeRPCIDKey(env.ID)
		proc.rpcMu.Lock()
		ch := proc.pending[key]
		delete(proc.pending, key)
		proc.rpcMu.Unlock()
		if ch != nil {
			if env.Error != nil {
				ch <- rpcResult{err: fmt.Errorf("acp rpc error %d: %s", env.Error.Code, env.Error.Message)}
			} else {
				ch <- rpcResult{result: env.Result}
			}
		}
	}
}

func (a *ACPAdapter) handleServerRequest(proc *acpProcess, env rpcEnvelope) {
	if env.Method != "session/request_permission" {
		_ = proc.respondError(env.ID, -32601, "unsupported client method: "+env.Method)
		return
	}

	var params struct {
		SessionID string          `json:"sessionId"`
		ToolCall  acpToolCallData `json:"toolCall"`
		Options   []struct {
			OptionID string `json:"optionId"`
			Name     string `json:"name"`
			Kind     string `json:"kind"`
		} `json:"options"`
	}
	if err := json.Unmarshal(env.Params, &params); err != nil {
		_ = proc.respondError(env.ID, -32602, "invalid permission params: "+err.Error())
		return
	}

	approvalID := fmt.Sprintf("perm-%d", a.permSeq.Add(1))
	opts := make([]session.ApprovalOption, 0, len(params.Options))
	for _, o := range params.Options {
		label := o.Name
		if label == "" {
			label = o.OptionID
		}
		opts = append(opts, session.ApprovalOption{
			ID:    o.OptionID,
			Label: label,
			Kind:  o.Kind,
		})
	}

	req := session.ApprovalRequest{
		ApprovalID:     approvalID,
		CallID:         params.ToolCall.ToolCallID,
		Kind:           params.ToolCall.Kind,
		Title:          firstNonEmpty(params.ToolCall.Title, params.ToolCall.Name, "Permission Required"),
		CommandPreview: extractCommandPreview(params.ToolCall.RawInput, params.ToolCall.Args),
		Diff:           extractFirstDiff(params.ToolCall.Content),
		Options:        opts,
		CreatedAt:      time.Now().UTC(),
	}

	a.stateMu.Lock()
	skip := a.skipPerms[params.SessionID]
	sink := a.sinks[params.SessionID]
	if skip {
		if chosenID := chooseAutoApproveOption(opts); chosenID != "" {
			a.stateMu.Unlock()
			result := map[string]any{
				"outcome": map[string]any{
					"outcome":  "selected",
					"optionId": chosenID,
				},
			}
			if err := proc.respondResult(env.ID, result); err != nil {
				log.Printf("[agy-acp] auto-approve respond failed for %s: %v", params.SessionID, err)
				return
			}
			log.Printf("[agy-acp] auto-approved permission %s (%s) for session %s with option %q", approvalID, req.Title, params.SessionID, chosenID)
			if sink != nil {
				sink(session.EventApprovalResolved, session.ApprovalResolvedPayload{
					ApprovalID:       approvalID,
					SelectedOptionID: chosenID,
					Outcome:          "auto_approved",
				})
			}
			return
		}
	}
	a.pendingPerms[approvalID] = pendingPermission{
		nativeID: params.SessionID,
		rpcID:    append(json.RawMessage(nil), env.ID...),
		options:  opts,
	}
	a.stateMu.Unlock()

	if sink != nil {
		sink(session.EventApprovalRequested, req)
	}
}

type acpToolCallData struct {
	SessionUpdate string            `json:"sessionUpdate"`
	ToolCallID    string            `json:"toolCallId"`
	Name          string            `json:"name"`
	Kind          string            `json:"kind"`
	Title         string            `json:"title"`
	Status        string            `json:"status"`
	Args          json.RawMessage   `json:"args"`
	RawInput      json.RawMessage   `json:"rawInput"`
	RawOutput     json.RawMessage   `json:"rawOutput"`
	Locations     []struct {
		Path string `json:"path"`
	} `json:"locations"`
	Content []acpContentBlock `json:"content"`
}

type acpContentBlock struct {
	Type    string `json:"type"`
	Path    string `json:"path"`
	OldText string `json:"oldText"`
	NewText string `json:"newText"`
	Text    string `json:"text"`
	Content *struct {
		Type string `json:"type"`
		Text string `json:"text"`
	} `json:"content"`
}

func (a *ACPAdapter) handleSessionUpdate(rawParams json.RawMessage) {
	var wrapper struct {
		SessionID string          `json:"sessionId"`
		Update    json.RawMessage `json:"update"`
	}
	if err := json.Unmarshal(rawParams, &wrapper); err != nil || wrapper.SessionID == "" {
		return
	}

	a.stateMu.Lock()
	sink := a.sinks[wrapper.SessionID]
	seg := a.segments[wrapper.SessionID]
	if seg == nil {
		seg = &segmentTracker{}
		a.segments[wrapper.SessionID] = seg
	}
	a.stateMu.Unlock()

	if sink == nil {
		return
	}

	var kindProbe struct {
		SessionUpdate string `json:"sessionUpdate"`
	}
	if err := json.Unmarshal(wrapper.Update, &kindProbe); err != nil {
		return
	}

	switch kindProbe.SessionUpdate {
	case "user_message_chunk":
		text := extractChunkText(wrapper.Update)
		if text == "" {
			return
		}
		itemID := a.segmentItemID(wrapper.SessionID, "user")
		sink(session.EventUserMessage, session.UserMessagePayload{
			ItemID: itemID,
			Text:   text,
		})

	case "agent_message_chunk":
		text := extractChunkText(wrapper.Update)
		if text == "" {
			return
		}
		itemID := a.segmentItemID(wrapper.SessionID, "assistant")
		sink(session.EventAssistantDelta, session.TextChunkPayload{
			ItemID: itemID,
			Delta:  text,
		})

	case "agent_thought_chunk":
		text := extractChunkText(wrapper.Update)
		if text == "" {
			return
		}
		itemID := a.segmentItemID(wrapper.SessionID, "thinking")
		sink(session.EventThinkingDelta, session.TextChunkPayload{
			ItemID: itemID,
			Delta:  text,
		})

	case "tool_call", "tool_call_update":
		a.resetSegment(wrapper.SessionID)
		var tc acpToolCallData
		if err := json.Unmarshal(wrapper.Update, &tc); err != nil {
			return
		}
		locs := make([]string, 0, len(tc.Locations))
		for _, l := range tc.Locations {
			if l.Path != "" {
				locs = append(locs, l.Path)
			}
		}
		sink(session.EventToolCall, session.ToolCallPayload{
			CallID:    tc.ToolCallID,
			Kind:      tc.Kind,
			Name:      tc.Name,
			Title:     firstNonEmpty(tc.Title, tc.Name),
			Status:    tc.Status,
			Input:     compactRawJSON(firstNonEmptyBytes(tc.RawInput, tc.Args), 2048),
			Output:    extractToolOutput(tc.Content, tc.RawOutput),
			Locations: locs,
			Diff:      extractFirstDiff(tc.Content),
		})

	case "usage_update":
		var u struct {
			Used int64 `json:"used"`
			Size int64 `json:"size"`
		}
		if err := json.Unmarshal(wrapper.Update, &u); err == nil {
			sink(session.EventUsageUpdated, session.Usage{
				UsedTokens:    u.Used,
				ContextWindow: u.Size,
			})
		}

	case "session_info_update":
		var info struct {
			Title string `json:"title"`
		}
		if err := json.Unmarshal(wrapper.Update, &info); err == nil && info.Title != "" {
			t := info.Title
			sink(session.EventSessionMeta, session.SessionMetaPayload{Title: &t})
		}

	case "available_commands_update":
		var cmds struct {
			AvailableCommands []struct {
				Name        string `json:"name"`
				Description string `json:"description"`
				Input       *struct {
					Hint string `json:"hint"`
				} `json:"input"`
			} `json:"availableCommands"`
		}
		if err := json.Unmarshal(wrapper.Update, &cmds); err == nil {
			out := make([]session.SlashCommand, 0, len(cmds.AvailableCommands))
			for _, c := range cmds.AvailableCommands {
				hint := ""
				if c.Input != nil {
					hint = c.Input.Hint
				}
				out = append(out, session.SlashCommand{
					Name:         c.Name,
					Description:  c.Description,
					ArgumentHint: hint,
				})
			}
			sink(session.EventSessionMeta, session.SessionMetaPayload{Commands: out})
		}

	case "current_mode_update":
		var m struct {
			CurrentModeID string `json:"currentModeId"`
		}
		if err := json.Unmarshal(wrapper.Update, &m); err == nil && m.CurrentModeID != "" {
			mode := m.CurrentModeID
			sink(session.EventSessionMeta, session.SessionMetaPayload{Mode: &mode})
		}

	case "config_option_update":
		var co struct {
			ConfigOptions []acpConfigOption `json:"configOptions"`
		}
		if err := json.Unmarshal(wrapper.Update, &co); err == nil && len(co.ConfigOptions) > 0 {
			base := convertConfigOptions(co.ConfigOptions)
			a.stateMu.Lock()
			a.lastConfigOpts[wrapper.SessionID] = append([]session.ConfigOption(nil), base...)
			skip := a.skipPerms[wrapper.SessionID]
			a.stateMu.Unlock()
			sink(session.EventSessionMeta, session.SessionMetaPayload{
				ConfigOptions: mergeSkipPermissionsOption(base, skip),
			})
		}
	}
}

func (a *ACPAdapter) segmentItemID(nativeID string, kind string) string {
	a.stateMu.Lock()
	defer a.stateMu.Unlock()
	seg := a.segments[nativeID]
	if seg == nil {
		seg = &segmentTracker{}
		a.segments[nativeID] = seg
	}
	if seg.lastKind != kind || seg.itemID == "" {
		seg.lastKind = kind
		seg.itemID = fmt.Sprintf("%s-%d", kind, a.itemSeq.Add(1))
	}
	return seg.itemID
}

func (a *ACPAdapter) resetSegment(nativeID string) {
	a.stateMu.Lock()
	defer a.stateMu.Unlock()
	if seg := a.segments[nativeID]; seg != nil {
		seg.lastKind = ""
		seg.itemID = ""
	}
}

// MARK: - ProviderAdapter methods

func (a *ACPAdapter) ListSessions(ctx context.Context, opts session.ListOptions) ([]session.SessionSummary, error) {
	proc, err := a.ensureProcess(ctx)
	if err != nil {
		return nil, err
	}

	callCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	params := map[string]any{}
	if opts.Cwd != "" {
		params["cwd"] = opts.Cwd
	}
	raw, err := proc.call(callCtx, "session/list", params)
	if err != nil {
		return nil, err
	}

	var resp struct {
		Sessions []struct {
			SessionID string `json:"sessionId"`
			Cwd       string `json:"cwd"`
			Title     string `json:"title"`
			UpdatedAt string `json:"updatedAt"`
		} `json:"sessions"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, fmt.Errorf("decode session/list: %w", err)
	}

	filterCwd := filepath.Clean(strings.TrimSpace(opts.Cwd))
	if filterCwd == "." {
		filterCwd = ""
	}

	out := make([]session.SessionSummary, 0, len(resp.Sessions))
	for _, s := range resp.Sessions {
		if filterCwd != "" && s.Cwd != "" {
			clean := filepath.Clean(s.Cwd)
			if clean != filterCwd && !strings.HasPrefix(clean, filterCwd+string(os.PathSeparator)) {
				continue
			}
		}
		ts, _ := time.Parse(time.RFC3339, s.UpdatedAt)
		if ts.IsZero() {
			ts = time.Now().UTC()
		}
		out = append(out, session.SessionSummary{
			ID:           session.FormatSessionID(session.ProviderAgy, s.SessionID),
			Provider:     session.ProviderAgy,
			NativeID:     s.SessionID,
			Cwd:          s.Cwd,
			Title:        s.Title,
			Status:       session.StatusIdle,
			UpdatedAt:    ts,
			Capabilities: a.Capabilities(),
		})
	}
	sort.Slice(out, func(i, j int) bool {
		return out[i].UpdatedAt.After(out[j].UpdatedAt)
	})
	if opts.Limit > 0 && len(out) > opts.Limit {
		out = out[:opts.Limit]
	}
	return out, nil
}

type acpConfigOption struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	Category     string `json:"category"`
	CurrentValue string `json:"currentValue"`
	Options      []struct {
		Value string `json:"value"`
		Name  string `json:"name"`
	} `json:"options"`
}

type acpSessionResult struct {
	SessionID string `json:"sessionId"`
	Modes     *struct {
		CurrentModeID string `json:"currentModeId"`
	} `json:"modes"`
	Models *struct {
		CurrentModelID string `json:"currentModelId"`
	} `json:"models"`
	ConfigOptions []acpConfigOption `json:"configOptions"`
}

func (a *ACPAdapter) CreateSession(ctx context.Context, req session.CreateSessionRequest, sink session.EventSink) (session.SessionDetail, error) {
	proc, err := a.ensureProcess(ctx)
	if err != nil {
		return session.SessionDetail{}, err
	}

	cwd := strings.TrimSpace(req.Cwd)
	if cwd == "" {
		cwd = a.home
	}

	callCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	raw, err := proc.call(callCtx, "session/new", map[string]any{
		"cwd":        cwd,
		"mcpServers": []any{},
	})
	if err != nil {
		return session.SessionDetail{}, err
	}

	var parsed acpSessionResult
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return session.SessionDetail{}, fmt.Errorf("decode session/new: %w", err)
	}

	baseOpts := convertConfigOptions(parsed.ConfigOptions)
	a.stateMu.Lock()
	a.sinks[parsed.SessionID] = sink
	a.segments[parsed.SessionID] = &segmentTracker{}
	a.skipPerms[parsed.SessionID] = req.SkipPermissions
	a.lastConfigOpts[parsed.SessionID] = append([]session.ConfigOption(nil), baseOpts...)
	a.stateMu.Unlock()

	detail := a.buildDetail(parsed, cwd, req.SkipPermissions)

	if req.Model != "" {
		if opts, err := a.SetConfig(ctx, parsed.SessionID, "model", req.Model); err == nil && len(opts) > 0 {
			detail.ConfigOptions = opts
			detail.Model = req.Model
		}
	}
	if req.Mode != "" {
		if opts, err := a.SetConfig(ctx, parsed.SessionID, "mode", req.Mode); err == nil && len(opts) > 0 {
			detail.ConfigOptions = opts
			detail.Mode = req.Mode
		}
	}

	return detail, nil
}

func (a *ACPAdapter) OpenSession(ctx context.Context, nativeID string, cwd string, sink session.EventSink) (session.SessionDetail, error) {
	proc, err := a.ensureProcess(ctx)
	if err != nil {
		return session.SessionDetail{}, err
	}

	if strings.TrimSpace(cwd) == "" {
		cwd = a.home
	}

	// Register sink BEFORE issuing session/load so all replayed history notifications are captured.
	a.stateMu.Lock()
	a.sinks[nativeID] = sink
	a.segments[nativeID] = &segmentTracker{}
	a.stateMu.Unlock()

	callCtx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	raw, err := proc.call(callCtx, "session/load", map[string]any{
		"sessionId":  nativeID,
		"cwd":        cwd,
		"mcpServers": []any{},
	})
	if err != nil {
		a.stateMu.Lock()
		delete(a.sinks, nativeID)
		delete(a.segments, nativeID)
		a.stateMu.Unlock()
		return session.SessionDetail{}, err
	}

	var parsed acpSessionResult
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return session.SessionDetail{}, fmt.Errorf("decode session/load: %w", err)
	}
	if parsed.SessionID == "" {
		parsed.SessionID = nativeID
	}
	baseOpts := convertConfigOptions(parsed.ConfigOptions)
	a.stateMu.Lock()
	a.lastConfigOpts[parsed.SessionID] = append([]session.ConfigOption(nil), baseOpts...)
	skip := a.skipPerms[parsed.SessionID]
	a.stateMu.Unlock()
	return a.buildDetail(parsed, cwd, skip), nil
}

func (a *ACPAdapter) CloseSession(ctx context.Context, nativeID string) error {
	a.stateMu.Lock()
	delete(a.sinks, nativeID)
	delete(a.segments, nativeID)
	delete(a.activeTurns, nativeID)
	delete(a.skipPerms, nativeID)
	delete(a.lastConfigOpts, nativeID)
	for pid, p := range a.pendingPerms {
		if p.nativeID == nativeID {
			delete(a.pendingPerms, pid)
		}
	}
	a.stateMu.Unlock()

	a.procMu.Lock()
	proc := a.proc
	a.procMu.Unlock()
	if proc == nil {
		return nil
	}
	callCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	_, err := proc.call(callCtx, "session/close", map[string]any{"sessionId": nativeID})
	return err
}

func (a *ACPAdapter) SendPrompt(ctx context.Context, nativeID string, req session.PromptRequest) error {
	proc, err := a.ensureProcess(ctx)
	if err != nil {
		return err
	}

	blocks, err := buildACPPromptBlocks(req)
	if err != nil {
		return err
	}
	if len(blocks) == 0 {
		return errors.New("empty prompt")
	}

	a.stateMu.Lock()
	if a.activeTurns[nativeID] {
		a.stateMu.Unlock()
		return errors.New("a turn is already running on this session")
	}
	a.activeTurns[nativeID] = true
	sink := a.sinks[nativeID]
	a.stateMu.Unlock()

	a.resetSegment(nativeID)
	if sink != nil {
		sink(session.EventUserMessage, session.UserMessagePayload{
			ItemID:      a.segmentItemID(nativeID, "user"),
			Text:        req.Text,
			Attachments: req.Attachments,
		})
	}
	a.resetSegment(nativeID)

	// Run session/prompt asynchronously because ACP keeps the RPC open until the turn finishes.
	go func() {
		raw, callErr := proc.call(context.Background(), "session/prompt", map[string]any{
			"sessionId": nativeID,
			"prompt":    blocks,
		})

		a.stateMu.Lock()
		delete(a.activeTurns, nativeID)
		s := a.sinks[nativeID]
		a.stateMu.Unlock()

		if s == nil {
			return
		}
		if callErr != nil {
			s(session.EventTurnCompleted, session.TurnCompletedPayload{
				StopReason: "error",
				Error:      callErr.Error(),
			})
			return
		}

		var resp struct {
			StopReason string `json:"stopReason"`
			Usage      *struct {
				InputTokens      int64 `json:"inputTokens"`
				OutputTokens     int64 `json:"outputTokens"`
				CachedReadTokens int64 `json:"cachedReadTokens"`
				ThoughtTokens    int64 `json:"thoughtTokens"`
			} `json:"usage"`
		}
		_ = json.Unmarshal(raw, &resp)
		var usage *session.Usage
		if resp.Usage != nil {
			usage = &session.Usage{
				InputTokens:   resp.Usage.InputTokens,
				OutputTokens:  resp.Usage.OutputTokens,
				CachedTokens:  resp.Usage.CachedReadTokens,
				ThoughtTokens: resp.Usage.ThoughtTokens,
			}
		}
		stopReason := resp.StopReason
		if stopReason == "" {
			stopReason = "end_turn"
		}
		s(session.EventTurnCompleted, session.TurnCompletedPayload{
			StopReason: stopReason,
			Usage:      usage,
		})
	}()

	return nil
}

func (a *ACPAdapter) CancelTurn(_ context.Context, nativeID string) error {
	a.procMu.Lock()
	proc := a.proc
	a.procMu.Unlock()
	if proc == nil {
		return errors.New("agy acp process not running")
	}
	return proc.notify("session/cancel", map[string]any{
		"sessionId": nativeID,
	})
}

func (a *ACPAdapter) RespondApproval(_ context.Context, nativeID string, approvalID string, optionID string) error {
	a.procMu.Lock()
	proc := a.proc
	a.procMu.Unlock()
	if proc == nil {
		return errors.New("agy acp process not running")
	}

	a.stateMu.Lock()
	perm, ok := a.pendingPerms[approvalID]
	if ok && perm.nativeID != nativeID {
		a.stateMu.Unlock()
		return fmt.Errorf("approval %q does not belong to session %q", approvalID, nativeID)
	}
	if ok {
		delete(a.pendingPerms, approvalID)
	}
	sink := a.sinks[nativeID]
	a.stateMu.Unlock()

	if !ok {
		return fmt.Errorf("approval %q not found or already resolved", approvalID)
	}

	outcome := "selected"
	result := map[string]any{
		"outcome": map[string]any{
			"outcome":  outcome,
			"optionId": optionID,
		},
	}
	if err := proc.respondResult(perm.rpcID, result); err != nil {
		return err
	}
	if sink != nil {
		sink(session.EventApprovalResolved, session.ApprovalResolvedPayload{
			ApprovalID:       approvalID,
			SelectedOptionID: optionID,
			Outcome:          outcome,
		})
	}
	return nil
}

func (a *ACPAdapter) SetConfig(ctx context.Context, nativeID string, configID string, value string) ([]session.ConfigOption, error) {
	if configID == session.ConfigIDSkipPermissions {
		enabled := isTruthyConfigValue(value)
		type pendingToApprove struct {
			id       string
			perm     pendingPermission
			chosenID string
		}
		var toApprove []pendingToApprove

		a.stateMu.Lock()
		a.skipPerms[nativeID] = enabled
		base := append([]session.ConfigOption(nil), a.lastConfigOpts[nativeID]...)
		sink := a.sinks[nativeID]
		if enabled {
			for pid, p := range a.pendingPerms {
				if p.nativeID == nativeID {
					if chosenID := chooseAutoApproveOption(p.options); chosenID != "" {
						toApprove = append(toApprove, pendingToApprove{id: pid, perm: p, chosenID: chosenID})
						delete(a.pendingPerms, pid)
					}
				}
			}
		}
		a.stateMu.Unlock()

		if enabled && len(toApprove) > 0 {
			a.procMu.Lock()
			proc := a.proc
			a.procMu.Unlock()
			if proc != nil {
				for _, item := range toApprove {
					result := map[string]any{
						"outcome": map[string]any{
							"outcome":  "selected",
							"optionId": item.chosenID,
						},
					}
					if err := proc.respondResult(item.perm.rpcID, result); err == nil && sink != nil {
						sink(session.EventApprovalResolved, session.ApprovalResolvedPayload{
							ApprovalID:       item.id,
							SelectedOptionID: item.chosenID,
							Outcome:          "auto_approved",
						})
					}
				}
			}
		}

		return mergeSkipPermissionsOption(base, enabled), nil
	}

	proc, err := a.ensureProcess(ctx)
	if err != nil {
		return nil, err
	}
	callCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	raw, err := proc.call(callCtx, "session/set_config_option", map[string]any{
		"sessionId": nativeID,
		"configId":  configID,
		"value":     value,
	})
	if err != nil {
		return nil, err
	}
	var resp struct {
		ConfigOptions []acpConfigOption `json:"configOptions"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, err
	}
	base := convertConfigOptions(resp.ConfigOptions)
	a.stateMu.Lock()
	a.lastConfigOpts[nativeID] = append([]session.ConfigOption(nil), base...)
	skip := a.skipPerms[nativeID]
	a.stateMu.Unlock()
	return mergeSkipPermissionsOption(base, skip), nil
}

// MARK: - Helpers

func (a *ACPAdapter) buildDetail(parsed acpSessionResult, cwd string, skipPerms bool) session.SessionDetail {
	model := ""
	if parsed.Models != nil {
		model = parsed.Models.CurrentModelID
	}
	mode := ""
	if parsed.Modes != nil {
		mode = parsed.Modes.CurrentModeID
	}
	opts := mergeSkipPermissionsOption(convertConfigOptions(parsed.ConfigOptions), skipPerms)
	for _, o := range opts {
		if o.Category == "model" && model == "" {
			model = o.CurrentValue
		}
		if o.Category == "mode" && mode == "" {
			mode = o.CurrentValue
		}
	}
	return session.SessionDetail{
		SessionSummary: session.SessionSummary{
			ID:              session.FormatSessionID(session.ProviderAgy, parsed.SessionID),
			Provider:        session.ProviderAgy,
			NativeID:        parsed.SessionID,
			Cwd:             cwd,
			Status:          session.StatusIdle,
			Model:           model,
			Mode:            mode,
			SkipPermissions: skipPerms,
			UpdatedAt:       time.Now().UTC(),
			Capabilities:    a.Capabilities(),
		},
		ConfigOptions: opts,
	}
}

func isTruthyConfigValue(v string) bool {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "on", "true", "1", "yes":
		return true
	default:
		return false
	}
}

func skipPermissionsConfigOption(enabled bool) session.ConfigOption {
	cur := "off"
	if enabled {
		cur = "on"
	}
	return session.ConfigOption{
		ID:           session.ConfigIDSkipPermissions,
		Name:         "Skip Permissions",
		Category:     session.ConfigCategoryPermissions,
		CurrentValue: cur,
		Options: []session.ConfigChoice{
			{Value: "off", Name: "Prompt"},
			{Value: "on", Name: "Auto-Approve All"},
		},
	}
}

func mergeSkipPermissionsOption(base []session.ConfigOption, enabled bool) []session.ConfigOption {
	out := make([]session.ConfigOption, 0, len(base)+1)
	for _, o := range base {
		if o.ID == session.ConfigIDSkipPermissions {
			continue
		}
		out = append(out, o)
	}
	out = append(out, skipPermissionsConfigOption(enabled))
	return out
}

func chooseAutoApproveOption(opts []session.ApprovalOption) string {
	for _, o := range opts {
		if strings.EqualFold(o.Kind, "allow_once") && o.ID != "" {
			return o.ID
		}
	}
	for _, o := range opts {
		if strings.EqualFold(o.Kind, "allow_always") && o.ID != "" {
			return o.ID
		}
	}
	for _, o := range opts {
		if strings.HasPrefix(strings.ToLower(o.Kind), "allow") && o.ID != "" {
			return o.ID
		}
	}
	for _, o := range opts {
		lower := strings.ToLower(o.ID)
		if (strings.Contains(lower, "allow") || strings.Contains(lower, "approve")) && o.ID != "" {
			return o.ID
		}
	}
	return ""
}

func convertConfigOptions(in []acpConfigOption) []session.ConfigOption {
	out := make([]session.ConfigOption, 0, len(in))
	for _, c := range in {
		choices := make([]session.ConfigChoice, 0, len(c.Options))
		for _, o := range c.Options {
			choices = append(choices, session.ConfigChoice{
				Value: o.Value,
				Name:  o.Name,
			})
		}
		out = append(out, session.ConfigOption{
			ID:           c.ID,
			Name:         c.Name,
			Category:     c.Category,
			CurrentValue: c.CurrentValue,
			Options:      choices,
		})
	}
	return out
}

func buildACPPromptBlocks(req session.PromptRequest) ([]map[string]any, error) {
	var blocks []map[string]any
	var extraPaths []string

	for _, att := range req.Attachments {
		p := strings.TrimSpace(att.Path)
		if p == "" {
			continue
		}
		kind := strings.ToLower(strings.TrimSpace(att.Kind))
		mimeType := strings.TrimSpace(att.Mime)
		if mimeType == "" {
			mimeType = mime.TypeByExtension(filepath.Ext(p))
		}
		if kind == "" {
			switch {
			case strings.HasPrefix(mimeType, "image/"):
				kind = "image"
			case strings.HasPrefix(mimeType, "audio/"):
				kind = "audio"
			default:
				kind = "file"
			}
		}

		if kind == "image" || kind == "audio" {
			info, err := os.Stat(p)
			if err != nil {
				return nil, fmt.Errorf("read attachment %s: %w", p, err)
			}
			if info.Size() > maxInlineAttachmentBytes {
				extraPaths = append(extraPaths, p)
				continue
			}
			data, err := os.ReadFile(p)
			if err != nil {
				return nil, fmt.Errorf("read attachment %s: %w", p, err)
			}
			if mimeType == "" {
				if kind == "image" {
					mimeType = "image/jpeg"
				} else {
					mimeType = "audio/mpeg"
				}
			}
			blocks = append(blocks, map[string]any{
				"type":     kind,
				"data":     base64.StdEncoding.EncodeToString(data),
				"mimeType": mimeType,
			})
		} else {
			extraPaths = append(extraPaths, p)
		}
	}

	text := strings.TrimSpace(req.Text)
	if len(extraPaths) > 0 {
		prefix := strings.Join(extraPaths, " ")
		if text != "" {
			text = prefix + "\n\n" + text
		} else {
			text = prefix
		}
	}
	if text != "" {
		blocks = append(blocks, map[string]any{
			"type": "text",
			"text": text,
		})
	}
	return blocks, nil
}

func extractChunkText(rawUpdate json.RawMessage) string {
	var chunk struct {
		Content struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	}
	if err := json.Unmarshal(rawUpdate, &chunk); err != nil {
		return ""
	}
	return chunk.Content.Text
}

func extractFirstDiff(blocks []acpContentBlock) *session.DiffContent {
	for _, b := range blocks {
		if b.Type == "diff" && b.Path != "" {
			return &session.DiffContent{
				Path:    b.Path,
				OldText: b.OldText,
				NewText: b.NewText,
			}
		}
	}
	return nil
}

func extractToolOutput(blocks []acpContentBlock, rawOutput json.RawMessage) string {
	var parts []string
	for _, b := range blocks {
		if b.Type == "content" && b.Content != nil && b.Content.Text != "" {
			parts = append(parts, b.Content.Text)
		} else if b.Type == "text" && b.Text != "" {
			parts = append(parts, b.Text)
		}
	}
	if len(parts) > 0 {
		return strings.Join(parts, "\n")
	}
	if len(rawOutput) > 0 && string(bytes.TrimSpace(rawOutput)) != "{}" && string(bytes.TrimSpace(rawOutput)) != "null" {
		var obj struct {
			Output string `json:"output"`
		}
		if err := json.Unmarshal(rawOutput, &obj); err == nil && obj.Output != "" {
			return obj.Output
		}
		return compactRawJSON(rawOutput, 4096)
	}
	return ""
}

func extractCommandPreview(rawInput json.RawMessage, args json.RawMessage) string {
	src := firstNonEmptyBytes(rawInput, args)
	if len(src) == 0 {
		return ""
	}
	var m map[string]any
	if err := json.Unmarshal(src, &m); err != nil {
		return ""
	}
	for _, key := range []string{"CommandLine", "command", "cmd", "Path", "path"} {
		if v, ok := m[key].(string); ok && strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func compactRawJSON(raw json.RawMessage, maxBytes int) string {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || string(trimmed) == "null" || string(trimmed) == "{}" {
		return ""
	}
	var buf bytes.Buffer
	if err := json.Compact(&buf, trimmed); err != nil {
		s := string(trimmed)
		if len(s) > maxBytes {
			return s[:maxBytes] + "..."
		}
		return s
	}
	s := buf.String()
	if len(s) > maxBytes {
		return s[:maxBytes] + "..."
	}
	return s
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func firstNonEmptyBytes(vals ...json.RawMessage) json.RawMessage {
	for _, v := range vals {
		t := bytes.TrimSpace(v)
		if len(t) > 0 && string(t) != "null" {
			return t
		}
	}
	return nil
}
