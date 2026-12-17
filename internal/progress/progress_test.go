package progress

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestNilReporterWritesNothing(t *testing.T) {
	var r *Reporter
	r.Emit(Event{Event: ItemStarted})
	r.Phase("x", "", nil)(3)
}

func TestPhaseWritesStartAndEnd(t *testing.T) {
	var buf bytes.Buffer
	r := New(&buf)
	clock := time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)
	r.now = func() time.Time { return clock }
	end := r.Phase("worktrees", "/r", nil)
	clock = clock.Add(250 * time.Millisecond)
	end(0)
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("lines %q", lines)
	}
	var first, last map[string]any
	_ = json.Unmarshal([]byte(lines[0]), &first)
	_ = json.Unmarshal([]byte(lines[1]), &last)
	if first["event"] != PhaseStart || first["phase"] != "worktrees" || first["repo"] != "/r" {
		t.Errorf("start %v", first)
	}
	// A phase that found nothing says so: 0 is printed, not left out.
	if last["event"] != PhaseEnd || last["items"] != 0.0 || last["elapsed_ms"] != 250.0 {
		t.Errorf("end %v", last)
	}
}

func TestEmitFromManyGoroutinesKeepsLinesWhole(t *testing.T) {
	var buf bytes.Buffer
	r := New(&buf)
	var wg sync.WaitGroup
	for i := 0; i < 50; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			r.Emit(Event{Event: Measured, Done: Int(i), Name: strings.Repeat("x", 200)})
		}(i)
	}
	wg.Wait()
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	if len(lines) != 50 {
		t.Fatalf("%d lines", len(lines))
	}
	for _, l := range lines {
		if !json.Valid([]byte(l)) {
			t.Fatalf("broken line %q", l)
		}
	}
}

type brokenWriter struct{ writes int }

func (b *brokenWriter) Write(p []byte) (int, error) {
	b.writes++
	return 0, errors.New("broken pipe")
}

func TestAReaderThatLeftEndsTheEventsOnly(t *testing.T) {
	w := &brokenWriter{}
	r := New(w)
	for i := 0; i < 3; i++ {
		r.Emit(Event{Event: ItemStarted})
	}
	if w.writes != 1 {
		t.Fatalf("%d writes after the first failed, want none", w.writes-1)
	}
}
