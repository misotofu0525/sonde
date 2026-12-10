package session

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"sync"
	"time"
)

const defaultEventBufferCap = 2000

// SubscribeResult is returned synchronously on Subscribe so clients get the
// session metadata + buffered/replayed events in one round-trip.
type SubscribeResult struct {
	Detail      SessionDetail `json:"session"`
	SnapshotSeq uint64        `json:"snapshot_seq"`
	Events      []Event       `json:"events"`
	Truncated   bool          `json:"truncated,omitempty"`
}

// SessionChangeEvent is pushed whenever a live session's summary changes
// (status transition, new title, approval requested/resolved).
type SessionChangeEvent struct {
	Session SessionSummary `json:"session"`
}

type openSession struct {
	id         string
	provider   ProviderID
	nativeID   string
	adapter    ProviderAdapter
	detail     SessionDetail
	nextSeq    uint64
	events     []Event
	eventCap   int
	subs       map[uint64]chan Event
	mu         sync.RWMutex
	openLoaded bool
}

func (os *openSession) appendEvent(et EventType, payload any) (Event, *SessionSummary) {
	raw, err := json.Marshal(payload)
	if err != nil {
		raw = []byte("{}")
	}

	os.mu.Lock()
	os.nextSeq++
	ev := Event{
		SessionID: os.id,
		Seq:       os.nextSeq,
		Timestamp: time.Now().UTC(),
		Type:      et,
		Payload:   raw,
	}
	os.events = append(os.events, ev)
	if len(os.events) > os.eventCap {
		drop := len(os.events) - os.eventCap
		os.events = append([]Event(nil), os.events[drop:]...)
	}

	summaryChanged := os.applyStateTransitionLocked(et, payload, ev.Timestamp)
	var changedSummary *SessionSummary
	if summaryChanged {
		cp := os.detail.SessionSummary
		cp.PendingApprovals = append([]ApprovalRequest(nil), os.detail.PendingApprovals...)
		changedSummary = &cp
	}

	subs := make([]chan Event, 0, len(os.subs))
	for _, ch := range os.subs {
		subs = append(subs, ch)
	}
	os.mu.Unlock()

	for _, ch := range subs {
		select {
		case ch <- ev:
		default:
			// Slow consumer: drop oldest buffered item to keep live stream flowing.
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- ev:
			default:
			}
		}
	}
	return ev, changedSummary
}

