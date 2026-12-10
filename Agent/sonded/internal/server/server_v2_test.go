package server

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/misotofu/sonde/sonded/internal/auth"
	"github.com/misotofu/sonde/sonded/internal/envsnap"
	"github.com/misotofu/sonde/sonded/internal/herdr"
	"github.com/misotofu/sonde/sonded/internal/provider/agy"
	"github.com/misotofu/sonde/sonded/internal/session"
	"golang.org/x/crypto/ssh"
)

type stubV2Adapter struct {
	sinks map[string]session.EventSink
}

func (s *stubV2Adapter) ID() session.ProviderID                      { return session.ProviderAgy }
func (s *stubV2Adapter) Available(context.Context) (bool, string)    { return true, "stub" }
func (s *stubV2Adapter) Capabilities() session.ProviderCapabilities  { return session.ProviderCapabilities{StructuredStream: true, Approvals: true, Cancel: true} }
func (s *stubV2Adapter) ListSessions(context.Context, session.ListOptions) ([]session.SessionSummary, error) {
	return []session.SessionSummary{{ID: "agy:hist-1", Provider: session.ProviderAgy, NativeID: "hist-1", Title: "History", Status: session.StatusIdle, UpdatedAt: time.Now().UTC()}}, nil
}
func (s *stubV2Adapter) CreateSession(_ context.Context, req session.CreateSessionRequest, sink session.EventSink) (session.SessionDetail, error) {
	if s.sinks == nil {
		s.sinks = make(map[string]session.EventSink)
	}
	s.sinks["live-1"] = sink
	return session.SessionDetail{
		SessionSummary: session.SessionSummary{
			ID: "agy:live-1", Provider: session.ProviderAgy, NativeID: "live-1", Cwd: req.Cwd, Status: session.StatusIdle, UpdatedAt: time.Now().UTC(),
		},
	}, nil
}
func (s *stubV2Adapter) OpenSession(_ context.Context, nativeID, cwd string, sink session.EventSink) (session.SessionDetail, error) {
	if s.sinks == nil {
		s.sinks = make(map[string]session.EventSink)
	}
	s.sinks[nativeID] = sink
	return session.SessionDetail{SessionSummary: session.SessionSummary{ID: session.FormatSessionID(session.ProviderAgy, nativeID), Provider: session.ProviderAgy, NativeID: nativeID, Cwd: cwd, Status: session.StatusIdle, UpdatedAt: time.Now().UTC()}}, nil
}
func (s *stubV2Adapter) CloseSession(context.Context, string) error { return nil }
func (s *stubV2Adapter) SendPrompt(_ context.Context, nativeID string, req session.PromptRequest) error {
	sink := s.sinks[nativeID]
	go func() {
		sink(session.EventUserMessage, session.UserMessagePayload{ItemID: "u1", Text: req.Text})
		sink(session.EventApprovalRequested, session.ApprovalRequest{
			ApprovalID: "ap-1", Title: "Run test", CommandPreview: "go test",
			Options: []session.ApprovalOption{{ID: "allow", Label: "Allow", Kind: "allow_once"}},
		})
	}()
	return nil
}
func (s *stubV2Adapter) CancelTurn(context.Context, string) error { return nil }
func (s *stubV2Adapter) RespondApproval(_ context.Context, nativeID, approvalID, optionID string) error {
	sink := s.sinks[nativeID]
	go func() {
		sink(session.EventApprovalResolved, session.ApprovalResolvedPayload{ApprovalID: approvalID, SelectedOptionID: optionID, Outcome: "selected"})
		sink(session.EventAssistantDelta, session.TextChunkPayload{ItemID: "a1", Delta: "ws-v2-ok"})
		sink(session.EventTurnCompleted, session.TurnCompletedPayload{StopReason: "end_turn"})
	}()
	return nil
}
func (s *stubV2Adapter) SetConfig(context.Context, string, string, string) ([]session.ConfigOption, error) { return nil, nil }
func (s *stubV2Adapter) Shutdown() error                                                                    { return nil }

