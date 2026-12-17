package scan

import (
	"reflect"
	"strings"
	"testing"
	"time"
)

var now = time.Date(2026, 12, 17, 12, 0, 0, 0, time.UTC)

func facts(mod func(*WorktreeFacts)) WorktreeFacts {
	f := WorktreeFacts{
		Worktree:   Worktree{Path: "/r/.claude/worktrees/task", Head: "aaa", Branch: "feature/task"},
		Base:       "origin/main",
		Ahead:      3,
		LastActive: now.Add(-72 * time.Hour),
	}
	mod(&f)
	return f
}

func TestDecideWorktree(t *testing.T) {
	merged := &PR{Number: 7, State: "MERGED", HeadRefOid: "aaa"}
	cases := []struct {
		name    string
		f       WorktreeFacts
		verdict Verdict
		reason  string
		code    ReasonCode
	}{
		{"squash-merged PR is removed even with commits ahead of base",
			facts(func(f *WorktreeFacts) { f.PR = merged; f.Unpushed = 3 }), Remove, "PR #7 merged", CodePRMerged},
		{"open PR is kept",
			facts(func(f *WorktreeFacts) { f.PR = &PR{Number: 8, State: "OPEN"} }), Keep, "PR #8 open", CodePROpen},
		{"closed PR with commits needs review",
			facts(func(f *WorktreeFacts) { f.PR = &PR{Number: 9, State: "CLOSED"} }), Review, "closed without merging", CodePRClosed},
		{"merged PR with commits made after it needs review",
			facts(func(f *WorktreeFacts) { f.PR = merged; f.Head = "bbb"; f.AfterPR = 2 }), Review, "2 commit(s) made after it", CodeCommitsAfterMerge},
		{"merged PR with uncommitted changes needs review",
			facts(func(f *WorktreeFacts) { f.PR = merged; f.Dirty = 4 }), Review, "4 uncommitted", CodeUncommittedChanges},
		{"no commits beyond base and idle is removed",
			facts(func(f *WorktreeFacts) { f.Ahead = 0 }), Remove, "no commits beyond origin/main", CodeNoCommitsIdle},
		{"no commits yet but just started is kept",
			facts(func(f *WorktreeFacts) { f.Ahead = 0; f.LastActive = now.Add(-time.Hour) }), Keep, "no commits yet", CodeNoCommitsActive},
		{"unpushed commits without PR need review",
			facts(func(f *WorktreeFacts) { f.Unpushed = 2 }), Review, "2 unpushed commit(s), no PR", CodeUnpushedCommits},
		{"pushed branch without PR needs review",
			facts(func(f *WorktreeFacts) {}), Review, "pushed branch without a PR", CodePushedNoPR},
		{"locked is kept even when merged",
			facts(func(f *WorktreeFacts) { f.PR = merged; f.Locked = true }), Keep, "locked", CodeLocked},
		{"counts git could not give need review, even when merged",
			facts(func(f *WorktreeFacts) { f.PR = merged; f.DirtyUnknown = true }), Review, "git could not count", CodeGitUnreadable},
		{"no default branch to count from needs review",
			facts(func(f *WorktreeFacts) { f.Ahead = 0; f.AheadUnknown = true; f.Base = "HEAD" }), Review, "no default branch", CodeGitUnreadable},
		{"in use is kept even when merged",
			facts(func(f *WorktreeFacts) { f.PR = merged; f.InUseBy = "java (pid 1)" }), Keep, "in use by java", CodeInUse},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v, code, reason := decideWorktree(c.f, now, 24*time.Hour)
			checkCodeVerdict(t, v, code)
			if v != c.verdict || code != c.code || !strings.Contains(reason, c.reason) {
				t.Fatalf("got %s %s %q, want %s %s containing %q", v, code, reason, c.verdict, c.code, c.reason)
			}
		})
	}
}

func TestDecideDevice(t *testing.T) {
	cases := []struct {
		name              string
		task              *Task
		running, prefixed bool
		verdict           Verdict
		code              ReasonCode
	}{
		{"running is kept", &Task{PR: &PR{State: "MERGED"}}, true, false, Keep, CodeDeviceRunning},
		{"unknown device is kept", nil, false, false, Keep, CodeNoTask},
		{"prefixed device of a vanished task is removed", nil, false, true, Remove, CodeTaskGone},
		{"task worktree still there is kept", &Task{Worktree: "/w"}, false, false, Keep, CodeTaskOpen},
		{"task worktree leaving now is removed", &Task{Worktree: "/w", Leaving: true}, false, false, Remove, CodeTaskDone},
		{"open PR is kept", &Task{PR: &PR{State: "OPEN"}}, false, false, Keep, CodeTaskPROpen},
		{"merged PR is removed", &Task{PR: &PR{State: "MERGED"}}, false, false, Remove, CodeTaskPRMerged},
		{"closed PR is removed", &Task{PR: &PR{State: "CLOSED"}}, false, false, Remove, CodeTaskPRClosed},
		{"branch without PR is kept", &Task{Branch: true}, false, false, Keep, CodeTaskBranch},
		{"nothing left but the slug needs review", &Task{}, false, false, Review, CodeTaskUnknown},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v, code, reason := decideDevice(c.task, c.running, c.prefixed)
			checkCodeVerdict(t, v, code)
			if v != c.verdict || code != c.code {
				t.Fatalf("got %s %s (%s), want %s %s", v, code, reason, c.verdict, c.code)
			}
		})
	}
}