func (os *openSession) applyStateTransitionLocked(et EventType, payload any, ts time.Time) bool {
	changed := false
	os.detail.UpdatedAt = ts

	switch et {
	case EventApprovalRequested:
		var req ApprovalRequest
		switch v := payload.(type) {
		case ApprovalRequest:
			req = v
		case *ApprovalRequest:
			if v != nil {
				req = *v
			}
		}
		if req.ApprovalID != "" {
			if req.CreatedAt.IsZero() {
				req.CreatedAt = ts
			}
			replaced := false
			for i := range os.detail.PendingApprovals {
				if os.detail.PendingApprovals[i].ApprovalID == req.ApprovalID {
					os.detail.PendingApprovals[i] = req
					replaced = true
					break
				}
			}
			if !replaced {
				os.detail.PendingApprovals = append(os.detail.PendingApprovals, req)
			}
			if os.detail.Status != StatusBlocked {
				os.detail.Status = StatusBlocked
			}
			changed = true
		}

	case EventApprovalResolved:
		var res ApprovalResolvedPayload
		switch v := payload.(type) {
		case ApprovalResolvedPayload:
			res = v
		case *ApprovalResolvedPayload:
			if v != nil {
				res = *v
			}
		}
		if res.ApprovalID != "" {
			filtered := os.detail.PendingApprovals[:0]
			for _, p := range os.detail.PendingApprovals {
				if p.ApprovalID != res.ApprovalID {
					filtered = append(filtered, p)
				}
			}
			os.detail.PendingApprovals = filtered
			if len(os.detail.PendingApprovals) == 0 && os.detail.Status == StatusBlocked {
				os.detail.Status = StatusWorking
			}
			changed = true
		}

	case EventUsageUpdated:
		var u Usage
		switch v := payload.(type) {
		case Usage:
			u = v
		case *Usage:
			if v != nil {
				u = *v
			}
		}
		if os.detail.Usage == nil {
			os.detail.Usage = &Usage{}
		}
		if u.UsedTokens > 0 {
			os.detail.Usage.UsedTokens = u.UsedTokens
		}
		if u.ContextWindow > 0 {
			os.detail.Usage.ContextWindow = u.ContextWindow
		}
		if u.InputTokens > 0 {
			os.detail.Usage.InputTokens = u.InputTokens
		}
		if u.OutputTokens > 0 {
			os.detail.Usage.OutputTokens = u.OutputTokens
		}
		if u.CachedTokens > 0 {
			os.detail.Usage.CachedTokens = u.CachedTokens
		}
		if u.ThoughtTokens > 0 {
			os.detail.Usage.ThoughtTokens = u.ThoughtTokens
		}

	case EventSessionMeta:
		var meta SessionMetaPayload
		switch v := payload.(type) {
		case SessionMetaPayload:
			meta = v
		case *SessionMetaPayload:
			if v != nil {
				meta = *v
			}
		}
		if meta.Title != nil && *meta.Title != os.detail.Title {
			os.detail.Title = *meta.Title
			changed = true
		}
		if meta.Status != nil && *meta.Status != os.detail.Status {
			if len(os.detail.PendingApprovals) == 0 || *meta.Status == StatusBlocked {
				os.detail.Status = *meta.Status
				changed = true
			}
		}
		if meta.Model != nil && *meta.Model != os.detail.Model {
			os.detail.Model = *meta.Model
			changed = true
		}
		if meta.Mode != nil && *meta.Mode != os.detail.Mode {
			os.detail.Mode = *meta.Mode
			changed = true
		}
		if meta.SkipPermissions != nil && *meta.SkipPermissions != os.detail.SkipPermissions {
			os.detail.SkipPermissions = *meta.SkipPermissions
			changed = true
		}
		if len(meta.ConfigOptions) > 0 {
			os.detail.ConfigOptions = meta.ConfigOptions
			for _, opt := range meta.ConfigOptions {
				switch opt.Category {
				case "model":
					if opt.CurrentValue != "" {
						os.detail.Model = opt.CurrentValue
					}
				case "mode":
					if opt.CurrentValue != "" {
						os.detail.Mode = opt.CurrentValue
					}
				case ConfigCategoryPermissions:
					if opt.ID == ConfigIDSkipPermissions {
						os.detail.SkipPermissions = opt.CurrentValue == "on" || opt.CurrentValue == "true"
					}
				}
			}
			changed = true
		}
		if len(meta.Commands) > 0 {
			os.detail.Commands = meta.Commands
		}

	case EventTurnCompleted:
		var tc TurnCompletedPayload
		switch v := payload.(type) {
		case TurnCompletedPayload:
			tc = v
		case *TurnCompletedPayload:
			if v != nil {
				tc = *v
			}
		}
		os.detail.PendingApprovals = nil
		if tc.Usage != nil {
			if os.detail.Usage == nil {
				os.detail.Usage = &Usage{}
			}
			if tc.Usage.InputTokens > 0 {
				os.detail.Usage.InputTokens = tc.Usage.InputTokens
			}
			if tc.Usage.OutputTokens > 0 {
				os.detail.Usage.OutputTokens = tc.Usage.OutputTokens
			}
			if tc.Usage.CachedTokens > 0 {
				os.detail.Usage.CachedTokens = tc.Usage.CachedTokens
			}
			if tc.Usage.ThoughtTokens > 0 {
				os.detail.Usage.ThoughtTokens = tc.Usage.ThoughtTokens
			}
		}
		switch tc.StopReason {
		case "error":
			os.detail.Status = StatusError
		case "cancelled":
			os.detail.Status = StatusIdle
		default:
			os.detail.Status = StatusDone
		}
		changed = true
	}

	return changed
}

// Manager coordinates all registered ProviderAdapters, active session event
// streams, replay buffers, and WS broadcast listeners.
type Manager struct {
	mu              sync.RWMutex
	providers       map[ProviderID]ProviderAdapter
	providerOrder   []ProviderID
	open            map[string]*openSession
	opening         map[string]chan struct{}
	changeListeners map[uint64]chan SessionChangeEvent
	nextSubID       uint64
}

func NewManager() *Manager {
	return &Manager{
		providers:       make(map[ProviderID]ProviderAdapter),
		open:            make(map[string]*openSession),
		opening:         make(map[string]chan struct{}),
		changeListeners: make(map[uint64]chan SessionChangeEvent),
	}
}

func (m *Manager) Register(adapter ProviderAdapter) {
	m.mu.Lock()
	defer m.mu.Unlock()
	id := adapter.ID()
	if _, exists := m.providers[id]; !exists {
		m.providerOrder = append(m.providerOrder, id)
	}
	m.providers[id] = adapter
}

