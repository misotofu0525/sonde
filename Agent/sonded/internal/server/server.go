package server

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/draw"
	"image/jpeg"
	_ "image/gif"
	_ "image/png"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/creack/pty"
	"github.com/gorilla/websocket"
	"github.com/misotofu/sonde/sonded/internal/auth"
	"github.com/misotofu/sonde/sonded/internal/herdr"
	"github.com/misotofu/sonde/sonded/internal/session"
)

const (
	Version        = "0.2.0"
	ProtocolVer    = 2
	MaxUploadBytes = 200 * 1024 * 1024
)

type Server struct {
	verifier *auth.Verifier
	hub      *herdr.Hub
	sessions *session.Manager
	homeDir  string
	upgrader websocket.Upgrader
}

func New(verifier *auth.Verifier, hub *herdr.Hub) *Server {
	home, _ := os.UserHomeDir()
	return &Server{
		verifier: verifier,
		hub:      hub,
		homeDir:  home,
		upgrader: websocket.Upgrader{
			ReadBufferSize:    32 * 1024,
			WriteBufferSize:   64 * 1024,
			EnableCompression: true,
			CheckOrigin:       func(r *http.Request) bool { return true },
		},
	}
}

func (s *Server) WithSessions(mgr *session.Manager) *Server {
	s.sessions = mgr
	return s
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/health", s.handleHealth)
	mux.HandleFunc("/v1/ws", s.requireAuth(s.handleWS))
	mux.HandleFunc("/v1/snapshot", s.requireAuth(s.handleSnapshot))
	mux.HandleFunc("/v1/stat", s.requireAuth(s.handleStat))
	mux.HandleFunc("/v1/file", s.requireAuth(s.handleFile))
	mux.HandleFunc("/v1/thumb", s.requireAuth(s.handleThumb))
	mux.HandleFunc("/v1/upload", s.requireAuth(s.handleUpload))
	mux.HandleFunc("/v1/dir", s.requireAuth(s.handleDir))
	mux.HandleFunc("/v1/tcp-tunnel", s.requireAuth(s.handleTCPTunnel))
	mux.HandleFunc("/v2/sessions", s.requireAuth(s.handleV2Sessions))
	return mux
}

func (s *Server) requireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := s.verifier.VerifyRequest(r); err != nil {
			log.Printf("[edge] auth denied %s %s from %s: %v", r.Method, r.URL.Path, r.RemoteAddr, err)
			http.Error(w, "unauthorized: "+err.Error(), http.StatusUnauthorized)
			return
		}
		next(w, r)
	}
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	log.Printf("[edge] health ok from %s", r.RemoteAddr)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"ok":           true,
		"version":      Version,
		"protocol":     ProtocolVer,
		"capabilities": s.capabilities(),
	})
}

func (s *Server) handleSnapshot(w http.ResponseWriter, r *http.Request) {
	snap := s.hub.RefreshSnapshot(r.Context())
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"home_dir":        s.homeDir,
		"herdr_available": snap.Available,
		"herdr_bin":       s.hub.Client().HerdrBin(),
		"snapshot":        snap.Snapshot,
		"previews":        snap.Previews,
	})
}

func (s *Server) resolvePath(raw string) string {
	p := strings.TrimSpace(raw)
	if p == "" || p == "~" {
		return s.homeDir
	}
	if strings.HasPrefix(p, "~/") {
		p = filepath.Join(s.homeDir, p[2:])
	}
	if abs, err := filepath.Abs(p); err == nil {
		return abs
	}
	return p
}

func (s *Server) handleStat(w http.ResponseWriter, r *http.Request) {
	rawPath := r.URL.Query().Get("path")
	if strings.TrimSpace(rawPath) == "" {
		http.Error(w, "missing path", http.StatusBadRequest)
		return
	}
	resolved := s.resolvePath(rawPath)
	info, err := os.Stat(resolved)
	if err != nil {
		if os.IsNotExist(err) {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"resolved_path": resolved,
		"size":          info.Size(),
		"is_dir":        info.IsDir(),
		"mtime":         info.ModTime().Unix(),
	})
}

