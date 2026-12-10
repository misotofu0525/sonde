package server

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"

	"github.com/misotofu/sonde/sonded/internal/session"
)

type v2SubEntry struct {
	subID  uint64
	cancel context.CancelFunc
}

func (s *Server) capabilities() []string {
	caps := []string{"herdr_v1", "pty_v1"}
	if s.sessions != nil {
		caps = append(caps, "sessions_v2", "approvals_v2")
	}
	return caps
}

func (s *Server) providerInfos(ctx context.Context) []session.ProviderInfo {
	if s.sessions == nil {
		return nil
	}
	return s.sessions.Providers(ctx)
}

func (s *Server) handleV2Sessions(w http.ResponseWriter, r *http.Request) {
	if s.sessions == nil {
		http.Error(w, "sessions_v2 disabled", http.StatusNotImplemented)
		return
	}
	opts := session.ListOptions{
		Provider: session.ProviderID(strings.TrimSpace(r.URL.Query().Get("provider"))),
		Cwd:      strings.TrimSpace(r.URL.Query().Get("cwd")),
		Limit:    50,
	}
	providers, list, err := s.sessions.ListSessions(r.Context(), opts)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"providers": providers,
		"sessions":  list,
	})
}

func (ws *wsSession) dispatchV2(msg wsClientMsg) bool {
	switch msg.Type {
	case "v2_list_sessions":
		ws.handleV2ListSessions(msg)
		return true
	case "v2_create_session":
		ws.handleV2CreateSession(msg)
		return true
	case "v2_subscribe_session":
		ws.handleV2SubscribeSession(msg)
		return true
	case "v2_unsubscribe_session":
		ws.handleV2UnsubscribeSession(msg.SessionID)
		return true
	case "v2_send_prompt":
		ws.handleV2SendPrompt(msg)
		return true
	case "v2_cancel_turn":
		ws.handleV2CancelTurn(msg)
		return true
	case "v2_respond_approval":
		ws.handleV2RespondApproval(msg)
		return true
	case "v2_set_config":
		ws.handleV2SetConfig(msg)
		return true
	default:
		return false
	}
}

func (ws *wsSession) requireSessions(reqID string) *session.Manager {
	if ws.server.sessions == nil {
		ws.replyRPC(reqID, nil, errors.New("sessions_v2 not enabled on host"))
		return nil
	}
	return ws.server.sessions
}

func (ws *wsSession) handleV2ListSessions(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	opts := session.ListOptions{
		Provider: session.ProviderID(strings.TrimSpace(msg.Provider)),
		Cwd:      strings.TrimSpace(msg.Cwd),
		Limit:    msg.Limit,
	}
	if opts.Limit <= 0 {
		opts.Limit = 50
	}
	providers, list, err := mgr.ListSessions(ws.ctx, opts)
	if err != nil {
		ws.replyRPC(msg.ReqID, map[string]any{"providers": providers}, err)
		return
	}
	ws.replyRPC(msg.ReqID, map[string]any{
		"providers": providers,
		"sessions":  list,
	}, nil)
}

func (ws *wsSession) handleV2CreateSession(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	cwd := strings.TrimSpace(msg.Cwd)
	if cwd != "" {
		cwd = ws.server.resolvePath(cwd)
	}
	detail, err := mgr.CreateSession(ws.ctx, session.CreateSessionRequest{
		Provider:        session.ProviderID(strings.TrimSpace(msg.Provider)),
		Cwd:             cwd,
		Model:           strings.TrimSpace(msg.Model),
		Mode:            strings.TrimSpace(msg.Mode),
		SkipPermissions: msg.SkipPermissions,
	})
	if err != nil {
		ws.replyRPC(msg.ReqID, nil, err)
		return
	}
	ws.replyRPC(msg.ReqID, map[string]any{"session": detail}, nil)
}

