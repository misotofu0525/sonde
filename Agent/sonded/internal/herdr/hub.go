package herdr

import (
	"context"
	"encoding/json"
	"log"
	"sync"
	"time"
)

type SnapshotState struct {
	Available bool
	Snapshot  json.RawMessage
	Previews  map[string]string // paneID -> visible text
	UpdatedAt time.Time
}

type PaneUpdate struct {
	PaneID       string `json:"pane_id"`
	Checksum     string `json:"checksum"`
	BaseChecksum string `json:"base_checksum,omitempty"`
	Lines        int    `json:"lines"`
	Revision     uint64 `json:"revision"`
	Mode         string `json:"mode"` // "full" or "delta"
	Text         string `json:"text,omitempty"`
	PrefixBytes  int    `json:"prefix_bytes,omitempty"`
	AppendText   string `json:"append_text,omitempty"`
}

type paneWatcher struct {
	paneID           string
	lines            int
	visibleChecksum  string
	lastFullText     string
	lastRevision     uint64
	lastReadDuration time.Duration
	lastChangeAt     time.Time
	// lastFullText is only the visible screen; rows may have scrolled past since the last history read.
	isShallow   bool
	subscribers map[uint64]chan PaneUpdate
	nudgeCh     chan struct{}
	cancel      context.CancelFunc
}

type Hub struct {
	client *Client

	mu             sync.RWMutex
	snapshot       SnapshotState
	snapListeners  map[uint64]chan SnapshotState
	paneWatchers   map[string]*paneWatcher
	nextListenerID uint64
	snapRefreshCh  chan struct{}
}

func NewHub(client *Client) *Hub {
	return &Hub{
		client:        client,
		snapListeners: make(map[uint64]chan SnapshotState),
		paneWatchers:  make(map[string]*paneWatcher),
		snapRefreshCh: make(chan struct{}, 1),
	}
}

func (h *Hub) Client() *Client { return h.client }

// Run starts the background herdr event subscription and debounced snapshot refresh loop.
func (h *Hub) Run(ctx context.Context) {
	// Immediate initial snapshot load.
	h.refreshSnapshotNow(ctx, true)

	// Debounced snapshot refresh worker.
	go func() {
		var timer *time.Timer
		var timerC <-chan time.Time
		for {
			select {
			case <-ctx.Done():
				if timer != nil {
					timer.Stop()
				}
				return
			case <-h.snapRefreshCh:
				if timer == nil {
					timer = time.NewTimer(35 * time.Millisecond)
					timerC = timer.C
				} else {
					if !timer.Stop() {
						select {
						case <-timer.C:
						default:
						}
					}
					timer.Reset(35 * time.Millisecond)
				}
			case <-timerC:
				timer = nil
				timerC = nil
				h.refreshSnapshotNow(ctx, true)
			}
		}
	}()

	// Event subscription loop with automatic reconnect.
	go func() {
		backoff := 250 * time.Millisecond
		for {
			if ctx.Err() != nil {
				return
			}
			err := h.client.SubscribeEvents(ctx, func(_ json.RawMessage) {
				backoff = 250 * time.Millisecond
				h.TriggerSnapshotRefresh()
			})
			if ctx.Err() != nil {
				return
			}
			// Herdr not running or restarted; mark state and retry quietly.
			h.refreshSnapshotNow(ctx, false)
			if err != nil {
				select {
				case <-ctx.Done():
					return
				case <-time.After(backoff):
				}
				if backoff < 3*time.Second {
					backoff *= 2
				}
			}
		}
	}()

	// Safety net periodic reconciliation every 15s (zero network unless snapshot actually changed).
	go func() {
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				h.refreshSnapshotNow(ctx, false)
			}
		}
	}()
}

func (h *Hub) TriggerSnapshotRefresh() {
	select {
	case h.snapRefreshCh <- struct{}{}:
	default:
	}
}

func (h *Hub) CurrentSnapshot(ctx context.Context) SnapshotState {
	h.mu.RLock()
	st := h.snapshot
	h.mu.RUnlock()
	if st.UpdatedAt.IsZero() {
		return h.refreshSnapshotNow(ctx, true)
	}
	return st
}

func (h *Hub) RefreshSnapshot(ctx context.Context) SnapshotState {
	return h.refreshSnapshotNow(ctx, true)
}

