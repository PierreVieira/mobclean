// Package progress writes what mobclean is doing as it goes, one JSON object
// per line (NDJSON), for an app to show live.
package progress

import (
	"encoding/json"
	"io"
	"sync"
	"time"
)

// Event is one line. Event says which kind it is; each kind fills its own
// fields, the rest are left out. Counts are pointers so that 0 is printed.
type Event struct {
	Event string    `json:"event"`
	Time  time.Time `json:"time"`
	// Phase is the step of a scan or clean the event belongs to; every event has one.
	Phase string `json:"phase,omitempty"`
	// Repo is the repository a per-repository phase works on.
	Repo string `json:"repo,omitempty"`
	// Items is how many items a phase found (phase_end).
	Items *int `json:"items,omitempty"`
	// ElapsedMS is how long a phase took (phase_end).
	ElapsedMS *int64 `json:"elapsed_ms,omitempty"`
	// Done and Total count what a phase or clean has gone through, and
	// what it will go through.
	Done  *int `json:"done,omitempty"`
	Total *int `json:"total,omitempty"`
	// ID and Name are the item an item_* or measured event is about.
	ID   string `json:"id,omitempty"`
	Name string `json:"name,omitempty"`
	// Bytes is an item's size, or what a clean will free in all (clean_start).
	Bytes *int64 `json:"bytes,omitempty"`
	// KnownBytes is what the items the measure phase leaves out hold, their size
	// being known already (its phase_start).
	KnownBytes *int64 `json:"known_bytes,omitempty"`
	// CountedBytes is what the measure phase counted so far, over all its items
	// (measuring, measured): it ends at the sum of their sizes.
	CountedBytes *int64 `json:"counted_bytes,omitempty"`
	// FreedBytes is what the clean freed in all, clones counted once; only in clean_end.
	FreedBytes *int64 `json:"freed_bytes,omitempty"`
	// Removed, Failed and Skipped count a clean's results (clean_end; Skipped
	// only what was skipped during the removal).
	Removed *int `json:"removed,omitempty"`
	Failed  *int `json:"failed,omitempty"`
	Skipped *int `json:"skipped,omitempty"`
	// Stopped is true in clean_end when a signal stopped the clean, and
	// NotReached is how many items it did not get to.
	Stopped    bool `json:"stopped,omitempty"`
	NotReached *int `json:"not_reached,omitempty"`
	// Error is why an item failed or was skipped.
	Error string `json:"error,omitempty"`
}

// Kinds of events.
const (
	PhaseStart  = "phase_start"
	PhaseEnd    = "phase_end"
	Measuring   = "measuring"
	Measured    = "measured"
	CleanStart  = "clean_start"
	ItemStarted = "item_started"
	ItemRemoved = "item_removed"
	ItemFailed  = "item_failed"
	ItemSkipped = "item_skipped"
	CleanEnd    = "clean_end"
)

// Kinds lists every kind, for the contract test and the docs.
var Kinds = []string{PhaseStart, PhaseEnd, Measuring, Measured, CleanStart, ItemStarted, ItemRemoved, ItemFailed, ItemSkipped, CleanEnd}

// Reporter writes events. A nil Reporter writes nothing, so callers need no check.
type Reporter struct {
	mu     sync.Mutex
	w      io.Writer
	to     func(Event) // takes the events instead of w, when not nil
	now    func() time.Time
	broken bool // a write failed: the reader is gone, so stop writing
}

// New writes events to w.
func New(w io.Writer) *Reporter { return &Reporter{w: w, now: time.Now} }

// NewFunc gives events to f, one at a time, for a caller in the same process.
func NewFunc(f func(Event)) *Reporter { return &Reporter{to: f, now: time.Now} }

// Emit writes one event, stamped with the time. Safe from several goroutines.
func (r *Reporter) Emit(e Event) {
	if r == nil {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	// Why: UTC whole seconds, like every time mobclean prints; elapsed_ms
	// carries the precision.
	if r.broken {
		return
	}
	e.Time = r.now().UTC().Truncate(time.Second)
	if r.to != nil {
		r.to(e)
		return
	}
	b, err := json.Marshal(e)
	if err != nil {
		return
	}
	// Why: progress is a side channel; a reader that went away must not stop
	// a clean halfway, so a failed write only ends the events.
	if _, err := r.w.Write(append(b, '\n')); err != nil {
		r.broken = true
	}
}

// Phase writes phase_start, and returns the function that writes its
// phase_end with how many items it found. total, when not nil, is how many
// steps the phase will take.
func (r *Reporter) Phase(phase, repo string, total *int) func(items int) {
	return r.PhaseOf(Event{Phase: phase, Repo: repo, Total: total})
}

// PhaseOf is Phase for a phase_start that says more: start has its phase and
// whatever else it carries.
func (r *Reporter) PhaseOf(start Event) func(items int) {
	if r == nil {
		return func(int) {}
	}
	began := r.now()
	start.Event = PhaseStart
	r.Emit(start)
	return func(items int) {
		ms := r.now().Sub(began).Milliseconds()
		r.Emit(Event{Event: PhaseEnd, Phase: start.Phase, Repo: start.Repo, Items: &items, ElapsedMS: &ms})
	}
}

// Int and Int64 make the pointers Event wants.
func Int(n int) *int       { return &n }
func Int64(n int64) *int64 { return &n }
