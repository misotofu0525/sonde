package herdr

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
	"unicode"
)

type RPCError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *RPCError) Error() string {
	return fmt.Sprintf("%s: %s", e.Code, e.Message)
}

type rpcRequest struct {
	ID     string `json:"id"`
	Method string `json:"method"`
	Params any    `json:"params"`
}

type rpcResponse struct {
	ID     string          `json:"id"`
	Result json.RawMessage `json:"result,omitempty"`
	Error  *RPCError       `json:"error,omitempty"`
}

type PaneReadResult struct {
	PaneID      string `json:"pane_id"`
	WorkspaceID string `json:"workspace_id"`
	TabID       string `json:"tab_id"`
	Source      string `json:"source"`
	Format      string `json:"format"`
	Text        string `json:"text"`
	Revision    uint64 `json:"revision"`
	Truncated   bool   `json:"truncated"`
}

type paneReadEnvelope struct {
	Type string         `json:"type"`
	Read PaneReadResult `json:"read"`
}

type snapshotEnvelope struct {
	Type     string          `json:"type"`
	Snapshot json.RawMessage `json:"snapshot"`
}

type Client struct {
	socketPath string
	herdrBin   string
	reqSeq     atomic.Uint64
}

func DefaultSocketPath() string {
	if env := strings.TrimSpace(os.Getenv("HERDR_SOCKET")); env != "" {
		return env
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".config", "herdr", "herdr.sock")
}

func ResolveHerdrBinary(override string) string {
	if strings.TrimSpace(override) != "" {
		return override
	}
	if p, err := exec.LookPath("herdr"); err == nil {
		return p
	}
	home, _ := os.UserHomeDir()
	candidates := []string{
		"/opt/homebrew/bin/herdr",
		filepath.Join(home, ".local", "bin", "herdr"),
		"/usr/local/bin/herdr",
	}
	for _, c := range candidates {
		if info, err := os.Stat(c); err == nil && !info.IsDir() {
			return c
		}
	}
	return ""
}

func NewClient(socketPath string, herdrBin string) *Client {
	if socketPath == "" {
		socketPath = DefaultSocketPath()
	}
	return &Client{
		socketPath: socketPath,
		herdrBin:   ResolveHerdrBinary(herdrBin),
	}
}

func (c *Client) SocketPath() string { return c.socketPath }
func (c *Client) HerdrBin() string   { return c.herdrBin }

func (c *Client) nextID() string {
	return fmt.Sprintf("s%d", c.reqSeq.Add(1))
}

func (c *Client) Call(ctx context.Context, method string, params any) (json.RawMessage, error) {
	if params == nil {
		params = map[string]any{}
	}
	var dialer net.Dialer
	conn, err := dialer.DialContext(ctx, "unix", c.socketPath)
	if err != nil {
		return nil, err
	}
	defer conn.Close()

	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	} else {
		_ = conn.SetDeadline(time.Now().Add(8 * time.Second))
	}

	req := rpcRequest{
		ID:     c.nextID(),
		Method: method,
		Params: params,
	}
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, err
	}
	payload = append(payload, '\n')
	if _, err := conn.Write(payload); err != nil {
		return nil, err
	}

	reader := bufio.NewReaderSize(conn, 64*1024)
	line, err := reader.ReadBytes('\n')
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, err
	}
	line = []byte(strings.TrimSpace(string(line)))
	if len(line) == 0 {
		return nil, errors.New("empty response from herdr.sock")
	}

	var resp rpcResponse
	if err := json.Unmarshal(line, &resp); err != nil {
		return nil, fmt.Errorf("decode herdr response: %w", err)
	}
	if resp.Error != nil {
		return nil, resp.Error
	}
	return resp.Result, nil
}

func (c *Client) Snapshot(ctx context.Context) (json.RawMessage, error) {
	raw, err := c.Call(ctx, "session.snapshot", map[string]any{})
	if err != nil {
		return nil, err
	}
	var env snapshotEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		return nil, err
	}
	if len(env.Snapshot) == 0 {
		return nil, errors.New("missing snapshot field")
	}
	return env.Snapshot, nil
}

func (c *Client) PaneRead(ctx context.Context, paneID string, source string, lines int) (*PaneReadResult, error) {
	params := map[string]any{
		"pane_id":    paneID,
		"source":     source,
		"format":     "text",
		"strip_ansi": true,
	}
	if lines > 0 {
		params["lines"] = lines
	}
	raw, err := c.Call(ctx, "pane.read", params)
	if err != nil {
		return nil, err
	}
	var env paneReadEnvelope
	if err := json.Unmarshal(raw, &env); err != nil {
		return nil, err
	}
	return &env.Read, nil
}

