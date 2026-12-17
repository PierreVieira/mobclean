package scan

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestLinkTasks(t *testing.T) {
	wt := "/r/.claude/worktrees/watch-page"
	items := []*Item{
		{ID: "wt", Category: CatWorktree, Path: wt, taskKey: wt},
		{ID: "avd", Category: CatAVD, taskKey: taskKeyOf(&Task{Slug: "watch-page", Worktree: wt})},
		{ID: "dd", Category: CatDerivedData, Details: Details{Project: wt + "/iosApp/iosApp.xcodeproj"}},
		{ID: "dd-main", Category: CatDerivedData, Details: Details{Project: "/r/iosApp/iosApp.xcodeproj"}},
		{ID: "dd-prefix", Category: CatDerivedData, Details: Details{Project: wt + "-wide/iosApp.xcodeproj"}},
		// A task whose worktree is gone still links its emulator and simulator.
		{ID: "avd2", Category: CatAVD, taskKey: taskKeyOf(&Task{Slug: "old"})},
		{ID: "sim2", Category: CatSimulator, taskKey: taskKeyOf(&Task{Slug: "old"})},
		{ID: "lonely", Category: CatSimulator, taskKey: taskKeyOf(nil)},
	}
	linkTasks(items)
	want := map[string][]string{
		"wt": {"avd", "dd"}, "avd": {"wt", "dd"}, "dd": {"wt", "avd"},
		"avd2": {"sim2"}, "sim2": {"avd2"},
	}
	for _, it := range items {
		if got := it.Details.Linked; !reflect.DeepEqual(got, want[it.ID]) {
			t.Errorf("%s linked %v, want %v", it.ID, got, want[it.ID])
		}
	}
}

func TestDetailsJSON(t *testing.T) {
	merged := time.Date(2026, 12, 17, 20, 37, 32, 0, time.UTC)
	f := WorktreeFacts{Worktree: Worktree{Branch: "feature/x"}, Ahead: 0, Dirty: 0,
		PR: &PR{Number: 10, State: "MERGED", URL: "https://github.com/o/r/pull/10", MergedAt: merged}}
	b, err := json.Marshal(worktreeDetails(f))
	if err != nil {
		t.Fatal(err)
	}
	got := string(b)
	// Zero counts are facts, not missing values: they must be printed.
	for _, want := range []string{`"commits_ahead":0`, `"uncommitted":0`, `"commits_after_merge":0`, `"merged_at":"2026-12-17T20:37:32Z"`, `"url":"https://github.com/o/r/pull/10"`} {
		if !strings.Contains(got, want) {
			t.Errorf("%s lacks %s", got, want)
		}
	}
	if strings.Contains(got, "last_active") {
		t.Errorf("an unknown time must be left out: %s", got)
	}
	open, _ := json.Marshal(worktreeDetails(WorktreeFacts{PR: &PR{Number: 1, State: "OPEN"}}))
	if strings.Contains(string(open), "merged_at") || strings.Contains(string(open), "commits_after_merge") {
		t.Errorf("an open PR has no merge facts: %s", open)
	}
}