func (s *Server) handleFile(w http.ResponseWriter, r *http.Request) {
	rawPath := r.URL.Query().Get("path")
	if strings.TrimSpace(rawPath) == "" {
		http.Error(w, "missing path", http.StatusBadRequest)
		return
	}
	resolved := s.resolvePath(rawPath)
	info, err := os.Stat(resolved)
	if err != nil {
		if os.IsNotExist(err) {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}
	if info.IsDir() {
		http.Error(w, "path is a directory", http.StatusBadRequest)
		return
	}
	f, err := os.Open(resolved)
	if err != nil {
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}
	defer f.Close()
	w.Header().Set("X-Sonde-Resolved-Path", resolved)
	http.ServeContent(w, r, filepath.Base(resolved), info.ModTime(), f)
}

func (s *Server) handleThumb(w http.ResponseWriter, r *http.Request) {
	rawPath := r.URL.Query().Get("path")
	if strings.TrimSpace(rawPath) == "" {
		http.Error(w, "missing path", http.StatusBadRequest)
		return
	}
	maxSide, _ := strconv.Atoi(r.URL.Query().Get("max"))
	if maxSide <= 0 || maxSide > 2400 {
		maxSide = 1600
	}
	resolved := s.resolvePath(rawPath)
	info, err := os.Stat(resolved)
	if err != nil {
		if os.IsNotExist(err) {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}
	if info.IsDir() || info.Size() > 50*1024*1024 {
		http.Error(w, "unsupported thumbnail target", http.StatusBadRequest)
		return
	}
	f, err := os.Open(resolved)
	if err != nil {
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}
	defer f.Close()

	src, _, err := image.Decode(f)
	if err != nil {
		// Fall back to serving original bytes if format isn't Go-decodable (e.g. WebP/HEIC)
		_, _ = f.Seek(0, io.SeekStart)
		http.ServeContent(w, r, filepath.Base(resolved), info.ModTime(), f)
		return
	}

	bounds := src.Bounds()
	w0, h0 := bounds.Dx(), bounds.Dy()
	dst := src
	if w0 > maxSide || h0 > maxSide {
		var nw, nh int
		if w0 >= h0 {
			nw = maxSide
			nh = max(1, h0*maxSide/w0)
		} else {
			nh = maxSide
			nw = max(1, w0*maxSide/h0)
		}
		dst = resizeBilinear(src, nw, nh)
	}

	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, dst, &jpeg.Options{Quality: 82}); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Content-Length", strconv.Itoa(buf.Len()))
	_, _ = w.Write(buf.Bytes())
}

func resizeBilinear(src image.Image, nw, nh int) image.Image {
	sb := src.Bounds()
	sw, sh := sb.Dx(), sb.Dy()
	rgba := image.NewRGBA(image.Rect(0, 0, sw, sh))
	draw.Draw(rgba, rgba.Bounds(), src, sb.Min, draw.Src)

	out := image.NewRGBA(image.Rect(0, 0, nw, nh))
	xRatio := float64(sw) / float64(nw)
	yRatio := float64(sh) / float64(nh)
	for y := 0; y < nh; y++ {
		sy := min(sh-1, int(float64(y)*yRatio))
		for x := 0; x < nw; x++ {
			sx := min(sw-1, int(float64(x)*xRatio))
			si := sy*rgba.Stride + sx*4
			di := y*out.Stride + x*4
			copy(out.Pix[di:di+4], rgba.Pix[si:si+4])
		}
	}
	return out
}

func (s *Server) handleUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost && r.Method != http.MethodPut {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	dir := strings.TrimSpace(r.URL.Query().Get("dir"))
	if dir == "" {
		dir = "/tmp/collie-uploads"
	}
	dir = s.resolvePath(dir)
	name := filepath.Base(strings.TrimSpace(r.URL.Query().Get("name")))
	if name == "" || name == "." || name == "/" {
		http.Error(w, "invalid filename", http.StatusBadRequest)
		return
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	dest := filepath.Join(dir, name)
	tmp, err := os.CreateTemp(dir, ".sonde-up-*")
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	tmpPath := tmp.Name()
	cleanup := true
	defer func() {
		_ = tmp.Close()
		if cleanup {
			_ = os.Remove(tmpPath)
		}
	}()

	limited := io.LimitReader(r.Body, MaxUploadBytes+1)
	n, err := io.Copy(tmp, limited)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	if n > MaxUploadBytes {
		http.Error(w, "file too large", http.StatusRequestEntityTooLarge)
		return
	}
	if err := tmp.Close(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	_ = os.Chmod(tmpPath, 0o644)
	if err := os.Rename(tmpPath, dest); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	cleanup = false

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"path":  dest,
		"bytes": n,
	})
}

type dirEntryDTO struct {
	Name       string `json:"name"`
	FullPath   string `json:"full_path"`
	IsDir      bool   `json:"is_dir"`
	Size       int64  `json:"size"`
	ModifiedAt *int64 `json:"modified_at,omitempty"`
}

func (s *Server) handleDir(w http.ResponseWriter, r *http.Request) {
	resolved := s.resolvePath(r.URL.Query().Get("path"))
	dirsOnly := r.URL.Query().Get("dirs_only") == "1"

	entries, err := os.ReadDir(resolved)
	if err != nil {
		if os.IsNotExist(err) {
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}

	out := make([]dirEntryDTO, 0, len(entries))
	for _, e := range entries {
		name := e.Name()
		if dirsOnly && strings.HasPrefix(name, ".") {
			continue
		}
		full := filepath.Join(resolved, name)
		info, statErr := e.Info()
		isDir := e.IsDir()
		if !isDir && info != nil && (info.Mode()&os.ModeSymlink != 0) {
			if targetInfo, err := os.Stat(full); err == nil {
				isDir = targetInfo.IsDir()
				info = targetInfo
			}
		}
		if dirsOnly && !isDir {
			continue
		}
		var sz int64
		var mod *int64
		if statErr == nil && info != nil {
			sz = info.Size()
			ts := info.ModTime().Unix()
			mod = &ts
		}
		out = append(out, dirEntryDTO{
			Name:       name,
			FullPath:   full,
			IsDir:      isDir,
			Size:       sz,
			ModifiedAt: mod,
		})
	}

	sort.Slice(out, func(i, j int) bool {
		if out[i].IsDir != out[j].IsDir {
			return out[i].IsDir
		}
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"resolved_path": resolved,
		"entries":       out,
	})
}

// handleTCPTunnel bridges a WebSocket binary stream directly to 127.0.0.1:<port>
// so InAppBrowserSheet can reach remote loopback services without SSH DirectTCPIP overhead.
func (s *Server) handleTCPTunnel(w http.ResponseWriter, r *http.Request) {
	port, err := strconv.Atoi(r.URL.Query().Get("port"))
	if err != nil || port <= 0 || port > 65535 {
		http.Error(w, "invalid port", http.StatusBadRequest)
		return
	}

	tcpConn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 4*time.Second)
	if err != nil {
		http.Error(w, "dial loopback failed: "+err.Error(), http.StatusBadGateway)
		return
	}
	if tc, ok := tcpConn.(*net.TCPConn); ok {
		_ = tc.SetNoDelay(true)
	}

	wsConn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		_ = tcpConn.Close()
		return
	}
	defer func() {
		_ = wsConn.Close()
		_ = tcpConn.Close()
	}()

	var wg sync.WaitGroup
	wg.Add(2)

	// TCP -> WS
	go func() {
		defer wg.Done()
		buf := make([]byte, 32*1024)
		for {
			n, readErr := tcpConn.Read(buf)
			if n > 0 {
				if writeErr := wsConn.WriteMessage(websocket.BinaryMessage, buf[:n]); writeErr != nil {
					return
				}
			}
			if readErr != nil {
				_ = wsConn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(time.Second))
				return
			}
		}
	}()

	// WS -> TCP
	go func() {
		defer wg.Done()
		for {
			msgType, data, readErr := wsConn.ReadMessage()
			if readErr != nil {
				_ = tcpConn.Close()
				return
			}
			if msgType == websocket.BinaryMessage || msgType == websocket.TextMessage {
				if _, writeErr := tcpConn.Write(data); writeErr != nil {
					return
				}
			}
		}
	}()

	wg.Wait()
}