func (h *Hub) refreshSnapshotNow(ctx context.Context, includePreviews bool) SnapshotState {
	callCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()

	raw, err := h.client.Snapshot(callCtx)
	var next SnapshotState
	if err != nil {
		next = SnapshotState{
			Available: false,
			UpdatedAt: time.Now(),
		}
	} else {
		var previews map[string]string
		if includePreviews {
			previews = h.collectVisiblePreviews(callCtx, raw)
		}
		next = SnapshotState{
			Available: true,
			Snapshot:  raw,
			Previews:  previews,
			UpdatedAt: time.Now(),
		}
	}

	h.mu.Lock()
	prev := h.snapshot
	if next.Available && !includePreviews && prev.Available {
		next.Previews = prev.Previews
	}
	changed := prev.Available != next.Available || string(prev.Snapshot) != string(next.Snapshot)
	h.snapshot = next
	listeners := make([]chan SnapshotState, 0, len(h.snapListeners))
	if changed {
		for _, ch := range h.snapListeners {
			listeners = append(listeners, ch)
		}
	}
	h.mu.Unlock()

	for _, ch := range listeners {
		select {
		case ch <- next:
		default:
			// Replace stale unread snapshot with latest
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- next:
			default:
			}
		}
	}
	return next
}

func (h *Hub) collectVisiblePreviews(ctx context.Context, snapRaw json.RawMessage) map[string]string {
	var parsed struct {
		Agents []struct {
			PaneID string `json:"pane_id"`
		} `json:"agents"`
	}
	if err := json.Unmarshal(snapRaw, &parsed); err != nil || len(parsed.Agents) == 0 {
		return nil
	}
	limit := len(parsed.Agents)
	if limit > 16 {
		limit = 16
	}
	out := make(map[string]string, limit)
	for i := 0; i < limit; i++ {
		pid := parsed.Agents[i].PaneID
		rd, err := h.client.PaneRead(ctx, pid, "visible", 0)
		if err == nil && rd.Text != "" {
			out[pid] = rd.Text
		}
	}
	return out
}

func (h *Hub) SubscribeSnapshots() (uint64, <-chan SnapshotState) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.nextListenerID++
	id := h.nextListenerID
	ch := make(chan SnapshotState, 4)
	h.snapListeners[id] = ch
	return id, ch
}

func (h *Hub) UnsubscribeSnapshots(id uint64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if ch, ok := h.snapListeners[id]; ok {
		delete(h.snapListeners, id)
		close(ch)
	}
}

// SubscribePane registers a listener for live pushed updates on paneID.
// It immediately returns an initial PaneUpdate if cached or freshly read, and pushes subsequent changes.
func (h *Hub) SubscribePane(
	parentCtx context.Context,
	paneID string,
	lines int,
	knownChecksum string,
) (uint64, <-chan PaneUpdate, *PaneUpdate, error) {
	if lines <= 0 {
		lines = 320
	}

	h.mu.Lock()
	h.nextListenerID++
	subID := h.nextListenerID
	ch := make(chan PaneUpdate, 8)

	w, exists := h.paneWatchers[paneID]
	if !exists {
		wCtx, cancel := context.WithCancel(context.Background())
		w = &paneWatcher{
			paneID:      paneID,
			lines:       lines,
			subscribers: make(map[uint64]chan PaneUpdate),
			nudgeCh:     make(chan struct{}, 1),
			cancel:      cancel,
		}
		h.paneWatchers[paneID] = w
		w.subscribers[subID] = ch
		h.mu.Unlock()

		// Perform initial synchronous read so the client receives instant content in the same round-trip.
		initial, err := h.readAndCachePane(parentCtx, w, true)
		go h.watchPaneLoop(wCtx, w)
		if err != nil {
			// The caller gets no subscription to cancel, so nobody else would ever stop this watcher.
			h.UnsubscribePane(paneID, subID)
			return 0, nil, nil, err
		}
		if knownChecksum != "" && knownChecksum == initial.Checksum {
			return subID, ch, nil, nil
		}
		return subID, ch, &initial, nil
	}

	needDeeper := lines > w.lines
	if needDeeper {
		w.lines = lines
	}
	w.subscribers[subID] = ch
	cachedText := w.lastFullText
	cachedSum := w.visibleChecksum
	cachedLines := w.lines
	cachedRev := w.lastRevision
	h.mu.Unlock()

	if needDeeper || cachedText == "" {
		initial, err := h.readAndCachePane(parentCtx, w, true)
		if err != nil {
			h.UnsubscribePane(paneID, subID)
			return 0, nil, nil, err
		}
		return subID, ch, &initial, nil
	}

	// Nudge background watcher to verify freshness immediately while serving cached content right now.
	h.NudgePane(paneID)
	if knownChecksum != "" && knownChecksum == cachedSum {
		return subID, ch, nil, nil
	}
	initial := PaneUpdate{
		PaneID:   paneID,
		Checksum: cachedSum,
		Lines:    cachedLines,
		Revision: cachedRev,
		Mode:     "full",
		Text:     cachedText,
	}
	return subID, ch, &initial, nil
}

