package applink

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"time"

	"github.com/PierreVieira/mobclean/internal/scan"
)

// Every message is one line: a JSON object, then a newline.
const (
	// Version is the one both sides must speak. They are built together, so it
	// only differs while a server from before an update is still running.
	Version = 1
	// MaxCall and MaxReply are the longest lines the app and the server read.
	MaxCall  = 64 << 10
	MaxReply = 1 << 20
	// MaxIDs is how many items one request can name.
	MaxIDs = 200
	// MaxWait is how long the app holds a status call at most.
	MaxWait = 60 * time.Second
)

// What a server can ask. None of them approves a request.
const (
	OpClean    = "clean"
	OpRestore  = "restore"
	OpRecreate = "recreate"
	OpStatus   = "status"
)

// hello is the app's first line on every connection.
type hello struct {
	V    int    `json:"v"`
	Type string `json:"type"`
	// Nonce goes back in every call, so lines written before the app checked who
	// is there are refused.
	Nonce string `json:"nonce"`
}

// call is what the server asks.
type call struct {
	V     int    `json:"v"`
	Nonce string `json:"nonce"`
	Op    string `json:"op"`
	// Connection is --agent.
	Connection string   `json:"connection"`
	IDs        []string `json:"ids,omitempty"`
	// ID is the history's id of what to restore or recreate.
	ID        string `json:"id,omitempty"`
	RequestID string `json:"request_id,omitempty"`
	WaitMS    int64  `json:"wait_ms,omitempty"`
}

// reply is the app's answer to one call: Request, or Error.
type reply struct {
	V       int      `json:"v"`
	Type    string   `json:"type"`
	Error   *Error   `json:"error,omitempty"`
	Request *Request `json:"request,omitempty"`
}

// Error is a call the app refused. Nothing was removed because of it.
type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *Error) Error() string { return e.Message }

// Codes of Error.
const (
	ErrNotConnected   = "not_connected"
	ErrNotReady       = "not_ready"
	ErrUnknownRequest = "unknown_request"
	ErrTooMany        = "too_many_requests"
)

// State is where a request stands in the app.
type State string

const (
	// Checking: the app scans the items again. Waiting: the user has to decide.
	// Removing: the user approved, or let safe items go without asking.
	Checking State = "checking"
	Waiting  State = "waiting"
	Removing State = "removing"
	// Restoring: the user approved, and the app is bringing the item back.
	Restoring State = "restoring"
	// Done: the clean ended; each item has its outcome.
	Done State = "done"
	// Nothing was removed in any of these.
	Denied   State = "denied"
	Expired  State = "expired"
	Canceled State = "canceled"
	Refused  State = "refused"
	// Failed: the scan could not run, so nothing was removed, or the clean broke
	// halfway, so something may have been. Reason says which.
	Failed State = "failed"
)

// Open tells whether the request can still change.
func (s State) Open() bool { return s == Checking || s == Waiting || s == Removing || s == Restoring }

// Reasons of a Refused or Failed request.
const (
	ReasonUnknownIDs      = "unknown_ids"
	ReasonNothingToRemove = "nothing_to_remove"
	ReasonScanFailed      = "scan_failed"
	ReasonCleanFailed     = "clean_failed"
	// The history has the item, and it can't be brought back in the way asked.
	ReasonNotRestorable = "not_restorable"
	// It was brought back already.
	ReasonAlreadyBack    = "already_back"
	ReasonRestoreFailed  = "restore_failed"
	ReasonRecreateFailed = "recreate_failed"
	// The history no longer has the removal as the user saw it.
	ReasonHistoryChanged = "history_changed"
)

// Request is what the app was asked for: a removal, whose facts come from the app's
// scan, or a restore or a recreate, whose facts come from the history.
type Request struct {
	ID string `json:"id"`
	// Op is OpClean, OpRestore or OpRecreate.
	Op        string    `json:"op"`
	State     State     `json:"state"`
	ExpiresAt time.Time `json:"expires_at"`
	Reason    string    `json:"reason,omitempty"`
	Message   string    `json:"message,omitempty"`
	Items     []Item    `json:"items"`
	// UnknownIDs are in no item the app's scan lists.
	UnknownIDs []string `json:"unknown_ids,omitempty"`
	// Problems are what the app's scan could not read, a failed git fetch included.
	Problems   []Problem `json:"problems,omitempty"`
	FreedBytes int64     `json:"freed_bytes,omitempty"`
}

