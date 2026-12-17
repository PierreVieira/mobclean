package scan

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestLinkTasks(t *testing.T) {
	wt := "/r/.claude/worktrees/watch-page"
	gone := "/r/.claude/worktrees/old"
	nested := wt + "/.claude/worktrees/inner"
	tasks := TaskIndex{}
	tasks.addWorktree(WorktreeFacts{Worktree: Worktree{Path: wt, Branch: "feature/watch-page"}}, Keep)
	tasks.addGoneWorktree(gone, "feature/old")
	items := []*Item{
		{ID: "wt", Category: CatWorktree, Path: wt, taskKey: wt},
		{ID: "inner", Category: CatWorktree, Path: nested, taskKey: nested},
		{ID: "avd", Category: CatAVD, taskKey: taskKeyOf(tasks.find([]string{"watch-page"}), nil, false)},
		{ID: "dd", Category: CatDerivedData, Details: Details{Project: wt + "/iosApp/iosApp.xcodeproj"}},
		{ID: "dd-inner", Category: CatDerivedData, Details: Details{Project: nested + "/iosApp/iosApp.xcodeproj"}},
		{ID: "dd-main", Category: CatDerivedData, Details: Details{Project: "/r/iosApp/iosApp.xcodeproj"}},
		{ID: "dd-prefix", Category: CatDerivedData, Details: Details{Project: wt + "-wide/iosApp.xcodeproj"}},
		// The leftovers of a finished task: its worktree's record, its
		// emulator (found by the branch slug) and its DerivedData.
		{ID: "gone", Category: CatWorktree, Path: gone, taskKey: gone},
		{ID: "avd-old", Category: CatAVD, taskKey: taskKeyOf(tasks.find([]string{"old"}), nil, false)},
		{ID: "dd-old", Category: CatDerivedData, Details: Details{Project: gone + "/iosApp/iosApp.xcodeproj"}},
		// A prefixed task that left nothing: its emulator and simulator.
		{ID: "avd-x", Category: CatAVD, taskKey: taskKeyOf(nil, []string{"x-task"}, true)},
		{ID: "sim-x", Category: CatSimulator, taskKey: taskKeyOf(nil, []string{"x-task"}, true)},
		{ID: "lonely", Category: CatSimulator, taskKey: taskKeyOf(nil, []string{"y"}, false)},
	}
	linkTasks(items)
	want := map[string][]string{
		"wt": {"avd", "dd"}, "avd": {"wt", "dd"}, "dd": {"wt", "avd"},
		"inner": {"dd-inner"}, "dd-inner": {"inner"},
		"gone": {"avd-old", "dd-old"}, "avd-old": {"gone", "dd-old"}, "dd-old": {"gone", "avd-old"},
		"avd-x": {"sim-x"}, "sim-x": {"avd-x"},
	}
	for _, it := range items {
		if got := it.Details.Linked; !reflect.DeepEqual(got, want[it.ID]) {
			t.Errorf("%s linked %v, want %v", it.ID, got, want[it.ID])
		}
	}
}

func TestLinkTasksThroughASymlink(t *testing.T) {
	real := t.TempDir()
	real, _ = filepath.EvalSymlinks(real)
	wt := filepath.Join(real, "wt")
	if err := os.MkdirAll(filepath.Join(wt, "app"), 0o755); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(real, link); err != nil {
		t.Fatal(err)
	}
	items := []*Item{
		{ID: "wt", Category: CatWorktree, Path: wt, taskKey: wt},
		// Xcode opened it through the link; the project file is gone.
		{ID: "dd", Category: CatDerivedData, Details: Details{Project: filepath.Join(link, "wt", "app", "gone.xcodeproj")}},
	}
	linkTasks(items)
	if !reflect.DeepEqual(items[1].Details.Linked, []string{"wt"}) {
		t.Fatalf("linked %v", items[1].Details.Linked)
	}
}

func TestDetailsJSON(t *testing.T) {
	f := WorktreeFacts{Worktree: Worktree{Branch: "feature/x"}, Ahead: 0, Dirty: 0,
		LastActive: time.Date(2026, 12, 15, 13, 58, 40, 512345678, time.FixedZone("BRT", -3*3600)),
		PR:         &PR{Number: 10, State: "MERGED", URL: "https://github.com/o/r/pull/10", MergedAt: "2026-12-17T20:37:32Z"}}
	b, err := json.Marshal(worktreeDetails(f))
	if err != nil {
		t.Fatal(err)
	}
	got := string(b)
	// Zero counts are facts, not missing values: they must be printed. Times
	// are UTC whole seconds, which Swift's .iso8601 decoder takes.
	for _, want := range []string{`"commits_ahead":0`, `"uncommitted":0`, `"commits_after_merge":0`,
		`"merged_at":"2026-12-17T20:37:32Z"`, `"url":"https://github.com/o/r/pull/10"`, `"last_active":"2026-12-15T16:58:40Z"`} {
		if !strings.Contains(got, want) {
			t.Errorf("%s lacks %s", got, want)
		}
	}
	open, _ := json.Marshal(worktreeDetails(WorktreeFacts{PR: &PR{Number: 1, State: "OPEN"}}))
	if strings.Contains(string(open), "merged_at") || strings.Contains(string(open), "commits_after_merge") || strings.Contains(string(open), "last_active") {
		t.Errorf("an open PR has no merge facts, an unknown time is left out: %s", open)
	}
	unknown, _ := json.Marshal(worktreeDetails(WorktreeFacts{AheadUnknown: true, UnpushedUnknown: true, DirtyUnknown: true}))
	if strings.Contains(string(unknown), "commits_ahead") || strings.Contains(string(unknown), "unpushed") || strings.Contains(string(unknown), "uncommitted") {
		t.Errorf("a count git could not give is left out, not 0: %s", unknown)
	}
}

func TestParseGHOutput(t *testing.T) {
	out := `[{"headRefName":"feature/a","headRefOid":"abc","mergedAt":"2026-12-17T20:37:32Z","number":10,"state":"MERGED","url":"https://github.com/o/r/pull/10"},
{"headRefName":"feature/b","headRefOid":"def","mergedAt":null,"number":11,"state":"OPEN","url":"https://github.com/o/r/pull/11"},
{"headRefName":"feature/c","headRefOid":"ghi","mergedAt":"","number":12,"state":"CLOSED","url":""}]`
	var prs []PR
	if err := json.Unmarshal([]byte(out), &prs); err != nil {
		t.Fatalf("an odd mergedAt must not make the list unreadable: %v", err)
	}
	if d := prDetails(&prs[0]); d.MergedAt == nil || !d.MergedAt.Equal(time.Date(2026, 12, 17, 20, 37, 32, 0, time.UTC)) {
		t.Errorf("merged_at %v", d.MergedAt)
	}
	for _, pr := range prs[1:] {
		if d := prDetails(&pr); d.MergedAt != nil {
			t.Errorf("PR %d: merged_at %v", pr.Number, d.MergedAt)
		}
	}
}

func TestParsePlistXML(t *testing.T) {
	doc := `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>LastAccessedDate</key>
	<date>2026-12-17T20:08:07Z</date>
	<key>Nested</key>
	<dict><key>WorkspacePath</key><string>/wrong</string></dict>
	<key>WorkspacePath</key>
	<string>/Users/me/app/iosApp.xcodeproj</string>
</dict>
</plist>`
	got, err := parsePlistXML(doc)
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{"LastAccessedDate": "2026-12-17T20:08:07Z", "WorkspacePath": "/Users/me/app/iosApp.xcodeproj"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}