func (c *Client) SendText(ctx context.Context, paneID string, agentTarget string, text string, submit bool) error {
	normalized := strings.ReplaceAll(text, "\r\n", "\n")
	normalized = strings.ReplaceAll(normalized, "\r", "\n")
	normalized = strings.ReplaceAll(normalized, "\x1b[200~", "")
	normalized = strings.ReplaceAll(normalized, "\x1b[201~", "")

	trimmed := strings.TrimSpace(normalized)
	isSingleLineSlash := strings.HasPrefix(trimmed, "/") && !strings.Contains(normalized, "\n")

	if agentTarget != "" && submit && !isSingleLineSlash {
		_, err := c.Call(ctx, "agent.prompt", map[string]any{
			"target": agentTarget,
			"text":   normalized,
		})
		if err == nil {
			return nil
		}
		var rpcErr *RPCError
		if errors.As(err, &rpcErr) {
			switch rpcErr.Code {
			case "agent_not_found", "agent_not_ready", "agent_blocked", "unknown_method":
				// Fall through to pane.send_text + pane.send_keys
			default:
				return err
			}
		} else {
			return err
		}
	}

	isLongOrMultiline := strings.Contains(normalized, "\n") || len(normalized) > 120
	wrapBracketedPaste := agentTarget != "" && !isSingleLineSlash && isLongOrMultiline
	payload := normalized
	if wrapBracketedPaste {
		payload = "\x1b[200~" + normalized + "\x1b[201~"
	}

	if _, err := c.Call(ctx, "pane.send_text", map[string]any{
		"pane_id": paneID,
		"text":    payload,
	}); err != nil {
		return err
	}

	if submit {
		if isSingleLineSlash || wrapBracketedPaste || isLongOrMultiline {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(150 * time.Millisecond):
			}
		}
		if _, err := c.Call(ctx, "pane.send_keys", map[string]any{
			"pane_id": paneID,
			"keys":    []string{"enter"},
		}); err != nil {
			return err
		}
	}
	return nil
}

func (c *Client) SendKeys(ctx context.Context, paneID string, keys []string) error {
	if len(keys) == 0 {
		return nil
	}
	_, err := c.Call(ctx, "pane.send_keys", map[string]any{
		"pane_id": paneID,
		"keys":    keys,
	})
	return err
}

// SubscribeEvents opens a persistent herdr.sock subscription stream and invokes onEvent
// for every incoming event line until ctx is cancelled or the socket closes.
func (c *Client) SubscribeEvents(ctx context.Context, onEvent func(raw json.RawMessage)) error {
	var dialer net.Dialer
	conn, err := dialer.DialContext(ctx, "unix", c.socketPath)
	if err != nil {
		return err
	}
	defer conn.Close()

	go func() {
		<-ctx.Done()
		_ = conn.Close()
	}()

	subs := []map[string]any{
		{"type": "workspace.created"},
		{"type": "workspace.updated"},
		{"type": "workspace.metadata_updated"},
		{"type": "workspace.renamed"},
		{"type": "workspace.moved"},
		{"type": "workspace.reordered"},
		{"type": "workspace.closed"},
		{"type": "workspace.focused"},
		{"type": "tab.created"},
		{"type": "tab.closed"},
		{"type": "tab.focused"},
		{"type": "tab.renamed"},
		{"type": "tab.moved"},
		{"type": "pane.created"},
		{"type": "pane.closed"},
		{"type": "pane.updated"},
		{"type": "pane.focused"},
		{"type": "pane.moved"},
		{"type": "pane.exited"},
		{"type": "pane.agent_detected"},
		{"type": "layout.updated"},
	}

	req := rpcRequest{
		ID:     c.nextID(),
		Method: "events.subscribe",
		Params: map[string]any{"subscriptions": subs},
	}
	payload, err := json.Marshal(req)
	if err != nil {
		return err
	}
	payload = append(payload, '\n')
	if _, err := conn.Write(payload); err != nil {
		return err
	}

	scanner := bufio.NewScanner(conn)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	first := true
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		if first {
			first = false
			// First line is {"id":...,"result":{"type":"subscription_started"}}
			continue
		}
		onEvent(json.RawMessage(line))
	}
	if err := scanner.Err(); err != nil {
		return err
	}
	return io.EOF
}

const snowHint = "/snow to turn off"

// withoutSnow drops the snow Claude Code animates above its "/snow to turn off" hint. Flakes move on every frame,
// so hashing them would make an idle start screen look busy and trigger a deep read per tick.
func withoutSnow(text string) string {
	hint := strings.LastIndex(text, snowHint)
	if hint < 0 {
		return text
	}
	letters := strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return r
		}
		return -1
	}, text[:hint])
	return letters + text[hint:]
}

// Checksum computes a fast compact content fingerprint matching Sonde's conditional read semantics.
func Checksum(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:8])
}
