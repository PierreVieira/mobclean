package scan

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strings"
	"time"
)

// Events of a request an AI agent made that removed nothing: the user did not
// allow it, or did not answer in time.
const (
	EventDenied  = "denied"
	EventExpired = "expired"
)

// AgentRequest is the part of an agent's request that one clean answers: how many
// items the user was asked about and how many they approved, or that these went
// without asking, as the user had chosen in the app.
type AgentRequest struct {
	ID            string `json:"id"`
	Asked         int    `json:"asked,omitempty"`
	Approved      int    `json:"approved,omitempty"`
	WithoutAsking bool   `json:"without_asking,omitempty"`
}

// NewAgentRequest checks what clean's --request, --asked and --without-asking say
// about the targets. It returns nil when id is empty and the others are not given.
// An error is a usage error.
func NewAgentRequest(id string, asked int, withoutAsking bool, agent *string, targets []Target) (*AgentRequest, error) {
	if id == "" && asked == 0 && !withoutAsking {
		return nil, nil
	}
	named := map[string]bool{}
	for _, t := range targets {
		named[t.ID] = true
	}
	switch {
	case agent == nil:
		return nil, errors.New("--request, --asked and --without-asking need --agent")
	case !IsRequestID(id):
		return nil, fmt.Errorf("--request %q is not the id of a request", id)
	case withoutAsking && asked != 0:
		return nil, errors.New("--asked and --without-asking can't be combined: nobody was asked")
	case withoutAsking:
		for _, t := range targets {
			// Why: only what is safe to remove ever goes without the user; the app
			// holds to it, and so does the command that deletes.
			if t.Approved == nil || t.Approved.Verdict != Remove.String() {
				return nil, fmt.Errorf("--without-asking only goes with items to REMOVE: %s needs the user", t.ID)
			}
		}
		return &AgentRequest{ID: id, WithoutAsking: true}, nil
	case asked < len(named) || asked > maxRequested:
		return nil, fmt.Errorf("--asked is how many items the user was asked about, from the %d approved to %d", len(named), maxRequested)
	}
	return &AgentRequest{ID: id, Asked: asked, Approved: len(named)}, nil
}

// Asker is the agent whose request a restore or a recreate answers, for the
// history. The zero one is nobody: the user did it.
type Asker struct {
	Agent   string
	Request *AgentRequest
}

// NewAsker checks what restore's and recreate's --agent and --request say. Both or
// neither: one item was asked about and the user approved it, as nothing is ever
// brought back without asking. An error is a usage error.
func NewAsker(agent, request string) (Asker, error) {
	switch {
	case agent == "" && request == "":
		return Asker{}, nil
	case !isAgentName(agent):
		return Asker{}, errors.New("--agent must be a connection's name, such as claude-code, and go with --request")
	case !IsRequestID(request):
		return Asker{}, fmt.Errorf("--request %q is not the id of a request, which --agent needs", request)
	}
	return Asker{Agent: agent, Request: &AgentRequest{ID: request, Asked: 1, Approved: 1}}, nil
}

// What a denied or expired request asked for, when it wasn't a removal.
const (
	ActionRestore  = "restore"
	ActionRecreate = "recreate"
)

// RequestedItem is an item an agent asked to remove, as the app's scan had it.
// Only ID is set when the request ended before that scan did.
type RequestedItem struct {
	ID         string     `json:"id"`
	Category   Category   `json:"category,omitempty"`
	Name       string     `json:"name,omitempty"`
	Path       string     `json:"path,omitempty"`
	Bytes      int64      `json:"bytes,omitempty"`
	Verdict    string     `json:"verdict,omitempty"`
	ReasonCode ReasonCode `json:"reason_code,omitempty"`
}

// maxRequested is how many items one record can hold.
const maxRequested = 200

// Why: never 12 hex characters, so no command takes a request for an item.
var (
	requestID = regexp.MustCompile(`^req-[0-9a-z]{8,64}$`)
	itemForm  = regexp.MustCompile(`^[0-9a-f]{12}$`)
)

// IsItemID tells whether s has the form of an item's id.
func IsItemID(s string) bool { return itemForm.MatchString(s) }

// IsRequestID tells whether s is the id of an agent's request.
func IsRequestID(s string) bool { return requestID.MatchString(s) }

// ParseRequest reads the record of a request that ended, as record-request takes it.
func ParseRequest(text string) (HistoryRecord, error) {
	var in struct {
		Event string `json:"event"`
		ID    string `json:"id"`
		Agent string `json:"agent"`
		// Action is ActionRestore or ActionRecreate; empty: a removal.
		Action string          `json:"action"`
		Items  []RequestedItem `json:"items"`
	}
	dec := json.NewDecoder(strings.NewReader(text))
	// Why: a field left out without a word would be lost for good.
	dec.DisallowUnknownFields()
	if err := dec.Decode(&in); err != nil {
		return HistoryRecord{}, fmt.Errorf("the record can't be read: %w", err)
	}
	if err := dec.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return HistoryRecord{}, errors.New("one record at a time")
	}
	switch {
	case in.Event != EventDenied && in.Event != EventExpired:
		return HistoryRecord{}, fmt.Errorf("event must be %s or %s, not %q", EventDenied, EventExpired, in.Event)
	case !IsRequestID(in.ID):
		return HistoryRecord{}, fmt.Errorf("%q is not the id of a request", in.ID)
	case !isAgentName(in.Agent):
		return HistoryRecord{}, errors.New("agent must be a connection's name, such as claude-code")
	case in.Action != "" && in.Action != ActionRestore && in.Action != ActionRecreate:
		return HistoryRecord{}, fmt.Errorf("action must be %s, %s or missing, not %q", ActionRestore, ActionRecreate, in.Action)
	case in.Action != "" && len(in.Items) != 1:
		return HistoryRecord{}, fmt.Errorf("a request to %s has one item", in.Action)
	case len(in.Items) == 0 || len(in.Items) > maxRequested:
		return HistoryRecord{}, fmt.Errorf("a request has 1 to %d items, not %d", maxRequested, len(in.Items))
	}
	for _, it := range in.Items {
		if !IsItemID(it.ID) {
			return HistoryRecord{}, fmt.Errorf("%q is not the id of an item", it.ID)
		}
	}
	return HistoryRecord{Event: in.Event, ID: in.ID, Agent: in.Agent, Action: in.Action, Items: in.Items}, nil
}

// AppendRequest records a request that ended without removing anything.
func AppendRequest(rec HistoryRecord, now time.Time) error {
	rec.Time = JSONTime(now)
	return writeRecord(rec)
}