// MARK: - Multiplexed WebSocket Session

type wsClientMsg struct {
	Type          string          `json:"type"`
	ReqID         string          `json:"req_id,omitempty"`
	PaneID        string          `json:"pane_id,omitempty"`
	AgentTarget   string          `json:"agent_target,omitempty"`
	Lines         int             `json:"lines,omitempty"`
	KnownChecksum string          `json:"known_checksum,omitempty"`
	Text          string          `json:"text,omitempty"`
	Submit        bool            `json:"submit,omitempty"`
	Keys          []string        `json:"keys,omitempty"`
	Method        string          `json:"method,omitempty"`
	Params        json.RawMessage `json:"params,omitempty"`
	// PTY fields
	PTYID   string `json:"pty_id,omitempty"`
	Command string `json:"command,omitempty"`
	Cwd     string `json:"cwd,omitempty"`
	Cols    int    `json:"cols,omitempty"`
	Rows    int    `json:"rows,omitempty"`
	DataB64 string `json:"data_b64,omitempty"`
	// v2 structured session fields
	Provider    string                     `json:"provider,omitempty"`
	SessionID   string                     `json:"session_id,omitempty"`
	SinceSeq    uint64                     `json:"since_seq,omitempty"`
	Limit       int                        `json:"limit,omitempty"`
	Model           string                     `json:"model,omitempty"`
	Mode            string                     `json:"mode,omitempty"`
	SkipPermissions bool                       `json:"skip_permissions,omitempty"`
	ApprovalID      string                     `json:"approval_id,omitempty"`
	OptionID    string                     `json:"option_id,omitempty"`
	ConfigID    string                     `json:"config_id,omitempty"`
	Value       string                     `json:"value,omitempty"`
	Attachments []session.PromptAttachment `json:"attachments,omitempty"`
}

