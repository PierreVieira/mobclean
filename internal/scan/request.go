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
		Event string          `json:"event"`
		ID    string          `json:"id"`
		Agent string          `json:"agent"`
		Items []RequestedItem `json:"items"`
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
	case len(in.Items) == 0 || len(in.Items) > maxRequested:
		return HistoryRecord{}, fmt.Errorf("a request has 1 to %d items, not %d", maxRequested, len(in.Items))
	}
	for _, it := range in.Items {
		if !IsItemID(it.ID) {
			return HistoryRecord{}, fmt.Errorf("%q is not the id of an item", it.ID)
		}
	}
	return HistoryRecord{Event: in.Event, ID: in.ID, Agent: in.Agent, Items: in.Items}, nil
}

// AppendRequest records a request that ended without removing anything.
func AppendRequest(rec HistoryRecord, now time.Time) error {
	rec.Time = JSONTime(now)
	return writeRecord(rec)
}