func (h *Hub) UnsubscribePane(paneID string, subID uint64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	w, ok := h.paneWatchers[paneID]
	if !ok {
		return
	}
	if ch, exists := w.subscribers[subID]; exists {
		delete(w.subscribers, subID)
		close(ch)
	}
	if len(w.subscribers) == 0 {
		w.cancel()
		delete(h.paneWatchers, paneID)
	}
}

func (h *Hub) NudgePane(paneID string) {
	h.mu.RLock()
	w := h.paneWatchers[paneID]
	h.mu.RUnlock()
	if w != nil {
		select {
		case w.nudgeCh <- struct{}{}:
		default:
		}
	}
}

func (h *Hub) SchedulePostInputNudges(paneID string) {
	for _, d := range []time.Duration{40 * time.Millisecond, 140 * time.Millisecond, 380 * time.Millisecond} {
		delay := d
		time.AfterFunc(delay, func() {
			h.NudgePane(paneID)
		})
	}
}

// ComputePaneUpdate constructs either a compact prefix-delta or a full update.
func ComputePaneUpdate(paneID string, checksum string, baseChecksum string, lines int, rev uint64, previous string, next string) PaneUpdate {
	if previous != "" && baseChecksum != "" && len(next) > 256 {
		prefix := commonPrefixBytes(previous, next)
		// Send prefix delta whenever at least 55% of the new payload is an unchanged prefix
		// and delta saves at least 256 bytes.
		if prefix >= 256 && prefix*100 >= len(next)*55 {
			return PaneUpdate{
				PaneID:       paneID,
				Checksum:     checksum,
				BaseChecksum: baseChecksum,
				Lines:        lines,
				Revision:     rev,
				Mode:         "delta",
				PrefixBytes:  prefix,
				AppendText:   next[prefix:],
			}
		}
	}
	return PaneUpdate{
		PaneID:   paneID,
		Checksum: checksum,
		Lines:    lines,
		Revision: rev,
		Mode:     "full",
		Text:     next,
	}
}

func commonPrefixBytes(a string, b string) int {
	n := len(a)
	if len(b) < n {
		n = len(b)
	}
	i := 0
	for i < n && a[i] == b[i] {
		i++
	}
	// Back up to a valid UTF-8 rune start boundary in both strings.
	for i > 0 && ((i < len(a) && (a[i]&0xC0) == 0x80) || (i < len(b) && (b[i]&0xC0) == 0x80)) {
		i--
	}
	return i
}

const settleDelay = 1200 * time.Millisecond

// needsBackfill reports that a burst ended on a visible-only read: the screen no longer changes, so nothing else
// would trigger the history read that recovers the rows in between.
func (w *paneWatcher) needsBackfill(now time.Time) bool {
	return w.isShallow && now.Sub(w.lastChangeAt) >= settleDelay
}