type wsSession struct {
	server *Server
	conn   *websocket.Conn
	ctx    context.Context
	cancel context.CancelFunc

	writeMu sync.Mutex

	subMu    sync.Mutex
	paneSubs map[string]paneSubEntry
	v2Subs   map[string]v2SubEntry
	ptys     map[string]*activePTY
}

type paneSubEntry struct {
	subID  uint64
	cancel context.CancelFunc
}

type activePTY struct {
	id   string
	cmd  *exec.Cmd
	ptmx *os.File
}

func (ws *wsSession) sendJSON(v any) error {
	ws.writeMu.Lock()
	defer ws.writeMu.Unlock()
	_ = ws.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	return ws.conn.WriteJSON(v)
}

func (ws *wsSession) closeAll() {
	ws.subMu.Lock()
	subs := ws.paneSubs
	ws.paneSubs = make(map[string]paneSubEntry)
	v2Subs := ws.v2Subs
	ws.v2Subs = make(map[string]v2SubEntry)
	ptys := ws.ptys
	ws.ptys = make(map[string]*activePTY)
	ws.subMu.Unlock()

	for pid, entry := range subs {
		entry.cancel()
		ws.server.hub.UnsubscribePane(pid, entry.subID)
	}
	for sid, entry := range v2Subs {
		entry.cancel()
		if ws.server.sessions != nil {
			ws.server.sessions.Unsubscribe(sid, entry.subID)
		}
	}
	for _, p := range ptys {
		_ = p.ptmx.Close()
		if p.cmd != nil && p.cmd.Process != nil {
			_ = p.cmd.Process.Kill()
		}
	}
}

