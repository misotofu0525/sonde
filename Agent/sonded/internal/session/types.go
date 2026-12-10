package session

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"time"
)

type ProviderID string

const (
	ProviderAgy    ProviderID = "agy"
	ProviderCodex  ProviderID = "codex"
	ProviderClaude ProviderID = "claude"
	ProviderTmux   ProviderID = "tmux"
	ProviderHerdr  ProviderID = "herdr"
)

type SessionStatus string

const (
	StatusIdle    SessionStatus = "idle"
	StatusWorking SessionStatus = "working"
	StatusBlocked SessionStatus = "blocked"
	StatusDone    SessionStatus = "done"
	StatusError   SessionStatus = "error"
)

type ProviderCapabilities struct {
	StructuredStream bool `json:"structured_stream"`
	Approvals        bool `json:"approvals"`
	Cancel           bool `json:"cancel"`
	Images           bool `json:"images"`
	Audio            bool `json:"audio"`
	ConfigOptions    bool `json:"config_options"`
	PTYAttach        bool `json:"pty_attach"`
}

type ProviderInfo struct {
	ID           ProviderID           `json:"id"`
	Available    bool                 `json:"available"`
	Detail       string               `json:"detail,omitempty"`
	Capabilities ProviderCapabilities `json:"capabilities"`
}

const (
	ConfigIDSkipPermissions   = "skip_permissions"
	ConfigCategoryPermissions = "permissions"
)

type ConfigChoice struct {
	Value string `json:"value"`
	Name  string `json:"name"`
}

type ConfigOption struct {
	ID           string         `json:"id"`
	Name         string         `json:"name"`
	Category     string         `json:"category,omitempty"` // model | mode | thought_level | ...
	CurrentValue string         `json:"current_value"`
	Options      []ConfigChoice `json:"options,omitempty"`
}

type SlashCommand struct {
	Name         string `json:"name"`
	Description  string `json:"description,omitempty"`
	ArgumentHint string `json:"argument_hint,omitempty"`
}

type Usage struct {
	UsedTokens    int64 `json:"used_tokens,omitempty"`
	ContextWindow int64 `json:"context_window,omitempty"`
	InputTokens   int64 `json:"input_tokens,omitempty"`
	OutputTokens  int64 `json:"output_tokens,omitempty"`
	CachedTokens  int64 `json:"cached_tokens,omitempty"`
	ThoughtTokens int64 `json:"thought_tokens,omitempty"`
}

type DiffContent struct {
	Path    string `json:"path"`
	OldText string `json:"old_text,omitempty"`
	NewText string `json:"new_text,omitempty"`
}

type ApprovalOption struct {
	ID    string `json:"id"`
	Label string `json:"label"`
	Kind  string `json:"kind"` // allow_once | allow_always | reject_once | reject_always | other
}

type ApprovalRequest struct {
	ApprovalID     string           `json:"approval_id"`
	CallID         string           `json:"call_id,omitempty"`
	Kind           string           `json:"kind,omitempty"` // execute | edit | read | mcp | other
	Title          string           `json:"title"`
	Detail         string           `json:"detail,omitempty"`
	CommandPreview string           `json:"command_preview,omitempty"`
	Diff           *DiffContent     `json:"diff,omitempty"`
	Options        []ApprovalOption `json:"options"`
	CreatedAt      time.Time        `json:"created_at"`
}

type SessionSummary struct {
	ID               string               `json:"id"` // "<provider>:<native_id>"
	Provider         ProviderID           `json:"provider"`
	NativeID         string               `json:"native_id"`
	Cwd              string               `json:"cwd,omitempty"`
	Title            string               `json:"title,omitempty"`
	Status           SessionStatus        `json:"status"`
	Active           bool                 `json:"active"`
	Model            string               `json:"model,omitempty"`
	Mode             string               `json:"mode,omitempty"`
	SkipPermissions  bool                 `json:"skip_permissions,omitempty"`
	PendingApprovals []ApprovalRequest    `json:"pending_approvals,omitempty"`
	Usage            *Usage               `json:"usage,omitempty"`
	UpdatedAt        time.Time            `json:"updated_at"`
	Capabilities     ProviderCapabilities `json:"capabilities"`
}

type SessionDetail struct {
	SessionSummary
	ConfigOptions []ConfigOption `json:"config_options,omitempty"`
	Commands      []SlashCommand `json:"commands,omitempty"`
}

type EventType string

const (
	EventUserMessage       EventType = "user_message"
	EventThinkingDelta     EventType = "thinking_delta"
	EventThinking          EventType = "thinking"
	EventAssistantDelta    EventType = "assistant_delta"
	EventAssistantMessage  EventType = "assistant_message"
	EventToolCall          EventType = "tool_call"
	EventApprovalRequested EventType = "approval_requested"
	EventApprovalResolved  EventType = "approval_resolved"
	EventUsageUpdated      EventType = "usage_updated"
	EventSessionMeta       EventType = "session_meta"
	EventTurnCompleted     EventType = "turn_completed"
	EventEvidenceAttached  EventType = "evidence_attached"
)

type Event struct {
	SessionID string          `json:"session_id"`
	Seq       uint64          `json:"seq"`
	Timestamp time.Time       `json:"timestamp"`
	Type      EventType       `json:"type"`
	Payload   json.RawMessage `json:"payload"`
}

