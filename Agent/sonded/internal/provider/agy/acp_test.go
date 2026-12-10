package agy

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/misotofu/sonde/sonded/internal/envsnap"
	"github.com/misotofu/sonde/sonded/internal/session"
)

// TestHelperMockACP runs as a subprocess implementing a deterministic ACP v1 server.
func TestHelperMockACP(t *testing.T) {
	if os.Getenv("SONDE_MOCK_ACP") != "1" {
		return
	}
	scanner := bufio.NewReaderSize(os.Stdin, 256*1024)
	var writeMu sync.Mutex
	send := func(v any) {
		raw, _ := json.Marshal(v)
		writeMu.Lock()
		_, _ = os.Stdout.Write(append(raw, '\n'))
		writeMu.Unlock()
	}

	var permMu sync.Mutex
	permCh := make(chan string, 1)
	cancelCh := make(chan struct{}, 1)

	for {
		line, err := scanner.ReadBytes('\n')
		if err != nil {
			os.Exit(0)
		}
		var env struct {
			ID     json.RawMessage `json:"id"`
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
			Result json.RawMessage `json:"result"`
		}
		if err := json.Unmarshal(line, &env); err != nil {
			continue
		}

		// Client response to our server-initiated session/request_permission
		if env.Method == "" && len(env.ID) > 0 {
			var r struct {
				Outcome struct {
					OptionID string `json:"optionId"`
				} `json:"outcome"`
			}
			_ = json.Unmarshal(env.Result, &r)
			permMu.Lock()
			select {
			case permCh <- r.Outcome.OptionID:
			default:
			}
			permMu.Unlock()
			continue
		}

		switch env.Method {
		case "initialize":
			send(map[string]any{
				"jsonrpc": "2.0",
				"id":      env.ID,
				"result": map[string]any{
					"protocolVersion": 1,
					"agentInfo":       map[string]any{"name": "Mock ACP", "version": "1.0"},
				},
			})

		case "session/list":
			send(map[string]any{
				"jsonrpc": "2.0",
				"id":      env.ID,
				"result": map[string]any{
					"sessions": []map[string]any{
						{"sessionId": "sid-collie", "cwd": "/work/collie", "title": "Collie Work", "updatedAt": "2026-12-09T10:00:00Z"},
						{"sessionId": "sid-other", "cwd": "/work/other", "title": "Other Work", "updatedAt": "2026-12-09T11:00:00Z"},
					},
				},
			})

		case "session/new":
			send(map[string]any{
				"jsonrpc": "2.0",
				"id":      env.ID,
				"result": map[string]any{
					"sessionId": "sid-live-1",
					"models":    map[string]any{"currentModelId": "gemini-4-neon-high"},
					"modes":     map[string]any{"currentModeId": "default"},
					"configOptions": []map[string]any{
						{"id": "mode", "name": "Mode", "category": "mode", "currentValue": "default", "options": []map[string]any{{"value": "default", "name": "Default"}, {"value": "auto", "name": "Auto"}}},
					},
				},
			})
			send(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": "sid-live-1",
					"update": map[string]any{
						"sessionUpdate":     "available_commands_update",
						"availableCommands": []map[string]any{{"name": "compact", "description": "Compact context"}},
					},
				},
			})

		case "session/load":
			var p struct {
				SessionID string `json:"sessionId"`
			}
			_ = json.Unmarshal(env.Params, &p)
			send(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": p.SessionID,
					"update": map[string]any{
						"sessionUpdate": "user_message_chunk",
						"content":       map[string]any{"type": "text", "text": "replayed question"},
					},
				},
			})
			send(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": p.SessionID,
					"update": map[string]any{
						"sessionUpdate": "agent_message_chunk",
						"content":       map[string]any{"type": "text", "text": "replayed answer"},
					},
				},
			})
			send(map[string]any{
				"jsonrpc": "2.0",
				"id":      env.ID,
				"result":  map[string]any{"sessionId": p.SessionID},
			})

		case "session/set_config_option":
			var p struct {
				ConfigID string `json:"configId"`
				Value    string `json:"value"`
			}
			_ = json.Unmarshal(env.Params, &p)
			send(map[string]any{
				"jsonrpc": "2.0",
				"id":      env.ID,
				"result": map[string]any{
					"configOptions": []map[string]any{
						{"id": p.ConfigID, "name": "Mode", "category": p.ConfigID, "currentValue": p.Value},
					},
				},
			})

		case "session/cancel":
			select {
			case cancelCh <- struct{}{}:
			default:
			}

		case "session/prompt":
			var p struct {
				SessionID string `json:"sessionId"`
				Prompt    []struct {
					Type string `json:"type"`
					Text string `json:"text"`
				} `json:"prompt"`
			}
			_ = json.Unmarshal(env.Params, &p)
			reqID := append(json.RawMessage(nil), env.ID...)
			text := ""
			if len(p.Prompt) > 0 {
				text = p.Prompt[0].Text
			}

			go func() {
				if text == "wait-cancel" {
					select {
					case <-cancelCh:
						send(map[string]any{
							"jsonrpc": "2.0",
							"id":      reqID,
							"result":  map[string]any{"stopReason": "cancelled"},
						})
					case <-time.After(5 * time.Second):
						send(map[string]any{
							"jsonrpc": "2.0",
							"id":      reqID,
							"result":  map[string]any{"stopReason": "end_turn"},
						})
					}
					return
				}

				// Emit thought -> tool_call -> server-initiated permission request with diff -> completed -> text -> usage
				send(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params": map[string]any{
						"sessionId": p.SessionID,
						"update": map[string]any{
							"sessionUpdate": "agent_thought_chunk",
							"content":       map[string]any{"type": "text", "text": "thinking..."},
						},
					},
				})
				send(map[string]any{
					"jsonrpc": "2.0",
					"id":      "perm-rpc-1",
					"method":  "session/request_permission",
					"params": map[string]any{
						"sessionId": p.SessionID,
						"toolCall": map[string]any{
							"toolCallId": "call-edit-1",
							"name":       "edit_file",
							"kind":       "edit",
							"title":      "File hello.txt",
							"rawInput":   map[string]any{"Path": "/tmp/hello.txt"},
							"content":    []map[string]any{{"type": "diff", "path": "/tmp/hello.txt", "oldText": "a", "newText": "b"}},
						},
						"options": []map[string]any{
							{"optionId": "allow", "name": "Allow", "kind": "allow_once"},
							{"optionId": "deny", "name": "Deny", "kind": "reject_once"},
						},
					},
				})

				chosen := <-permCh
				send(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params": map[string]any{
						"sessionId": p.SessionID,
						"update": map[string]any{
							"sessionUpdate": "tool_call_update",
							"toolCallId":    "call-edit-1",
							"name":          "edit_file",
							"kind":          "edit",
							"title":         "File hello.txt",
							"status":        "completed",
							"content":       []map[string]any{{"type": "diff", "path": "/tmp/hello.txt", "oldText": "a", "newText": "b"}},
						},
					},
				})
				send(map[string]any{
					"jsonrpc": "2.0",
					"method":  "session/update",
					"params": map[string]any{
						"sessionId": p.SessionID,
						"update": map[string]any{
							"sessionUpdate": "agent_message_chunk",
							"content":       map[string]any{"type": "text", "text": fmt.Sprintf("approved=%s", chosen)},
						},
					},
				})
				send(map[string]any{
					"jsonrpc": "2.0",
					"id":      reqID,
					"result": map[string]any{
						"stopReason": "end_turn",
						"usage":      map[string]any{"inputTokens": 100, "outputTokens": 20, "cachedReadTokens": 50},
					},
				})
			}()

		case "session/close":
			send(map[string]any{"jsonrpc": "2.0", "id": env.ID, "result": map[string]any{}})
		}
	}
}