func (s *Server) handleWS(w http.ResponseWriter, r *http.Request) {
	conn, err := s.upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("[edge] ws upgrade failed from %s: %v", r.RemoteAddr, err)
		return
	}
	log.Printf("[edge] ws connected from %s", r.RemoteAddr)
	ctx, cancel := context.WithCancel(r.Context())
	sess := &wsSession{
		server:   s,
		conn:     conn,
		ctx:      ctx,
		cancel:   cancel,
		paneSubs: make(map[string]paneSubEntry),
		v2Subs:   make(map[string]v2SubEntry),
		ptys:     make(map[string]*activePTY),
	}
	defer func() {
		log.Printf("[edge] ws disconnected from %s", r.RemoteAddr)
		cancel()
		sess.closeAll()
		_ = conn.Close()
	}()

	conn.SetReadLimit(8 * 1024 * 1024)
	_ = conn.SetReadDeadline(time.Now().Add(45 * time.Second))
	conn.SetPongHandler(func(string) error {
		_ = conn.SetReadDeadline(time.Now().Add(45 * time.Second))
		return nil
	})

	// Subscribe to real-time snapshot & v2 session pushes BEFORE sending initial hello so zero transitions are missed.
	snapSubID, snapCh := s.hub.SubscribeSnapshots()
	defer s.hub.UnsubscribeSnapshots(snapSubID)

	var v2ChangeCh <-chan session.SessionChangeEvent
	if s.sessions != nil {
		var changeSubID uint64
		changeSubID, v2ChangeCh = s.sessions.SubscribeChanges()
		defer s.sessions.UnsubscribeChanges(changeSubID)
	}

	initial := s.hub.CurrentSnapshot(ctx)
	if err := sess.sendJSON(map[string]any{
		"type":            "hello",
		"version":         Version,
		"protocol":        ProtocolVer,
		"capabilities":    s.capabilities(),
		"providers":       s.providerInfos(ctx),
		"home_dir":        s.homeDir,
		"herdr_available": initial.Available,
		"herdr_bin":       s.hub.Client().HerdrBin(),
		"snapshot":        initial.Snapshot,
		"previews":        initial.Previews,
	}); err != nil {
		return
	}

	// Snapshot + v2 session change push pump + WS server ping keepalive
	go func() {
		pingTicker := time.NewTicker(15 * time.Second)
		defer pingTicker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case snap, ok := <-snapCh:
				if !ok {
					return
				}
				if err := sess.sendJSON(map[string]any{
					"type":            "snapshot",
					"home_dir":        s.homeDir,
					"herdr_available": snap.Available,
					"herdr_bin":       s.hub.Client().HerdrBin(),
					"snapshot":        snap.Snapshot,
					"previews":        snap.Previews,
				}); err != nil {
					cancel()
					return
				}
			case chg, ok := <-v2ChangeCh:
				if !ok {
					v2ChangeCh = nil
					continue
				}
				if err := sess.sendJSON(map[string]any{
					"type":    "v2_sessions_changed",
					"session": chg.Session,
				}); err != nil {
					cancel()
					return
				}
			case <-pingTicker.C:
				sess.writeMu.Lock()
				_ = conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
				err := conn.WriteMessage(websocket.PingMessage, nil)
				sess.writeMu.Unlock()
				if err != nil {
					cancel()
					return
				}
			}
		}
	}()

	// Main read loop
	for {
		_, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		_ = conn.SetReadDeadline(time.Now().Add(45 * time.Second))

		var msg wsClientMsg
		if err := json.Unmarshal(data, &msg); err != nil {
			continue
		}
		go sess.dispatch(msg)
	}
}

