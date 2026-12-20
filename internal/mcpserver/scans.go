package mcpserver

import (
	"context"
	"crypto/rand"
	"errors"
	"reflect"
	"strings"
	"sync"
	"time"

	"github.com/PierreVieira/mobclean/internal/progress"
	"github.com/PierreVieira/mobclean/internal/scan"
)

const (
	// keptScans is how many finished scans a session remembers.
	keptScans = 8
	// maxUnfinished is how many scans may be running or waiting their turn.
	maxUnfinished = 4
)

var errTooManyScans = errors.New("too many scans are running: wait for one of them with scan_status before starting another")

// found is what a whole scan returns.
type found struct {
	repos    []string
	items    []*scan.Item
	problems []scan.Problem
	at       time.Time
	totals   *Totals
}

// A request is what decides a scan's result: two equal ones can share a scan.
type request struct {
	// Repos are the roots of the repositories, in the order they were asked
	// for, like the prefixes: the first match wins in both.
	Repos          []string
	DevicePrefixes []string
	All            bool
	// FromApp: the agent named no folder, so these are the app's.
	FromApp bool
}

// options are the command line's defaults with what the agent asked.
func (r request) options() scan.Options {
	o := scan.DefaultOptions()
	o.DevicePrefixes, o.All = r.DevicePrefixes, r.All
	// Why: git fetch --prune writes to the repositories, and these tools only read.
	o.NoFetch = true
	return o
}

// runScan is a scan as the command line does it: mobclean scan --json --no-fetch.
func runScan(repos []string, opts scan.Options) found {
	items, problems := scan.All(repos, opts)
	scan.MeasureUntil(opts.Context, items, opts.Progress)
	return found{repos: repos, items: items, problems: problems, at: scan.JSONTime(time.Now())}
}

// A job is one scan, which can outlive the call that started it.
type job struct {
	id     string
	in     request
	ctx    context.Context
	cancel context.CancelFunc
	// done is closed when the scan ended and out is set, or it was canceled.
	done chan struct{}
	out  found

	// Guarded by scans.mu.
	waiting int  // calls waiting for it now
	told    bool // a call returned its id, so someone may come back for it
	step    Progress
}

// finished tells whether the whole scan ran.
func (j *job) finished() bool {
	select {
	case <-j.done:
		return j.ctx.Err() == nil
	default:
		return false
	}
}

// scans runs a session's scans, one at a time: two at once would fetch the
// same repositories and fight over git's locks.
type scans struct {
	ctx  context.Context // the session: when it ends, so do the scans
	run  func([]string, scan.Options) found
	turn chan struct{} // holds one value while a scan runs
	wg   sync.WaitGroup

	mu   sync.Mutex
	jobs []*job // oldest first
}

func newScans(ctx context.Context, run func([]string, scan.Options) found) *scans {
	return &scans{ctx: ctx, run: run, turn: make(chan struct{}, 1)}
}

// start begins a scan, or joins one that is asking the same and has not ended,
// and counts the caller as waiting for it: call wait next.
func (s *scans) start(in request) (*job, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.ctx.Err(); err != nil {
		return nil, err
	}
	unfinished := 0
	for _, j := range s.jobs {
		if j.finished() {
			continue
		}
		if reflect.DeepEqual(j.in, in) {
			j.waiting++
			return j, nil
		}
		unfinished++
	}
	if unfinished >= maxUnfinished {
		return nil, errTooManyScans
	}
	j := &job{id: strings.ToLower(rand.Text()[:12]), in: in, done: make(chan struct{}), waiting: 1, step: Progress{Phase: phaseQueued}}
	j.ctx, j.cancel = context.WithCancel(s.ctx)
	s.jobs = append(s.jobs, j)
	s.forgetOld()
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		defer close(j.done)
		select {
		case s.turn <- struct{}{}:
			defer func() { <-s.turn }()
		case <-j.ctx.Done():
			return
		}
		opts := in.options()
		opts.Context = j.ctx
		opts.Progress = progress.NewFunc(func(e progress.Event) { s.onStep(j, e) })
		out := s.run(in.Repos, opts)
		if j.ctx.Err() == nil {
			out.totals = totals(out.items)
			j.out = out
		}
	}()
	return j, nil
}

// forgetOld drops the oldest finished scans beyond keptScans. Called with mu held.
func (s *scans) forgetOld() {
	finished := 0
	for _, j := range s.jobs {
		if j.finished() {
			finished++
		}
	}
	kept := s.jobs[:0:0]
	for _, j := range s.jobs {
		if finished > keptScans && j.finished() {
			finished--
			j.cancel()
			continue
		}
		kept = append(kept, j)
	}
	s.jobs = kept
}

// find returns the scan with this id and counts the caller as waiting for it,
// or nil.
func (s *scans) find(id string) *job {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, j := range s.jobs {
		if j.id == id {
			j.waiting++
			return j
		}
	}
	return nil
}

// wait waits for the scan for at most limit and tells whether it ended. A scan
// is stopped when the last call waiting for it is canceled before anyone was
// told its id: nobody could ask for it again.
func (s *scans) wait(ctx context.Context, j *job, limit time.Duration) (ended bool, step Progress, err error) {
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case <-j.done:
		ended = true
	case <-timer.C:
	case <-ctx.Done():
	case <-s.ctx.Done():
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	j.waiting--
	if err := errors.Join(ctx.Err(), s.ctx.Err()); err != nil {
		if !j.told && j.waiting == 0 && !j.finished() {
			j.cancel()
			s.drop(j)
		}
		return false, Progress{}, err
	}
	j.told = true
	return ended, j.step, nil
}

// drop forgets one scan. Called with mu held.
func (s *scans) drop(gone *job) {
	kept := s.jobs[:0:0]
	for _, j := range s.jobs {
		if j != gone {
			kept = append(kept, j)
		}
	}
	s.jobs = kept
}

// item finds an item by id in the finished scans, the newest first, or only in
// the scan scanID names.
func (s *scans) item(id, scanID string) (*job, *scan.Item) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := len(s.jobs) - 1; i >= 0; i-- {
		j := s.jobs[i]
		if (scanID != "" && j.id != scanID) || !j.finished() {
			continue
		}
		for _, it := range j.out.items {
			if it.ID == id {
				return j, it
			}
		}
	}
	return nil, nil
}

// onStep keeps the step a scan is on.
func (s *scans) onStep(j *job, e progress.Event) {
	if e.Event != progress.PhaseStart && e.Event != progress.Measured {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	j.step = Progress{Phase: e.Phase, Repo: e.Repo, Done: e.Done, Total: e.Total}
}