// Item is one item of a request, as the app's scan has it.
type Item struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Category string `json:"category"`
	Bytes    int64  `json:"bytes"`
	// Verdict is missing on an item to bring back.
	Verdict    string `json:"verdict,omitempty"`
	ReasonCode string `json:"reason_code,omitempty"`
	Reason     string `json:"reason,omitempty"`
	// Outcome is set when the request is over, or before for an item the app didn't
	// have to ask about.
	Outcome     string `json:"outcome,omitempty" jsonschema:"removed, failed, skipped, not_approved (the user left it out), not_reached (the user stopped the clean), or kept (mobclean never removes it); restored or recreated"`
	OutcomeCode string `json:"outcome_code,omitempty" jsonschema:"why it was skipped: changed means it is no longer as the user approved it"`
	OutcomeText string `json:"outcome_text,omitempty"`
	// Now is the decision of a skipped item when the clean looked at it.
	Now *Decision `json:"now,omitempty" jsonschema:"the decision when the clean looked at the item again"`
	// Back is what a restore or a recreate made.
	Back *Back `json:"back,omitempty" jsonschema:"what was restored or recreated, as it is now"`
}

// Back is an item that is back: a worktree, a branch, or an empty device.
type Back struct {
	ID   string `json:"id" jsonschema:"its id in later scans"`
	Path string `json:"path"`
	// Branch is what a worktree is on, or the branch itself; empty for a device.
	Branch string `json:"branch,omitempty"`
	// Uncommitted is how many files came back changed or untracked.
	Uncommitted int `json:"uncommitted,omitempty"`
}

// Decision is a verdict with its reason.
type Decision struct {
	Verdict    string `json:"verdict"`
	ReasonCode string `json:"reason_code,omitempty"`
	Reason     string `json:"reason,omitempty"`
}

// Problem is something the app's scan could not read.
type Problem struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Path    string `json:"path,omitempty"`
}

var (
	errLong = errors.New("a message is longer than allowed")
)

// CheckIDs validates what the agent asked to remove, and drops repeated ids.
func CheckIDs(ids []string) ([]string, error) {
	var out []string
	seen := map[string]bool{}
	for _, id := range ids {
		if !scan.IsItemID(id) {
			return nil, fmt.Errorf("%q is not an item id: pass the 12-character ids a scan returned", id)
		}
		if !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	if len(out) == 0 {
		return nil, errors.New("ids is empty: pass the ids a scan returned")
	}
	if len(out) > MaxIDs {
		return nil, fmt.Errorf("too many ids: %d at most in one request", MaxIDs)
	}
	return out, nil
}

// CheckHistoryID validates what the agent asked to bring back.
func CheckHistoryID(id string) error {
	if !scan.IsItemID(id) {
		return fmt.Errorf("%q is not the id of a removed item: pass the 12-character id of its history record", id)
	}
	return nil
}

// CheckRequestID validates the id of a request.
func CheckRequestID(id string) error {
	if !scan.IsRequestID(id) {
		return fmt.Errorf("%q is not a request_id: pass the one clean, restore or recreate returned", id)
	}
	return nil
}

// readLine reads one message of at most limit bytes into v.
func readLine(r *bufio.Reader, limit int, v any) error {
	var line []byte
	for {
		part, err := r.ReadSlice('\n')
		if len(line)+len(part) > limit+1 {
			return errLong
		}
		line = append(line, part...)
		if err == nil {
			break
		}
		if !errors.Is(err, bufio.ErrBufferFull) {
			if errors.Is(err, io.EOF) && len(line) > 0 {
				return io.ErrUnexpectedEOF
			}
			return err
		}
	}
	if err := json.Unmarshal(line, v); err != nil {
		return fmt.Errorf("a message can't be read: %w", err)
	}
	return nil
}