func (ws *wsSession) dispatch(msg wsClientMsg) {
	if ws.dispatchV2(msg) {
		return
	}
	switch msg.Type {
	case "ping":
		_ = ws.sendJSON(map[string]any{"type": "pong", "req_id": msg.ReqID})

	case "refresh_snapshot":
		snap := ws.server.hub.RefreshSnapshot(ws.ctx)
		_ = ws.sendJSON(map[string]any{
			"type":            "snapshot",
			"req_id":          msg.ReqID,
			"home_dir":        ws.server.homeDir,
			"herdr_available": snap.Available,
			"herdr_bin":       ws.server.hub.Client().HerdrBin(),
			"snapshot":        snap.Snapshot,
			"previews":        snap.Previews,
		})

	case "subscribe_pane":
		ws.handleSubscribePane(msg)

	case "unsubscribe_pane":
		ws.handleUnsubscribePane(msg.PaneID)

	case "send_text":
		err := ws.server.hub.Client().SendText(ws.ctx, msg.PaneID, msg.AgentTarget, msg.Text, msg.Submit)
		if err == nil {
			ws.server.hub.SchedulePostInputNudges(msg.PaneID)
		}
		ws.replyRPC(msg.ReqID, map[string]any{"ok": err == nil}, err)

	case "send_keys":
		err := ws.server.hub.Client().SendKeys(ws.ctx, msg.PaneID, msg.Keys)
		if err == nil {
			ws.server.hub.SchedulePostInputNudges(msg.PaneID)
		}
		ws.replyRPC(msg.ReqID, map[string]any{"ok": err == nil}, err)

	case "rpc":
		ws.handleGenericRPC(msg)

	case "pty_open":
		ws.handlePTYOpen(msg)

	case "pty_input":
		ws.handlePTYInput(msg)

	case "pty_resize":
		ws.handlePTYResize(msg)

	case "pty_close":
		ws.handlePTYClose(msg.PTYID)
	}
}

func (ws *wsSession) replyRPC(reqID string, result any, err error) {
	if reqID == "" {
		return
	}
	resp := map[string]any{
		"type":   "rpc_response",
		"req_id": reqID,
	}
	if err != nil {
		resp["error"] = err.Error()
	} else {
		resp["result"] = result
	}
	_ = ws.sendJSON(resp)
}

func (ws *wsSession) handleSubscribePane(msg wsClientMsg) {
	if msg.PaneID == "" {
		ws.replyRPC(msg.ReqID, nil, errors.New("missing pane_id"))
		return
	}
	// Replace any existing subscription for this paneID.
	ws.handleUnsubscribePane(msg.PaneID)

	subID, ch, initial, err := ws.server.hub.SubscribePane(ws.ctx, msg.PaneID, msg.Lines, msg.KnownChecksum)
	if err != nil {
		ws.replyRPC(msg.ReqID, nil, err)
		return
	}

	pumpCtx, pumpCancel := context.WithCancel(ws.ctx)
	ws.subMu.Lock()
	ws.paneSubs[msg.PaneID] = paneSubEntry{subID: subID, cancel: pumpCancel}
	ws.subMu.Unlock()

	if initial != nil {
		_ = ws.sendJSON(map[string]any{
			"type":   "pane_content",
			"req_id": msg.ReqID,
			"update": initial,
		})
	} else {
		_ = ws.sendJSON(map[string]any{
			"type":     "pane_unchanged",
			"req_id":   msg.ReqID,
			"pane_id":  msg.PaneID,
			"checksum": msg.KnownChecksum,
		})
	}

	go func() {
		for {
			select {
			case <-pumpCtx.Done():
				return
			case upd, ok := <-ch:
				if !ok {
					return
				}
				if err := ws.sendJSON(map[string]any{
					"type":   "pane_content",
					"update": upd,
				}); err != nil {
					return
				}
			}
		}
	}()
}

func (ws *wsSession) handleUnsubscribePane(paneID string) {
	if paneID == "" {
		return
	}
	ws.subMu.Lock()
	entry, ok := ws.paneSubs[paneID]
	if ok {
		delete(ws.paneSubs, paneID)
	}
	ws.subMu.Unlock()
	if ok {
		entry.cancel()
		ws.server.hub.UnsubscribePane(paneID, entry.subID)
	}
}