func setupV2TestServer(t *testing.T, adapter session.ProviderAdapter) (*httptest.Server, ed25519.PrivateKey) {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	sshPub, _ := ssh.NewPublicKey(pub)
	dir := t.TempDir()
	keyPath := filepath.Join(dir, "authorized_keys")
	if err := os.WriteFile(keyPath, ssh.MarshalAuthorizedKey(sshPub), 0o600); err != nil {
		t.Fatal(err)
	}
	v := auth.NewVerifier([]string{keyPath}, "")
	hub := herdr.NewHub(herdr.NewClient(filepath.Join(dir, "nonexistent.sock"), ""))
	mgr := session.NewManager()
	mgr.Register(adapter)
	t.Cleanup(mgr.Shutdown)

	srv := New(v, hub).WithSessions(mgr)
	ts := httptest.NewTLSServer(srv.Handler())
	t.Cleanup(ts.Close)
	return ts, priv
}

func dialTestWS(t *testing.T, ts *httptest.Server, priv ed25519.PrivateKey) *websocket.Conn {
	t.Helper()
	wsURL := "wss" + strings.TrimPrefix(ts.URL, "https") + "/v1/ws"
	dialer := websocket.Dialer{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	hdr := http.Header{}
	hdr.Set("Authorization", auth.SignHeader(priv, http.MethodGet, "/v1/ws", time.Now()))
	conn, _, err := dialer.Dial(wsURL, hdr)
	if err != nil {
		t.Fatalf("ws dial failed: %v", err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func readUntilRPC(t *testing.T, conn *websocket.Conn, reqID string, timeout time.Duration) (map[string]any, []map[string]any) {
	t.Helper()
	var side []map[string]any
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		_ = conn.SetReadDeadline(deadline)
		var msg map[string]any
		if err := conn.ReadJSON(&msg); err != nil {
			t.Fatalf("read ws waiting for %s: %v", reqID, err)
		}
		if msg["type"] == "rpc_response" && msg["req_id"] == reqID {
			if errStr, ok := msg["error"].(string); ok && errStr != "" {
				t.Fatalf("rpc %s returned error: %s", reqID, errStr)
			}
			return msg, side
		}
		side = append(side, msg)
	}
	t.Fatalf("timeout waiting for rpc_response %s", reqID)
	return nil, nil
}

func TestWebSocketV2SessionLifecycleAndApprovals(t *testing.T) {
	ts, priv := setupV2TestServer(t, &stubV2Adapter{})
	conn := dialTestWS(t, ts, priv)

	// 1. Verify hello advertises protocol 2 and sessions_v2 capability
	var hello map[string]any
	if err := conn.ReadJSON(&hello); err != nil {
		t.Fatal(err)
	}
	if hello["type"] != "hello" || hello["protocol"] != float64(2) {
		t.Fatalf("unexpected hello: %+v", hello)
	}

	// 2. List sessions
	_ = conn.WriteJSON(map[string]any{"type": "v2_list_sessions", "req_id": "r-list"})
	listResp, _ := readUntilRPC(t, conn, "r-list", 3*time.Second)
	resMap := listResp["result"].(map[string]any)
	sessions := resMap["sessions"].([]any)
	if len(sessions) != 1 {
		t.Fatalf("expected 1 listed session, got %d", len(sessions))
	}

	// 3. Create session
	_ = conn.WriteJSON(map[string]any{"type": "v2_create_session", "req_id": "r-create", "provider": "agy", "cwd": "/tmp"})
	createResp, _ := readUntilRPC(t, conn, "r-create", 3*time.Second)
	sid := createResp["result"].(map[string]any)["session"].(map[string]any)["id"].(string)

	// 4. Subscribe session
	_ = conn.WriteJSON(map[string]any{"type": "v2_subscribe_session", "req_id": "r-sub", "session_id": sid, "cwd": "/tmp"})
	readUntilRPC(t, conn, "r-sub", 3*time.Second)

	// 5. Send prompt -> process any events that arrived before/after rpc_response -> respond approval -> await completion
	_ = conn.WriteJSON(map[string]any{"type": "v2_send_prompt", "req_id": "r-prompt", "session_id": sid, "text": "hello"})
	_, preEvents := readUntilRPC(t, conn, "r-prompt", 3*time.Second)

	var gotDelta, gotDone bool
	handleFrame := func(msg map[string]any) {
		if msg["type"] != "v2_event" {
			return
		}
		ev := msg["event"].(map[string]any)
		switch ev["type"] {
		case "approval_requested":
			apID := ev["payload"].(map[string]any)["approval_id"].(string)
			_ = conn.WriteJSON(map[string]any{
				"type": "v2_respond_approval", "req_id": "r-ap",
				"session_id": sid, "approval_id": apID, "option_id": "allow",
			})
		case "assistant_delta":
			if ev["payload"].(map[string]any)["delta"] == "ws-v2-ok" {
				gotDelta = true
			}
		case "turn_completed":
			gotDone = true
		}
	}
	for _, m := range preEvents {
		handleFrame(m)
	}

	deadline := time.Now().Add(4 * time.Second)
	for !gotDone && time.Now().Before(deadline) {
		_ = conn.SetReadDeadline(deadline)
		var msg map[string]any
		if err := conn.ReadJSON(&msg); err != nil {
			t.Fatal(err)
		}
		handleFrame(msg)
	}
	if !gotDelta || !gotDone {
		t.Fatalf("missing ws v2 events: gotDelta=%v gotDone=%v", gotDelta, gotDone)
	}
}

// TestLiveSondedV2WithRealAgyACP runs against the host's real `agy acp` binary
// when SONDE_LIVE_AGY_TEST=1 is set. It only lists sessions and replays an
// existing probe session read-only (no LLM calls, no new conversations).
func TestLiveSondedV2WithRealAgyACP(t *testing.T) {
	if os.Getenv("SONDE_LIVE_AGY_TEST") != "1" {
		t.Skip("set SONDE_LIVE_AGY_TEST=1 to run live agy acp E2E test")
	}
	env := envsnap.Load(context.Background())
	adapter := agy.NewACPAdapter(env, "")
	if ok, _ := adapter.Available(context.Background()); !ok {
		t.Skip("agy binary not available")
	}

	ts, priv := setupV2TestServer(t, adapter)
	conn := dialTestWS(t, ts, priv)

	var hello map[string]any
	if err := conn.ReadJSON(&hello); err != nil {
		t.Fatal(err)
	}

	_ = conn.WriteJSON(map[string]any{"type": "v2_list_sessions", "req_id": "live-list", "limit": 5})
	listResp, _ := readUntilRPC(t, conn, "live-list", 15*time.Second)
	sessions := listResp["result"].(map[string]any)["sessions"].([]any)
	if len(sessions) == 0 {
		t.Fatal("expected at least 1 real agy session from session/list")
	}
	t.Logf("live agy acp listed %d sessions (capped at 5)", len(sessions))

	// If probe session exists, test read-only session/load replay via WS v2!
	probeSID := os.Getenv("SONDE_LIVE_AGY_SID")
	if probeSID != "" {
		_ = conn.WriteJSON(map[string]any{
			"type":       "v2_subscribe_session",
			"req_id":     "live-sub",
			"session_id": "agy:" + probeSID,
			"cwd":        "/tmp",
		})
		subResp, _ := readUntilRPC(t, conn, "live-sub", 20*time.Second)
		res := subResp["result"].(map[string]any)
		evs := res["events"].([]any)
		t.Logf("live agy session/load replayed %d canonical events", len(evs))
		if len(evs) == 0 {
			t.Fatal("expected non-empty replayed events from real agy session/load")
		}
	}
}