func (m *Manager) Providers(ctx context.Context) []ProviderInfo {
	m.mu.RLock()
	order := append([]ProviderID(nil), m.providerOrder...)
	adapters := make([]ProviderAdapter, 0, len(order))
	for _, id := range order {
		adapters = append(adapters, m.providers[id])
	}
	m.mu.RUnlock()

	out := make([]ProviderInfo, 0, len(adapters))
	for _, a := range adapters {
		ok, detail := a.Available(ctx)
		out = append(out, ProviderInfo{
			ID:           a.ID(),
			Available:    ok,
			Detail:       detail,
			Capabilities: a.Capabilities(),
		})
	}
	return out
}

func (m *Manager) ListSessions(ctx context.Context, opts ListOptions) ([]ProviderInfo, []SessionSummary, error) {
	infos := m.Providers(ctx)

	m.mu.RLock()
	var targets []ProviderAdapter
	for _, info := range infos {
		if !info.Available {
			continue
		}
		if opts.Provider != "" && info.ID != opts.Provider {
			continue
		}
		if a, ok := m.providers[info.ID]; ok {
			targets = append(targets, a)
		}
	}
	liveOverlay := make(map[string]SessionSummary, len(m.open))
	for id, os := range m.open {
		os.mu.RLock()
		cp := os.detail.SessionSummary
		cp.Active = true
		cp.PendingApprovals = append([]ApprovalRequest(nil), os.detail.PendingApprovals...)
		os.mu.RUnlock()
		liveOverlay[id] = cp
	}
	m.mu.RUnlock()

	merged := make(map[string]SessionSummary)
	var firstErr error
	for _, a := range targets {
		list, err := a.ListSessions(ctx, opts)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		for _, s := range list {
			if s.ID == "" {
				s.ID = FormatSessionID(a.ID(), s.NativeID)
			}
			merged[s.ID] = s
		}
	}

	// Overlay in-memory live status (working / blocked / pending approvals / fresh titles).
	for id, live := range liveOverlay {
		if opts.Provider != "" && live.Provider != opts.Provider {
			continue
		}
		if existing, ok := merged[id]; ok {
			if live.Title == "" {
				live.Title = existing.Title
			}
			if live.Cwd == "" {
				live.Cwd = existing.Cwd
			}
		}
		merged[id] = live
	}

	result := make([]SessionSummary, 0, len(merged))
	for _, s := range merged {
		result = append(result, s)
	}
	sort.Slice(result, func(i, j int) bool {
		if result[i].Active != result[j].Active {
			return result[i].Active
		}
		pi := statusSortPriority(result[i].Status)
		pj := statusSortPriority(result[j].Status)
		if pi != pj {
			return pi < pj
		}
		return result[i].UpdatedAt.After(result[j].UpdatedAt)
	})
	if opts.Limit > 0 && len(result) > opts.Limit {
		result = result[:opts.Limit]
	}
	if len(result) == 0 && firstErr != nil {
		return infos, nil, firstErr
	}
	return infos, result, nil
}

func statusSortPriority(s SessionStatus) int {
	switch s {
	case StatusBlocked:
		return 0
	case StatusWorking:
		return 1
	case StatusError:
		return 2
	case StatusDone:
		return 3
	default:
		return 4
	}
}

func (m *Manager) CreateSession(ctx context.Context, req CreateSessionRequest) (SessionDetail, error) {
	m.mu.RLock()
	adapter, ok := m.providers[req.Provider]
	m.mu.RUnlock()
	if !ok {
		return SessionDetail{}, fmt.Errorf("unknown provider %q", req.Provider)
	}

	os := &openSession{
		provider: req.Provider,
		adapter:  adapter,
		eventCap: defaultEventBufferCap,
		subs:     make(map[uint64]chan Event),
	}

	sink := m.makeSink(os)
	detail, err := adapter.CreateSession(ctx, req, sink)
	if err != nil {
		return SessionDetail{}, err
	}
	if detail.ID == "" {
		detail.ID = FormatSessionID(req.Provider, detail.NativeID)
	}
	if detail.Status == "" {
		detail.Status = StatusIdle
	}
	if detail.UpdatedAt.IsZero() {
		detail.UpdatedAt = time.Now().UTC()
	}
	detail.Active = true

	os.mu.Lock()
	os.id = detail.ID
	os.nativeID = detail.NativeID
	os.detail = detail
	os.openLoaded = true
	// Patch SessionID onto any early notifications emitted during CreateSession.
	for i := range os.events {
		os.events[i].SessionID = detail.ID
	}
	snapDetail := os.cloneDetailLocked()
	os.mu.Unlock()

	m.mu.Lock()
	m.open[detail.ID] = os
	m.mu.Unlock()

	m.broadcastChange(snapDetail.SessionSummary)
	return snapDetail, nil
}