func TestSlugs(t *testing.T) {
	if got := slug("BiblePlanner_Watch_Page"); got != "bibleplanner-watch-page" {
		t.Errorf("slug = %q", got)
	}
	if got := branchSlug("feature/watch-page-android-wide"); got != "watch-page-android-wide" {
		t.Errorf("branchSlug = %q", got)
	}
	got := deviceSlugCandidates("BiblePlanner_watch_page_wide")
	want := []string{"bibleplanner-watch-page-wide", "watch-page-wide", "page-wide"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("candidates = %v, want %v (no one-word suffix)", got, want)
	}
	if got := deviceTaskSlugs("BiblePlanner_vote", []string{"BiblePlanner_"}); !reflect.DeepEqual(got, []string{"vote"}) {
		t.Errorf("prefixed = %v", got)
	}
	if got := deviceTaskSlugs("Pixel_9", []string{"BiblePlanner_"}); got != nil {
		t.Errorf("unprefixed device = %v, want none", got)
	}
}

func TestTaskIndexMatchesDeviceToBranch(t *testing.T) {
	tasks := TaskIndex{}
	tasks.addPRs(PRIndex{bySlug: map[string]PR{"watch-page-android-wide": {Number: 998, State: "MERGED"}}})
	task := tasks.find(deviceSlugCandidates("BiblePlanner_watch_page_android_wide"))
	if task == nil || task.PR.Number != 998 {
		t.Fatalf("task = %+v", task)
	}
	if tasks.find(deviceSlugCandidates("Medium_Phone")) != nil {
		t.Fatal("a personal emulator must not match a task")
	}
}

func TestStaleStudioDirs(t *testing.T) {
	got := staleStudioDirs([]string{"AndroidStudio2026.2.3", "AndroidStudio2026.2.10", "AndroidStudio2025.3.1",
		"AndroidStudioPreview2026.3.1", "Chrome"})
	want := []string{"AndroidStudio2025.3.1", "AndroidStudio2026.2.3"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestWrapperVersion(t *testing.T) {
	for line, want := range map[string]string{
		`distributionUrl=https\://services.gradle.org/distributions/gradle-9.9.3-bin.zip`:    "9.9.3",
		`distributionUrl=https\://services.gradle.org/distributions/gradle-9.0-rc-1-all.zip`: "9.0-rc-1",
	} {
		if m := wrapperVersion.FindStringSubmatch(line); m == nil || m[1] != want {
			t.Errorf("%s -> %v, want %s", line, m, want)
		}
	}
}

func TestParsers(t *testing.T) {
	wts := parseWorktrees("worktree /r\nHEAD 1\nbranch refs/heads/main\n\nworktree /r/w\nHEAD 2\ndetached\nlocked\n\nworktree /gone\nHEAD 3\nbranch refs/heads/x\nprunable gitdir file points to non-existent location\n")
	if len(wts) != 3 || !wts[0].Main || wts[1].Branch != "" || !wts[1].Locked || !wts[2].Prunable || wts[2].Branch != "x" {
		t.Fatalf("worktrees = %+v", wts)
	}

	procs := ProcessIndex{
		cwds: parseLsofCwds("p10\ncjava\nfcwd\nn/r/w/sub\np11\ncbash\nfcwd\nn/r/w2\n"),
		exes: parsePsExes("  42 /r/w3/build/App.app/Contents/MacOS/App\n"),
	}
	if got := procs.inside("/r/w"); !strings.Contains(got, "java (pid 10)") {
		t.Errorf("inside(/r/w) = %q", got)
	}
	if got := procs.inside("/r/w3"); !strings.Contains(got, "App") {
		t.Errorf("app running from a worktree build not seen: %q", got)
	}
	if got := procs.inside("/r/w1"); got != "" {
		t.Errorf("a sibling folder must not match: %q", got)
	}

	p := ProcessIndex{commands: []string{"/sdk/emulator/qemu-system-aarch64 -avd BiblePlanner_vote -no-window"}}
	if !p.emulatorRunning("BiblePlanner_vote") || p.emulatorRunning("BiblePlanner_vot") {
		t.Error("emulatorRunning must match the exact AVD name")
	}

	sims := parseSimctl(`{"devices":{"rt":[{"udid":"U","name":"n","state":"Booted","isAvailable":false,"availabilityError":"gone"}]}}`)
	if len(sims) != 1 || sims[0].IsAvailable || sims[0].Error != "gone" {
		t.Fatalf("sims = %+v", sims)
	}
}