func (ws *wsSession) handleGenericRPC(msg wsClientMsg) {
	switch msg.Method {
	case "exec":
		var params struct {
			Command        string  `json:"command"`
			TimeoutSeconds float64 `json:"timeout_seconds"`
		}
		if err := json.Unmarshal(msg.Params, &params); err != nil || strings.TrimSpace(params.Command) == "" {
			ws.replyRPC(msg.ReqID, nil, errors.New("invalid exec params"))
			return
		}
		timeout := 8 * time.Second
		if params.TimeoutSeconds > 0 && params.TimeoutSeconds <= 45 {
			timeout = time.Duration(params.TimeoutSeconds * float64(time.Second))
		}
		execCtx, cancel := context.WithTimeout(ws.ctx, timeout)
		defer cancel()
		cmd := exec.CommandContext(execCtx, "/bin/sh", "-c", params.Command)
		var stdout, stderr bytes.Buffer
		cmd.Stdout = &stdout
		cmd.Stderr = &stderr
		err := cmd.Run()
		if err != nil {
			errMsg := strings.TrimSpace(stderr.String())
			if errMsg == "" {
				errMsg = err.Error()
			}
			ws.replyRPC(msg.ReqID, map[string]any{
				"stdout": stdout.String(),
				"stderr": stderr.String(),
			}, errors.New(errMsg))
			return
		}
		ws.replyRPC(msg.ReqID, map[string]any{
			"stdout": stdout.String(),
			"stderr": stderr.String(),
		}, nil)

	case "herdr":
		var params struct {
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
		}
		if err := json.Unmarshal(msg.Params, &params); err != nil || params.Method == "" {
			ws.replyRPC(msg.ReqID, nil, errors.New("invalid herdr rpc params"))
			return
		}
		var parsedParams any = map[string]any{}
		if len(params.Params) > 0 {
			_ = json.Unmarshal(params.Params, &parsedParams)
		}
		res, err := ws.server.hub.Client().Call(ws.ctx, params.Method, parsedParams)
		if err != nil {
			ws.replyRPC(msg.ReqID, nil, err)
			return
		}
		ws.server.hub.TriggerSnapshotRefresh()
		ws.replyRPC(msg.ReqID, res, nil)

	case "ensure_dir":
		var params struct {
			Path   string `json:"path"`
			Create bool   `json:"create"`
		}
		if err := json.Unmarshal(msg.Params, &params); err != nil || params.Path == "" {
			ws.replyRPC(msg.ReqID, nil, errors.New("invalid ensure_dir params"))
			return
		}
		resolved := ws.server.resolvePath(params.Path)
		info, err := os.Stat(resolved)
		if err != nil {
			if os.IsNotExist(err) && params.Create {
				if mkErr := os.MkdirAll(resolved, 0o755); mkErr != nil {
					ws.replyRPC(msg.ReqID, nil, mkErr)
					return
				}
			} else if os.IsNotExist(err) {
				ws.replyRPC(msg.ReqID, nil, fmt.Errorf("DIRECTORY_NOT_FOUND:%s", resolved))
				return
			} else {
				ws.replyRPC(msg.ReqID, nil, err)
				return
			}
		} else if !info.IsDir() {
			ws.replyRPC(msg.ReqID, nil, fmt.Errorf("not a directory: %s", resolved))
			return
		}
		ws.replyRPC(msg.ReqID, map[string]any{"path": resolved}, nil)

	default:
		ws.replyRPC(msg.ReqID, nil, fmt.Errorf("unknown rpc method: %s", msg.Method))
	}
}

