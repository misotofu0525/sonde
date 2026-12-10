package session

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type fakeAdapter struct {
	id        ProviderID
	mu        sync.Mutex
	sinks     map[string]EventSink
	sessions  []SessionSummary
	openCalls atomic.Int32
	openDelay time.Duration
	onPrompt  func(nativeID string, req PromptRequest, sink EventSink)
	onApprove func(nativeID, approvalID, optionID string, sink EventSink)
	onCancel  func(nativeID string, sink EventSink)
}

func newFakeAdapter(id ProviderID) *fakeAdapter {
	return &fakeAdapter{
		id:    id,
		sinks: make(map[string]EventSink),
	}
}

func (f *fakeAdapter) ID() ProviderID                    { return f.id }
func (f *fakeAdapter) Available(context.Context) (bool, string) { return true, "fake" }
func (f *fakeAdapter) Capabilities() ProviderCapabilities {
	return ProviderCapabilities{StructuredStream: true, Approvals: true, Cancel: true, ConfigOptions: true}
}

func (f *fakeAdapter) ListSessions(context.Context, ListOptions) ([]SessionSummary, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]SessionSummary(nil), f.sessions...), nil
}

func (f *fakeAdapter) CreateSession(_ context.Context, req CreateSessionRequest, sink EventSink) (SessionDetail, error) {
	nativeID := "s-new"
	f.mu.Lock()
	f.sinks[nativeID] = sink
	f.mu.Unlock()
	return SessionDetail{
		SessionSummary: SessionSummary{
			ID:           FormatSessionID(f.id, nativeID),
			Provider:     f.id,
			NativeID:     nativeID,
			Cwd:          req.Cwd,
			Status:       StatusIdle,
			UpdatedAt:    time.Now().UTC(),
			Capabilities: f.Capabilities(),
		},
	}, nil
}

func (f *fakeAdapter) OpenSession(_ context.Context, nativeID string, cwd string, sink EventSink) (SessionDetail, error) {
	f.openCalls.Add(1)
	if f.openDelay > 0 {
		time.Sleep(f.openDelay)
	}
	f.mu.Lock()
	f.sinks[nativeID] = sink
	f.mu.Unlock()
	sink(EventUserMessage, UserMessagePayload{ItemID: "u1", Text: "history prompt"})
	sink(EventAssistantDelta, TextChunkPayload{ItemID: "a1", Delta: "history reply"})
	return SessionDetail{
		SessionSummary: SessionSummary{
			ID:           FormatSessionID(f.id, nativeID),
			Provider:     f.id,
			NativeID:     nativeID,
			Cwd:          cwd,
			Title:        "Loaded Session",
			Status:       StatusIdle,
			UpdatedAt:    time.Now().UTC(),
			Capabilities: f.Capabilities(),
		},
	}, nil
}

func (f *fakeAdapter) CloseSession(context.Context, string) error { return nil }

func (f *fakeAdapter) SendPrompt(_ context.Context, nativeID string, req PromptRequest) error {
	f.mu.Lock()
	sink := f.sinks[nativeID]
	f.mu.Unlock()
	if f.onPrompt != nil {
		f.onPrompt(nativeID, req, sink)
	}
	return nil
}

func (f *fakeAdapter) CancelTurn(_ context.Context, nativeID string) error {
	f.mu.Lock()
	sink := f.sinks[nativeID]
	f.mu.Unlock()
	if f.onCancel != nil {
		f.onCancel(nativeID, sink)
	}
	return nil
}

func (f *fakeAdapter) RespondApproval(_ context.Context, nativeID, approvalID, optionID string) error {
	f.mu.Lock()
	sink := f.sinks[nativeID]
	f.mu.Unlock()
	if f.onApprove != nil {
		f.onApprove(nativeID, approvalID, optionID, sink)
	}
	return nil
}

func (f *fakeAdapter) SetConfig(_ context.Context, _, configID, value string) ([]ConfigOption, error) {
	return []ConfigOption{{ID: configID, Name: configID, Category: configID, CurrentValue: value}}, nil
}

func (f *fakeAdapter) Shutdown() error { return nil }