func (ws *wsSession) handleV2SubscribeSession(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	sid := strings.TrimSpace(msg.SessionID)
	if sid == "" {
		ws.replyRPC(msg.ReqID, nil, errors.New("missing session_id"))
		return
	}
	ws.handleV2UnsubscribeSession(sid)

	cwd := strings.TrimSpace(msg.Cwd)
	if cwd != "" {
		cwd = ws.server.resolvePath(cwd)
	}

	subID, ch, res, err := mgr.Subscribe(ws.ctx, sid, cwd, msg.SinceSeq)
	if err != nil {
		ws.replyRPC(msg.ReqID, nil, err)
		return
	}

	pumpCtx, pumpCancel := context.WithCancel(ws.ctx)
	ws.subMu.Lock()
	ws.v2Subs[sid] = v2SubEntry{subID: subID, cancel: pumpCancel}
	ws.subMu.Unlock()

	ws.replyRPC(msg.ReqID, res, nil)

	go func() {
		for {
			select {
			case <-pumpCtx.Done():
				return
			case ev, ok := <-ch:
				if !ok {
					return
				}
				if err := ws.sendJSON(map[string]any{
					"type":       "v2_event",
					"session_id": sid,
					"event":      ev,
				}); err != nil {
					return
				}
			}
		}
	}()
}

func (ws *wsSession) handleV2UnsubscribeSession(sessionID string) {
	if sessionID == "" || ws.server.sessions == nil {
		return
	}
	ws.subMu.Lock()
	entry, ok := ws.v2Subs[sessionID]
	if ok {
		delete(ws.v2Subs, sessionID)
	}
	ws.subMu.Unlock()
	if ok {
		entry.cancel()
		ws.server.sessions.Unsubscribe(sessionID, entry.subID)
	}
}

func (ws *wsSession) handleV2SendPrompt(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	sid := strings.TrimSpace(msg.SessionID)
	if sid == "" {
		ws.replyRPC(msg.ReqID, nil, errors.New("missing session_id"))
		return
	}
	cwd := strings.TrimSpace(msg.Cwd)
	if cwd != "" {
		cwd = ws.server.resolvePath(cwd)
	}
	atts := make([]session.PromptAttachment, 0, len(msg.Attachments))
	for _, a := range msg.Attachments {
		if strings.TrimSpace(a.Path) != "" {
			a.Path = ws.server.resolvePath(a.Path)
			atts = append(atts, a)
		}
	}
	err := mgr.SendPrompt(ws.ctx, sid, cwd, session.PromptRequest{
		Text:        msg.Text,
		Attachments: atts,
	})
	ws.replyRPC(msg.ReqID, map[string]any{"ok": err == nil}, err)
}

func (ws *wsSession) handleV2CancelTurn(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	err := mgr.CancelTurn(ws.ctx, strings.TrimSpace(msg.SessionID))
	ws.replyRPC(msg.ReqID, map[string]any{"ok": err == nil}, err)
}

func (ws *wsSession) handleV2RespondApproval(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	err := mgr.RespondApproval(
		ws.ctx,
		strings.TrimSpace(msg.SessionID),
		strings.TrimSpace(msg.ApprovalID),
		strings.TrimSpace(msg.OptionID),
	)
	ws.replyRPC(msg.ReqID, map[string]any{"ok": err == nil}, err)
}

func (ws *wsSession) handleV2SetConfig(msg wsClientMsg) {
	mgr := ws.requireSessions(msg.ReqID)
	if mgr == nil {
		return
	}
	cwd := strings.TrimSpace(msg.Cwd)
	if cwd != "" {
		cwd = ws.server.resolvePath(cwd)
	}
	opts, err := mgr.SetConfig(
		ws.ctx,
		strings.TrimSpace(msg.SessionID),
		cwd,
		strings.TrimSpace(msg.ConfigID),
		strings.TrimSpace(msg.Value),
	)
	if err != nil {
		ws.replyRPC(msg.ReqID, nil, err)
		return
	}
	ws.replyRPC(msg.ReqID, map[string]any{"config_options": opts}, nil)
}