func (m *Manager) Subscribe(
	ctx context.Context,
	sessionID string,
	cwd string,
	sinceSeq uint64,
) (uint64, <-chan Event, SubscribeResult, error) {
	os, err := m.ensureOpen(ctx, sessionID, cwd)
	if err != nil {
		return 0, nil, SubscribeResult{}, err
	}

	m.mu.Lock()
	m.nextSubID++
	subID := m.nextSubID
	m.mu.Unlock()

	ch := make(chan Event, 128)

	os.mu.Lock()
	os.subs[subID] = ch
	snapSeq := os.nextSeq
	detail := os.cloneDetailLocked()

	var replay []Event
	truncated := false
	if len(os.events) > 0 {
		firstSeq := os.events[0].Seq
		if sinceSeq == 0 {
			replay = append([]Event(nil), os.events...)
		} else if sinceSeq < firstSeq-1 {
			truncated = true
			replay = append([]Event(nil), os.events...)
		} else {
			for _, ev := range os.events {
				if ev.Seq > sinceSeq {
					replay = append(replay, ev)
				}
			}
		}
	}
	os.mu.Unlock()

	return subID, ch, SubscribeResult{
		Detail:      detail,
		SnapshotSeq: snapSeq,
		Events:      replay,
		Truncated:   truncated,
	}, nil
}

func (m *Manager) Unsubscribe(sessionID string, subID uint64) {
	m.mu.RLock()
	os := m.open[sessionID]
	m.mu.RUnlock()
	if os == nil {
		return
	}
	os.mu.Lock()
	if ch, ok := os.subs[subID]; ok {
		delete(os.subs, subID)
		close(ch)
	}
	os.mu.Unlock()
}

func (m *Manager) SendPrompt(ctx context.Context, sessionID string, cwd string, req PromptRequest) error {
	os, err := m.ensureOpen(ctx, sessionID, cwd)
	if err != nil {
		return err
	}

	working := StatusWorking
	os.appendEvent(EventSessionMeta, SessionMetaPayload{Status: &working})
	m.broadcastSession(os)

	if err := os.adapter.SendPrompt(ctx, os.nativeID, req); err != nil {
		os.appendEvent(EventTurnCompleted, TurnCompletedPayload{
			StopReason: "error",
			Error:      err.Error(),
		})
		m.broadcastSession(os)
		return err
	}
	return nil
}

func (m *Manager) CancelTurn(ctx context.Context, sessionID string) error {
	os, err := m.getOpen(sessionID)
	if err != nil {
		return err
	}
	return os.adapter.CancelTurn(ctx, os.nativeID)
}

func (m *Manager) RespondApproval(ctx context.Context, sessionID string, approvalID string, optionID string) error {
	os, err := m.getOpen(sessionID)
	if err != nil {
		return err
	}
	return os.adapter.RespondApproval(ctx, os.nativeID, approvalID, optionID)
}

func (m *Manager) SetConfig(ctx context.Context, sessionID string, cwd string, configID string, value string) ([]ConfigOption, error) {
	os, err := m.ensureOpen(ctx, sessionID, cwd)
	if err != nil {
		return nil, err
	}
	opts, err := os.adapter.SetConfig(ctx, os.nativeID, configID, value)
	if err != nil {
		return nil, err
	}
	if len(opts) > 0 {
		_, summary := os.appendEvent(EventSessionMeta, SessionMetaPayload{ConfigOptions: opts})
		if summary != nil {
			m.broadcastChange(*summary)
		}
	}
	return opts, nil
}

func (m *Manager) SubscribeChanges() (uint64, <-chan SessionChangeEvent) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.nextSubID++
	id := m.nextSubID
	ch := make(chan SessionChangeEvent, 32)
	m.changeListeners[id] = ch
	return id, ch
}

func (m *Manager) UnsubscribeChanges(id uint64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if ch, ok := m.changeListeners[id]; ok {
		delete(m.changeListeners, id)
		close(ch)
	}
}

func (m *Manager) Shutdown() {
	m.mu.RLock()
	adapters := make([]ProviderAdapter, 0, len(m.providers))
	for _, a := range m.providers {
		adapters = append(adapters, a)
	}
	m.mu.RUnlock()

	for _, a := range adapters {
		_ = a.Shutdown()
	}
}