func TestManagerApprovalStateMachineAndSinceSeqReplay(t *testing.T) {
	mgr := NewManager()
	adapter := newFakeAdapter(ProviderAgy)
	adapter.sessions = []SessionSummary{
		{
			ID:        "agy:older",
			Provider:  ProviderAgy,
			NativeID:  "older",
			Title:     "Older Idle",
			Status:    StatusIdle,
			UpdatedAt: time.Now().UTC(),
		},
	}
	adapter.onPrompt = func(nativeID string, req PromptRequest, sink EventSink) {
		sink(EventUserMessage, UserMessagePayload{ItemID: "u1", Text: req.Text})
		sink(EventApprovalRequested, ApprovalRequest{
			ApprovalID:     "perm-1",
			Title:          "Run echo",
			CommandPreview: "echo hi",
			Options:        []ApprovalOption{{ID: "allow", Label: "Allow", Kind: "allow_once"}},
		})
	}
	adapter.onApprove = func(nativeID, approvalID, optionID string, sink EventSink) {
		sink(EventApprovalResolved, ApprovalResolvedPayload{
			ApprovalID:       approvalID,
			SelectedOptionID: optionID,
			Outcome:          "selected",
		})
		sink(EventAssistantDelta, TextChunkPayload{ItemID: "a1", Delta: "hi"})
		sink(EventTurnCompleted, TurnCompletedPayload{StopReason: "end_turn"})
	}
	mgr.Register(adapter)

	changeID, changeCh := mgr.SubscribeChanges()
	defer mgr.UnsubscribeChanges(changeID)

	ctx := context.Background()
	detail, err := mgr.CreateSession(ctx, CreateSessionRequest{Provider: ProviderAgy, Cwd: "/tmp"})
	if err != nil {
		t.Fatal(err)
	}

	subID, evCh, subRes, err := mgr.Subscribe(ctx, detail.ID, "/tmp", 0)
	if err != nil {
		t.Fatal(err)
	}
	defer mgr.Unsubscribe(detail.ID, subID)

	if err := mgr.SendPrompt(ctx, detail.ID, "/tmp", PromptRequest{Text: "run echo"}); err != nil {
		t.Fatal(err)
	}

	// Verify approval_requested turns session blocked and sorts first in ListSessions.
	var seqAtApproval uint64
	deadline := time.After(2 * time.Second)
	for seqAtApproval == 0 {
		select {
		case ev := <-evCh:
			if ev.Type == EventApprovalRequested {
				seqAtApproval = ev.Seq
			}
		case <-deadline:
			t.Fatal("timed out waiting for approval_requested")
		}
	}

	_, list, err := mgr.ListSessions(ctx, ListOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if len(list) < 2 || list[0].ID != detail.ID || !list[0].Active || list[0].Status != StatusBlocked || len(list[0].PendingApprovals) != 1 {
		t.Fatalf("expected active blocked session first with 1 pending approval, got %+v", list)
	}
	if list[1].Active {
		t.Fatalf("expected unopened history session to have Active=false, got %+v", list[1])
	}

	// Respond approval and verify completion.
	if err := mgr.RespondApproval(ctx, detail.ID, "perm-1", "allow"); err != nil {
		t.Fatal(err)
	}

	var gotDone bool
	for !gotDone {
		select {
		case ev := <-evCh:
			if ev.Type == EventTurnCompleted {
				gotDone = true
			}
		case <-time.After(2 * time.Second):
			t.Fatal("timed out waiting for turn_completed")
		}
	}

	// Reconnect with sinceSeq = seqAtApproval should only return events strictly after approval_requested.
	subID2, _, res2, err := mgr.Subscribe(ctx, detail.ID, "/tmp", seqAtApproval)
	if err != nil {
		t.Fatal(err)
	}
	mgr.Unsubscribe(detail.ID, subID2)

	if subRes.SnapshotSeq != 0 {
		t.Fatalf("initial snapshot seq = %d, want 0", subRes.SnapshotSeq)
	}
	if len(res2.Events) != 3 {
		t.Fatalf("expected 3 incremental events after approval_requested, got %d", len(res2.Events))
	}
	if res2.Events[0].Type != EventApprovalResolved || res2.Events[2].Type != EventTurnCompleted {
		t.Fatalf("unexpected incremental event sequence: %v -> %v", res2.Events[0].Type, res2.Events[2].Type)
	}
	if res2.Detail.Status != StatusDone || len(res2.Detail.PendingApprovals) != 0 {
		t.Fatalf("expected status done and 0 approvals, got status=%s approvals=%d", res2.Detail.Status, len(res2.Detail.PendingApprovals))
	}

	// Drain at least one broadcast change notification.
	select {
	case <-changeCh:
	default:
		t.Fatal("expected at least one SessionChangeEvent broadcast")
	}
}

func TestManagerConcurrentOpenSingleflight(t *testing.T) {
	mgr := NewManager()
	adapter := newFakeAdapter(ProviderAgy)
	adapter.openDelay = 40 * time.Millisecond
	mgr.Register(adapter)

	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			subID, _, res, err := mgr.Subscribe(context.Background(), "agy:existing-1", "/tmp", 0)
			if err != nil {
				t.Errorf("subscribe failed: %v", err)
				return
			}
			mgr.Unsubscribe("agy:existing-1", subID)
			if len(res.Events) != 2 {
				t.Errorf("expected 2 replayed events, got %d", len(res.Events))
			}
		}()
	}
	wg.Wait()

	if got := adapter.openCalls.Load(); got != 1 {
		t.Fatalf("expected OpenSession called exactly once across concurrent subscribers, got %d", got)
	}
}