// Canonical event payloads (marshaled into Event.Payload).

type PromptAttachment struct {
	Kind string `json:"kind"` // image | audio | file
	Path string `json:"path"`
	Mime string `json:"mime,omitempty"`
}

type UserMessagePayload struct {
	ItemID      string             `json:"item_id"`
	Text        string             `json:"text"`
	Attachments []PromptAttachment `json:"attachments,omitempty"`
}

type TextChunkPayload struct {
	ItemID string `json:"item_id"`
	Delta  string `json:"delta,omitempty"`
	Text   string `json:"text,omitempty"`
}

type ToolCallPayload struct {
	CallID    string       `json:"call_id"`
	Kind      string       `json:"kind,omitempty"` // read | edit | execute | search | mcp | other
	Name      string       `json:"name,omitempty"`
	Title     string       `json:"title,omitempty"`
	Status    string       `json:"status"` // pending | in_progress | completed | failed
	Input     string       `json:"input,omitempty"`
	Output    string       `json:"output,omitempty"`
	Locations []string     `json:"locations,omitempty"`
	Diff      *DiffContent `json:"diff,omitempty"`
}

type ApprovalResolvedPayload struct {
	ApprovalID       string `json:"approval_id"`
	SelectedOptionID string `json:"selected_option_id"`
	Outcome          string `json:"outcome"`
}

type SessionMetaPayload struct {
	Title           *string        `json:"title,omitempty"`
	Status          *SessionStatus `json:"status,omitempty"`
	Model           *string        `json:"model,omitempty"`
	Mode            *string        `json:"mode,omitempty"`
	SkipPermissions *bool          `json:"skip_permissions,omitempty"`
	ConfigOptions   []ConfigOption `json:"config_options,omitempty"`
	Commands        []SlashCommand `json:"commands,omitempty"`
}

type TurnCompletedPayload struct {
	StopReason string `json:"stop_reason"` // end_turn | cancelled | error
	Error      string `json:"error,omitempty"`
	Usage      *Usage `json:"usage,omitempty"`
}

// Phase 2 evidence primitive reserved in v2 schema.

type EvidenceCheck struct {
	Name    string `json:"name"`
	Passed  bool   `json:"passed"`
	Summary string `json:"summary,omitempty"`
}

type EvidenceArtifact struct {
	Path  string `json:"path"`
	Kind  string `json:"kind"` // image | video | pdf | log | file
	Label string `json:"label,omitempty"`
}

type EvidenceBundlePayload struct {
	RunID       string             `json:"run_id,omitempty"`
	Title       string             `json:"title"`
	Status      string             `json:"status"` // pass | fail | info
	Checks      []EvidenceCheck    `json:"checks,omitempty"`
	PreviewURLs []string           `json:"preview_urls,omitempty"`
	Artifacts   []EvidenceArtifact `json:"artifacts,omitempty"`
	DiffSummary string             `json:"diff_summary,omitempty"`
}

// Request DTOs for ProviderAdapter.

type ListOptions struct {
	Provider ProviderID
	Cwd      string
	Limit    int
}

type CreateSessionRequest struct {
	Provider        ProviderID `json:"provider"`
	Cwd             string     `json:"cwd"`
	Model           string     `json:"model,omitempty"`
	Mode            string     `json:"mode,omitempty"`
	SkipPermissions bool       `json:"skip_permissions,omitempty"`
}

type PromptRequest struct {
	Text        string             `json:"text"`
	Attachments []PromptAttachment `json:"attachments,omitempty"`
}

// EventSink receives normalized events emitted by a ProviderAdapter for one session.
type EventSink func(eventType EventType, payload any)

// ProviderAdapter isolates a single CLI backend's protocol from sonded and iOS.
type ProviderAdapter interface {
	ID() ProviderID
	Available(ctx context.Context) (bool, string)
	Capabilities() ProviderCapabilities

	ListSessions(ctx context.Context, opts ListOptions) ([]SessionSummary, error)
	CreateSession(ctx context.Context, req CreateSessionRequest, sink EventSink) (SessionDetail, error)
	OpenSession(ctx context.Context, nativeID string, cwd string, sink EventSink) (SessionDetail, error)
	CloseSession(ctx context.Context, nativeID string) error

	SendPrompt(ctx context.Context, nativeID string, req PromptRequest) error
	CancelTurn(ctx context.Context, nativeID string) error
	RespondApproval(ctx context.Context, nativeID string, approvalID string, optionID string) error
	SetConfig(ctx context.Context, nativeID string, configID string, value string) ([]ConfigOption, error)

	Shutdown() error
}

// FormatSessionID creates a globally unique session identifier `<provider>:<native_id>`.
func FormatSessionID(provider ProviderID, nativeID string) string {
	return string(provider) + ":" + nativeID
}

// ParseSessionID splits `<provider>:<native_id>`.
func ParseSessionID(sessionID string) (ProviderID, string, error) {
	idx := strings.IndexByte(sessionID, ':')
	if idx <= 0 || idx == len(sessionID)-1 {
		return "", "", fmt.Errorf("invalid session_id %q (expected <provider>:<native_id>)", sessionID)
	}
	return ProviderID(sessionID[:idx]), sessionID[idx+1:], nil
}