func (m *Manager) getOpen(sessionID string) (*openSession, error) {
	m.mu.RLock()
	os := m.open[sessionID]
	m.mu.RUnlock()
	if os == nil {
		return nil, fmt.Errorf("session %q is not open", sessionID)
	}
	return os, nil
}

func (m *Manager) ensureOpen(ctx context.Context, sessionID string, cwd string) (*openSession, error) {
	for {
		m.mu.Lock()
		if existing := m.open[sessionID]; existing != nil {
			m.mu.Unlock()
			return existing, nil
		}
		if waitCh, inFlight := m.opening[sessionID]; inFlight {
			m.mu.Unlock()
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-waitCh:
				continue
			}
		}
		waitCh := make(chan struct{})
		m.opening[sessionID] = waitCh
		m.mu.Unlock()

		os, err := m.openNewSession(ctx, sessionID, cwd)

		m.mu.Lock()
		if err == nil && os != nil {
			m.open[sessionID] = os
		}
		delete(m.opening, sessionID)
		close(waitCh)
		m.mu.Unlock()

		return os, err
	}
}

func (m *Manager) openNewSession(ctx context.Context, sessionID string, cwd string) (*openSession, error) {
	providerID, nativeID, err := ParseSessionID(sessionID)
	if err != nil {
		return nil, err
	}

	m.mu.RLock()
	adapter, ok := m.providers[providerID]
	m.mu.RUnlock()
	if !ok {
		return nil, fmt.Errorf("unknown provider %q", providerID)
	}

	os := &openSession{
		id:       sessionID,
		provider: providerID,
		nativeID: nativeID,
		adapter:  adapter,
		eventCap: defaultEventBufferCap,
		subs:     make(map[uint64]chan Event),
	}

	sink := m.makeSink(os)
	detail, err := adapter.OpenSession(ctx, nativeID, cwd, sink)
	if err != nil {
		return nil, err
	}
	if detail.ID == "" {
		detail.ID = sessionID
	}
	if detail.Status == "" {
		detail.Status = StatusIdle
	}
	if detail.UpdatedAt.IsZero() {
		detail.UpdatedAt = time.Now().UTC()
	}
	detail.Active = true

	os.mu.Lock()
	// Preserve any metadata updated during OpenSession replay (e.g., commands, title).
	if os.detail.Title != "" && detail.Title == "" {
		detail.Title = os.detail.Title
	}
	if len(os.detail.Commands) > 0 && len(detail.Commands) == 0 {
		detail.Commands = os.detail.Commands
	}
	if len(os.detail.PendingApprovals) > 0 {
		detail.PendingApprovals = os.detail.PendingApprovals
		detail.Status = StatusBlocked
	}
	detail.Active = true
	os.detail = detail
	os.openLoaded = true
	os.mu.Unlock()

	return os, nil
}

func (m *Manager) makeSink(os *openSession) EventSink {
	return func(eventType EventType, payload any) {
		_, summary := os.appendEvent(eventType, payload)
		if summary != nil {
			m.broadcastChange(*summary)
		}
	}
}

func (m *Manager) broadcastSession(os *openSession) {
	os.mu.RLock()
	cp := os.detail.SessionSummary
	cp.PendingApprovals = append([]ApprovalRequest(nil), os.detail.PendingApprovals...)
	os.mu.RUnlock()
	m.broadcastChange(cp)
}

func (m *Manager) broadcastChange(summary SessionSummary) {
	m.mu.RLock()
	listeners := make([]chan SessionChangeEvent, 0, len(m.changeListeners))
	for _, ch := range m.changeListeners {
		listeners = append(listeners, ch)
	}
	m.mu.RUnlock()

	ev := SessionChangeEvent{Session: summary}
	for _, ch := range listeners {
		select {
		case ch <- ev:
		default:
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- ev:
			default:
			}
		}
	}
}

func (os *openSession) cloneDetailLocked() SessionDetail {
	cp := os.detail
	cp.PendingApprovals = append([]ApprovalRequest(nil), os.detail.PendingApprovals...)
	cp.ConfigOptions = append([]ConfigOption(nil), os.detail.ConfigOptions...)
	cp.Commands = append([]SlashCommand(nil), os.detail.Commands...)
	if os.detail.Usage != nil {
		u := *os.detail.Usage
		cp.Usage = &u
	}
	return cp
}

var ErrNotSupported = errors.New("operation not supported by provider")