func (ws *wsSession) handlePTYOpen(msg wsClientMsg) {
	if msg.PTYID == "" {
		ws.replyRPC(msg.ReqID, nil, errors.New("missing pty_id"))
		return
	}
	ws.handlePTYClose(msg.PTYID)

	cols := msg.Cols
	if cols <= 0 {
		cols = 80
	}
	rows := msg.Rows
	if rows <= 0 {
		rows = 32
	}

	var cmd *exec.Cmd
	if msg.AgentTarget != "" {
		bin := ws.server.hub.Client().HerdrBin()
		if bin == "" {
			ws.replyRPC(msg.ReqID, nil, errors.New("herdr binary not found on host"))
			return
		}
		cmd = exec.Command(bin, "agent", "attach", msg.AgentTarget, "--takeover")
	} else {
		shell := os.Getenv("SHELL")
		if shell == "" {
			shell = "/bin/zsh"
			if _, err := os.Stat(shell); err != nil {
				shell = "/bin/bash"
			}
		}
		if strings.TrimSpace(msg.Command) != "" {
			cmd = exec.Command("/bin/sh", "-c", msg.Command)
		} else {
			cmd = exec.Command(shell, "-l")
		}
	}

	if msg.Cwd != "" {
		dir := ws.server.resolvePath(msg.Cwd)
		if info, err := os.Stat(dir); err == nil && info.IsDir() {
			cmd.Dir = dir
		}
	} else {
		cmd.Dir = ws.server.homeDir
	}

	env := append([]string{}, os.Environ()...)
	env = append(env, "TERM=xterm-256color", "COLORTERM=truecolor")
	cmd.Env = env

	ptmx, err := pty.StartWithSize(cmd, &pty.Winsize{
		Cols: uint16(cols),
		Rows: uint16(rows),
	})
	if err != nil {
		ws.replyRPC(msg.ReqID, nil, err)
		return
	}

	ap := &activePTY{id: msg.PTYID, cmd: cmd, ptmx: ptmx}
	ws.subMu.Lock()
	ws.ptys[msg.PTYID] = ap
	ws.subMu.Unlock()

	ws.replyRPC(msg.ReqID, map[string]any{"pty_id": msg.PTYID, "ready": true}, nil)

	go func() {
		defer func() {
			ws.subMu.Lock()
			if cur, ok := ws.ptys[msg.PTYID]; ok && cur == ap {
				delete(ws.ptys, msg.PTYID)
			}
			ws.subMu.Unlock()
			_ = ptmx.Close()
			waitErr := cmd.Wait()
			reason := ""
			if waitErr != nil {
				reason = waitErr.Error()
			}
			_ = ws.sendJSON(map[string]any{
				"type":   "pty_exit",
				"pty_id": msg.PTYID,
				"reason": reason,
			})
		}()

		buf := make([]byte, 16*1024)
		for {
			n, readErr := ptmx.Read(buf)
			if n > 0 {
				if err := ws.sendJSON(map[string]any{
					"type":     "pty_output",
					"pty_id":   msg.PTYID,
					"data_b64": base64.StdEncoding.EncodeToString(buf[:n]),
				}); err != nil {
					log.Printf("pty_output send error: %v", err)
					return
				}
			}
			if readErr != nil {
				return
			}
		}
	}()
}

func (ws *wsSession) handlePTYInput(msg wsClientMsg) {
	ws.subMu.Lock()
	ap := ws.ptys[msg.PTYID]
	ws.subMu.Unlock()
	if ap == nil {
		return
	}
	raw, err := base64.StdEncoding.DecodeString(msg.DataB64)
	if err != nil || len(raw) == 0 {
		return
	}
	_, _ = ap.ptmx.Write(raw)
}

func (ws *wsSession) handlePTYResize(msg wsClientMsg) {
	ws.subMu.Lock()
	ap := ws.ptys[msg.PTYID]
	ws.subMu.Unlock()
	if ap == nil || msg.Cols <= 0 || msg.Rows <= 0 {
		return
	}
	_ = pty.Setsize(ap.ptmx, &pty.Winsize{
		Cols: uint16(msg.Cols),
		Rows: uint16(msg.Rows),
	})
}

func (ws *wsSession) handlePTYClose(ptyID string) {
	if ptyID == "" {
		return
	}
	ws.subMu.Lock()
	ap, ok := ws.ptys[ptyID]
	if ok {
		delete(ws.ptys, ptyID)
	}
	ws.subMu.Unlock()
	if ok {
		_ = ap.ptmx.Close()
		if ap.cmd != nil && ap.cmd.Process != nil {
			_ = ap.cmd.Process.Kill()
		}
	}
}
