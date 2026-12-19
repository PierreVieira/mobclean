package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"testing"

	"github.com/PierreVieira/mobclean/internal/progress"
	"github.com/PierreVieira/mobclean/internal/scan"
)

func TestSplitIDs(t *testing.T) {
	got := splitIDs([]string{"a1,b2", " c3 ", "", "d4,"})
	if want := []string{"a1", "b2", "c3", "d4"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestFlagOn(t *testing.T) {
	for args, want := range map[string]bool{"--json": true, "-json": true, "--json=true": true, "--json=1": true,
		"--json=false": false, "-json=0": false, "--json=maybe": true, "--jsonx": false, "--yes": false} {
		if got := flagOn([]string{"--id", "x", args}, "json"); got != want {
			t.Errorf("%s: got %v, want %v", args, got, want)
		}
	}
}

func TestRemoveAllWritesProgress(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	var buf bytes.Buffer
	ok := scan.NewItem("a1", "one", t.TempDir()+"/gone", scan.Remove, scan.CodePRMerged, func() error { return nil })
	ok.Bytes = 10
	bad := scan.NewItem("b2", "two", t.TempDir(), scan.Remove, scan.CodePRMerged, func() error { return errors.New("busy") })
	removed, failed, _, _ := removeAll([]*scan.Item{ok, bad}, progress.New(&buf), nil, func(*scan.Item) {}, func(*scan.Item, error) {}, func(scan.Skip) {})
	if len(removed) != 1 || failed != 1 {
		t.Fatalf("removed %d, failed %d", len(removed), failed)
	}
	var kinds []string
	var events []progress.Event
	for _, line := range strings.Split(strings.TrimSpace(buf.String()), "\n") {
		var e progress.Event
		if err := json.Unmarshal([]byte(line), &e); err != nil {
			t.Fatal(err)
		}
		kinds = append(kinds, e.Event)
		events = append(events, e)
	}
	want := []string{"clean_start", "item_started", "item_removed", "item_started", "item_failed", "clean_end"}
	if !reflect.DeepEqual(kinds, want) {
		t.Fatalf("events %v, want %v", kinds, want)
	}
	if e := events[2]; e.ID != "a1" || *e.Bytes != 10 || *e.Done != 1 || *e.Total != 2 {
		t.Errorf("item_removed %+v", e)
	}
	if e := events[4]; e.ID != "b2" || e.Error != "busy" {
		t.Errorf("item_failed %+v", e)
	}
	if e := events[5]; *e.Removed != 1 || *e.Failed != 1 || *e.FreedBytes != 10 {
		t.Errorf("clean_end %+v", e)
	}
	for _, e := range events {
		if e.Phase != scan.PhaseClean {
			t.Errorf("%s has phase %q, want clean", e.Event, e.Phase)
		}
	}
}

func TestRemoveAllStopsAfterTheItemBeingRemoved(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	stop := false
	var deleted []string
	mk := func(id string) *scan.Item {
		return scan.NewItem(id, "item-"+id, t.TempDir()+"/gone", scan.Remove, scan.CodePRMerged, func() error {
			deleted = append(deleted, id)
			stop = true // the signal comes while this item is being removed
			return nil
		})
	}
	var buf bytes.Buffer
	removed, failed, notReached, stopped := removeAll([]*scan.Item{mk("a"), mk("b"), mk("c")}, progress.New(&buf), func() bool { return stop }, func(*scan.Item) {}, func(*scan.Item, error) {}, func(scan.Skip) {})
	if len(removed) != 1 || failed != 0 || !reflect.DeepEqual(deleted, []string{"a"}) {
		t.Fatalf("removed %d, failed %d, deleted %v: the item being removed is finished, then it stops", len(removed), failed, deleted)
	}
	if !stopped || len(notReached) != 2 || notReached[0].ID != "b" || notReached[1].ID != "c" {
		t.Fatalf("not reached %v", notReached)
	}
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	var end progress.Event
	if err := json.Unmarshal([]byte(lines[len(lines)-1]), &end); err != nil {
		t.Fatal(err)
	}
	if end.Event != progress.CleanEnd || !end.Stopped || *end.NotReached != 2 || *end.Removed != 1 {
		t.Fatalf("clean_end %+v", end)
	}
}

func TestAStopDuringTheLastItemIsStillReported(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	stop := false
	only := scan.NewItem("a", "only", t.TempDir()+"/gone", scan.Remove, scan.CodePRMerged, func() error {
		stop = true
		return nil
	})
	var buf bytes.Buffer
	removed, _, notReached, stopped := removeAll([]*scan.Item{only}, progress.New(&buf), func() bool { return stop }, func(*scan.Item) {}, func(*scan.Item, error) {}, func(scan.Skip) {})
	if len(removed) != 1 || len(notReached) != 0 || !stopped {
		t.Fatalf("removed %d, not reached %d, stopped %v: the stop the user asked for must be reported", len(removed), len(notReached), stopped)
	}
	lines := strings.Split(strings.TrimSpace(buf.String()), "\n")
	var end progress.Event
	if err := json.Unmarshal([]byte(lines[len(lines)-1]), &end); err != nil {
		t.Fatal(err)
	}
	if !end.Stopped || *end.NotReached != 0 {
		t.Fatalf("clean_end %+v", end)
	}
}

func TestABranchThatWentThoughItFailedIsInTheHistory(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	var it *scan.Item
	it = scan.NewItem("b", "task", t.TempDir(), scan.Remove, scan.CodePRMerged, func() error {
		it.BackupRef = "refs/mobclean/branches/task"
		return errors.New("could not be put back")
	})
	it.Category = scan.CatBranch
	kept := scan.NewItem("c", "kept", "/nowhere", scan.Remove, scan.CodePRMerged, func() error { return errors.New("locked") })
	kept.Category = scan.CatBranch
	_, failed, _, _ := removeAll([]*scan.Item{it, kept}, nil, nil, func(*scan.Item) {}, func(*scan.Item, error) {}, func(scan.Skip) {})
	recs, err := scan.ReadHistory()
	if err != nil || failed != 2 || len(recs) != 1 || recs[0].BackupRef != it.BackupRef {
		t.Fatalf("failed %d, history %+v, %v", failed, recs, err)
	}
}