func newMockAdapter(t *testing.T) *ACPAdapter {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	env := envsnap.FromMap(map[string]string{
		"PATH":           os.Getenv("PATH"),
		"SONDE_MOCK_ACP": "1",
	})
	a := NewCustomACPAdapter(env, exe, "-test.run=TestHelperMockACP")
	t.Cleanup(func() { _ = a.Shutdown() })
	return a
}

func TestACPAdapterFullLifecycleApprovalDiffAndCancel(t *testing.T) {
	adapter := newMockAdapter(t)
	ctx := context.Background()

	// 1. ListSessions with cwd filter
	list, err := adapter.ListSessions(ctx, session.ListOptions{Cwd: "/work/collie"})
	if err != nil {
		t.Fatal(err)
	}
	if len(list) != 1 || list[0].ID != "agy:sid-collie" {
		t.Fatalf("cwd filtered list = %+v", list)
	}

	// 2. CreateSession + capture events via Manager
	mgr := session.NewManager()
	mgr.Register(adapter)

	detail, err := mgr.CreateSession(ctx, session.CreateSessionRequest{Provider: session.ProviderAgy, Cwd: "/work/collie"})
	if err != nil {
		t.Fatal(err)
	}
	if detail.ID != "agy:sid-live-1" || detail.Model != "gemini-4-neon-high" {
		t.Fatalf("unexpected detail: %+v", detail)
	}

	subID, evCh, _, err := mgr.Subscribe(ctx, detail.ID, "/work/collie", 0)
	if err != nil {
		t.Fatal(err)
	}
	defer mgr.Unsubscribe(detail.ID, subID)

	// 3. Send prompt -> receive approval_requested with diff -> approve -> receive tool_call + delta + turn_completed
	if err := mgr.SendPrompt(ctx, detail.ID, "/work/collie", session.PromptRequest{Text: "edit hello"}); err != nil {
		t.Fatal(err)
	}

	var gotDiff, gotReply, gotCompleted bool
	deadline := time.After(5 * time.Second)
	for !gotCompleted {
		select {
		case ev := <-evCh:
			switch ev.Type {
			case session.EventApprovalRequested:
				var req session.ApprovalRequest
				if err := json.Unmarshal(ev.Payload, &req); err != nil {
					t.Fatal(err)
				}
				if req.Diff == nil || req.Diff.OldText != "a" || req.Diff.NewText != "b" {
					t.Fatalf("missing diff on approval request: %+v", req)
				}
				if err := mgr.RespondApproval(ctx, detail.ID, req.ApprovalID, "allow"); err != nil {
					t.Fatalf("RespondApproval failed: %v", err)
				}
			case session.EventToolCall:
				var tc session.ToolCallPayload
				_ = json.Unmarshal(ev.Payload, &tc)
				if tc.Diff != nil && tc.Status == "completed" {
					gotDiff = true
				}
			case session.EventAssistantDelta:
				var chunk session.TextChunkPayload
				_ = json.Unmarshal(ev.Payload, &chunk)
				if chunk.Delta == "approved=allow" {
					gotReply = true
				}
			case session.EventTurnCompleted:
				var tc session.TurnCompletedPayload
				_ = json.Unmarshal(ev.Payload, &tc)
				if tc.StopReason != "end_turn" || tc.Usage == nil || tc.Usage.InputTokens != 100 {
					t.Fatalf("unexpected turn_completed: %+v", tc)
				}
				gotCompleted = true
			}
		case <-deadline:
			t.Fatal("timed out waiting for ACP turn completion")
		}
	}
	if !gotDiff || !gotReply {
		t.Fatalf("missing expected events: gotDiff=%v gotReply=%v", gotDiff, gotReply)
	}

	// 4. Test CancelTurn
	if err := mgr.SendPrompt(ctx, detail.ID, "/work/collie", session.PromptRequest{Text: "wait-cancel"}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(30 * time.Millisecond)
	if err := mgr.CancelTurn(ctx, detail.ID); err != nil {
		t.Fatal(err)
	}
	cancelDeadline := time.After(3 * time.Second)
	for {
		select {
		case ev := <-evCh:
			if ev.Type == session.EventTurnCompleted {
				var tc session.TurnCompletedPayload
				_ = json.Unmarshal(ev.Payload, &tc)
				if tc.StopReason != "cancelled" {
					t.Fatalf("expected cancelled stop_reason, got %q", tc.StopReason)
				}
				goto doneCancel
			}
		case <-cancelDeadline:
			t.Fatal("timed out waiting for cancelled turn_completed")
		}
	}
doneCancel:

	// 5. Test OpenSession replay capture (session/load)
	sub2, _, res2, err := mgr.Subscribe(ctx, "agy:sid-collie", "/work/collie", 0)
	if err != nil {
		t.Fatal(err)
	}
	mgr.Unsubscribe("agy:sid-collie", sub2)
	if len(res2.Events) != 2 {
		t.Fatalf("expected 2 replayed events from session/load, got %d", len(res2.Events))
	}
}

func TestACPAdapterSkipPermissionsCreateAndLiveToggle(t *testing.T) {
	adapter := NewCustomACPAdapter(envsnap.FromMap(map[string]string{
		"SONDE_MOCK_ACP": "1",
	}), os.Args[0], "-test.run=^TestHelperMockACP$")
	defer adapter.Shutdown()

	ctx := context.Background()
	mgr := session.NewManager()
	mgr.Register(adapter)

	// 1. Creating a session with SkipPermissions=true sets summary + virtual ConfigOption
	//    and auto-approves session/request_permission without emitting approval_requested.
	detail, err := mgr.CreateSession(ctx, session.CreateSessionRequest{
		Provider:        session.ProviderAgy,
		Cwd:             "/work/collie",
		Mode:            "auto",
		SkipPermissions: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !detail.SkipPermissions {
		t.Fatalf("expected detail.SkipPermissions=true, got false")
	}
	var foundSkipOpt bool
	for _, opt := range detail.ConfigOptions {
		if opt.ID == session.ConfigIDSkipPermissions && opt.CurrentValue == "on" {
			foundSkipOpt = true
		}
	}
	if !foundSkipOpt {
		t.Fatalf("expected skip_permissions=on in ConfigOptions, got %+v", detail.ConfigOptions)
	}

	subID, evCh, _, err := mgr.Subscribe(ctx, detail.ID, "/work/collie", 0)
	if err != nil {
		t.Fatal(err)
	}
	defer mgr.Unsubscribe(detail.ID, subID)

	if err := mgr.SendPrompt(ctx, detail.ID, "/work/collie", session.PromptRequest{Text: "edit hello"}); err != nil {
		t.Fatal(err)
	}

	var gotAutoResolved, gotReply, gotCompleted bool
	deadline := time.After(5 * time.Second)
	for !gotCompleted {
		select {
		case ev := <-evCh:
			switch ev.Type {
			case session.EventApprovalRequested:
				t.Fatalf("expected no approval_requested when skip_permissions=true")
			case session.EventApprovalResolved:
				var res session.ApprovalResolvedPayload
				_ = json.Unmarshal(ev.Payload, &res)
				if res.Outcome == "auto_approved" && res.SelectedOptionID == "allow" {
					gotAutoResolved = true
				}
			case session.EventAssistantDelta:
				var chunk session.TextChunkPayload
				_ = json.Unmarshal(ev.Payload, &chunk)
				if chunk.Delta == "approved=allow" {
					gotReply = true
				}
			case session.EventTurnCompleted:
				gotCompleted = true
			}
		case <-deadline:
			t.Fatal("timed out waiting for auto-approved turn completion")
		}
	}
	if !gotAutoResolved || !gotReply {
		t.Fatalf("expected auto_approved + reply: gotAutoResolved=%v gotReply=%v", gotAutoResolved, gotReply)
	}

	// 2. Toggle skip_permissions OFF -> next turn must block on approval_requested.
	optsOff, err := mgr.SetConfig(ctx, detail.ID, "/work/collie", session.ConfigIDSkipPermissions, "off")
	if err != nil {
		t.Fatal(err)
	}
	var sawOff bool
	for _, opt := range optsOff {
		if opt.ID == session.ConfigIDSkipPermissions && opt.CurrentValue == "off" {
			sawOff = true
		}
	}
	if !sawOff {
		t.Fatalf("expected skip_permissions=off after SetConfig, got %+v", optsOff)
	}

	if err := mgr.SendPrompt(ctx, detail.ID, "/work/collie", session.PromptRequest{Text: "edit again"}); err != nil {
		t.Fatal(err)
	}

	// 3. Wait for approval_requested, then toggle skip_permissions ON mid-turn and verify
	//    the already-pending approval is drained automatically and turn completes.
	gotRequested := false
	gotDrained := false
	gotDone2 := false
	deadline2 := time.After(5 * time.Second)
	for !gotDone2 {
		select {
		case ev := <-evCh:
			switch ev.Type {
			case session.EventApprovalRequested:
				gotRequested = true
				if _, err := mgr.SetConfig(ctx, detail.ID, "/work/collie", session.ConfigIDSkipPermissions, "on"); err != nil {
					t.Fatalf("SetConfig(skip_permissions=on) failed: %v", err)
				}
			case session.EventApprovalResolved:
				var res session.ApprovalResolvedPayload
				_ = json.Unmarshal(ev.Payload, &res)
				if res.Outcome == "auto_approved" && res.SelectedOptionID == "allow" {
					gotDrained = true
				}
			case session.EventTurnCompleted:
				gotDone2 = true
			}
		case <-deadline2:
			t.Fatalf("timed out waiting for mid-turn skip_permissions drain (gotRequested=%v gotDrained=%v)", gotRequested, gotDrained)
		}
	}
	if !gotRequested || !gotDrained {
		t.Fatalf("expected requested then auto-drained: gotRequested=%v gotDrained=%v", gotRequested, gotDrained)
	}
}