func (h *Hub) readAndCachePane(ctx context.Context, w *paneWatcher, forceDeep bool) (PaneUpdate, error) {
	h.mu.RLock()
	lines := w.lines
	prevVisibleSum := w.visibleChecksum
	prevFullText := w.lastFullText
	prevReadDur := w.lastReadDuration
	backfill := w.needsBackfill(time.Now())
	h.mu.RUnlock()

	callCtx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()

	// 1. Cheap local visible probe (<0.2ms on local herdr.sock).
	vis, err := h.client.PaneRead(callCtx, w.paneID, "visible", 0)
	if err != nil {
		return PaneUpdate{}, err
	}
	visSum := Checksum(withoutSnow(vis.Text))
	if !forceDeep && !backfill && visSum == prevVisibleSum && prevFullText != "" {
		return PaneUpdate{
			PaneID:   w.paneID,
			Checksum: visSum,
			Lines:    lines,
			Revision: vis.Revision,
			Mode:     "unchanged",
		}, nil
	}

	// 2. Fetch unwrapped history. For fullscreen apps (e.g. Claude Code) where deep reads take ~1s,
	// avoid running deep reads repeatedly during rapid streaming ticks; use visible text while hot
	// and perform deep read on initial subscribe or when settled.
	t0 := time.Now()
	var fullText string
	var rev uint64 = vis.Revision
	shallow := !forceDeep && prevReadDur > 250*time.Millisecond && time.Since(w.lastChangeAt) < settleDelay
	if shallow {
		fullText = vis.Text
	} else {
		deep, deepErr := h.client.PaneRead(callCtx, w.paneID, "recent_unwrapped", lines)
		if deepErr != nil {
			fullText = vis.Text
		} else {
			fullText = deep.Text
			rev = deep.Revision
		}
	}
	readDur := time.Since(t0)

	update := ComputePaneUpdate(w.paneID, visSum, prevVisibleSum, lines, rev, prevFullText, fullText)

	h.mu.Lock()
	w.visibleChecksum = visSum
	w.lastFullText = fullText
	w.lastRevision = rev
	// A visible-only read says nothing about how slow a history read is.
	if !shallow {
		w.lastReadDuration = readDur
	}
	w.isShallow = shallow
	w.lastChangeAt = time.Now()
	h.mu.Unlock()

	return update, nil
}

// failureBackoff doubles from 400ms up to 5s.
func failureBackoff(failures int) time.Duration {
	wait := 400 * time.Millisecond
	for i := 1; i < failures && wait < 5*time.Second; i++ {
		wait *= 2
	}
	return min(wait, 5*time.Second)
}

func (h *Hub) watchPaneLoop(ctx context.Context, w *paneWatcher) {
	// Adaptive local socket poll: 65ms while actively streaming, 180ms recently active, 400ms idle.
	// Local Unix socket probe takes ~0.16ms and sends ZERO network bytes when unchanged.
	failures := 0
	lastError := ""
	for {
		h.mu.RLock()
		sinceChange := time.Since(w.lastChangeAt)
		h.mu.RUnlock()

		var wait time.Duration
		switch {
		case sinceChange < 3*time.Second:
			wait = 65 * time.Millisecond
		case sinceChange < 12*time.Second:
			wait = 160 * time.Millisecond
		default:
			wait = 380 * time.Millisecond
		}
		if failures > 0 {
			wait = failureBackoff(failures)
		}

		select {
		case <-ctx.Done():
			return
		case <-w.nudgeCh:
		case <-time.After(wait):
		}

		upd, err := h.readAndCachePane(ctx, w, false)
		if err != nil {
			// Keep trying: herdr may be restarting. But a closed pane must not flood the log until the phone leaves it.
			failures++
			if ctx.Err() == nil && err.Error() != lastError {
				lastError = err.Error()
				log.Printf("pane watch %s error: %v", w.paneID, err)
			}
			continue
		}
		if failures > 0 {
			log.Printf("pane watch %s recovered after %d failures", w.paneID, failures)
			failures, lastError = 0, ""
		}
		if upd.Mode == "unchanged" {
			continue
		}

		h.mu.RLock()
		subs := make([]chan PaneUpdate, 0, len(w.subscribers))
		for _, ch := range w.subscribers {
			subs = append(subs, ch)
		}
		h.mu.RUnlock()

		for _, ch := range subs {
			select {
			case ch <- upd:
			default:
				// Drop older delta and push full text if consumer fell behind to prevent prefix mismatch!
				select {
				case <-ch:
				default:
				}
				h.mu.RLock()
				fallback := PaneUpdate{
					PaneID:   w.paneID,
					Checksum: w.visibleChecksum,
					Lines:    w.lines,
					Revision: w.lastRevision,
					Mode:     "full",
					Text:     w.lastFullText,
				}
				h.mu.RUnlock()
				select {
				case ch <- fallback:
				default:
				}
			}
		}
	}
}
