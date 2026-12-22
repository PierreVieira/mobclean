package scan

import (
	"os"
	"path/filepath"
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

// With no repository scanned, or pull requests unread, every task looks gone: a
// prefixed device then waits for review instead of going.
func TestPrefixedDeviceIsNotRemovedWhenTheTasksWereNotRead(t *testing.T) {
	gone := func(opts Options) (Verdict, ReasonCode, string) {
		v, code, reason := decideDevice(nil, false, true)
		return distrustVanished(v, code, reason, opts)
	}
	if v, code, _ := gone(Options{}); v != Remove || code != CodeTaskGone {
		t.Fatalf("tasks read: got %s %s, want REMOVE task_gone", v, code)
	}
	for _, why := range []string{"no repository was scanned", "the pull requests could not be read"} {
		v, code, reason := gone(Options{tasksUnread: why})
		checkCodeVerdict(t, v, code)
		if v != Review || code != CodeTaskUnknown || !strings.Contains(reason, why) {
			t.Fatalf("%s: got %s %s (%s), want REVIEW task_unknown", why, v, code, reason)
		}
	}
	// A device whose task was found keeps its verdict.
	v, code, reason := decideDevice(&Task{PR: &PR{State: "MERGED"}}, false, true)
	if v, code, _ = distrustVanished(v, code, reason, Options{tasksUnread: "x"}); v != Remove || code != CodeTaskPRMerged {
		t.Fatalf("got %s %s, want REMOVE task_pr_merged", v, code)
	}
}

func TestAllHoldsBackPrefixedDevicesWithNoRepository(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("ANDROID_AVD_HOME", dir)
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	avd := filepath.Join(dir, "MyApp_task.avd")
	if err := os.MkdirAll(avd, 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(dir, "MyApp_task.ini"), "path="+avd+"\n")
	opts := DefaultOptions()
	opts.NoFetch, opts.DevicePrefixes = true, []string{"MyApp_"}
	// What a mistyped --repo resolves to: no repository at all.
	items, _ := All(nil, opts)
	for _, it := range items {
		if it.Category == CatAVD && it.Name == "MyApp_task" {
			if it.Verdict != Review || it.ReasonCode != CodeTaskUnknown {
				t.Fatalf("got %s %s (%s), want REVIEW task_unknown", it.Verdict, it.ReasonCode, it.Reason)
			}
			return
		}
	}
	t.Fatal("the emulator is not listed")
}

func TestARecreatedDeviceThatRunsIsNotRemovable(t *testing.T) {
	recs := []HistoryRecord{{ID: "x", Event: EventRecreated, Time: now}, {ID: "y", Event: EventRecreated, Time: now}}
	running := &Item{ID: "x", Category: CatAVD, Verdict: Keep, ReasonCode: CodeDeviceRunning, Reason: "running", remove: func() error { return nil }}
	idle := &Item{ID: "y", Category: CatSimulator, Verdict: Remove, ReasonCode: CodeTaskGone, remove: func() error { return nil }}
	items := []*Item{running, idle}
	keepRecreated(items, recs)
	if running.ReasonCode != CodeDeviceRunning || running.recreated {
		t.Fatalf("a running device reads %s, recreated %v: want it kept as running", running.ReasonCode, running.recreated)
	}
	targets, skipped := Select(items, []Target{{ID: "x"}, {ID: "y"}}, false)
	if len(targets) != 1 || targets[0] != idle {
		t.Fatalf("targets %+v, want only the idle one", targets)
	}
	if len(skipped) != 1 || skipped[0].ReasonCode != CodeKept {
		t.Fatalf("skipped %+v, want the running one, as kept", skipped)
	}
}

// One good --repo beside a mistyped one: the devices of the one left out look done too.
func TestAllHoldsBackPrefixedDevicesWhenARepoWasLeftOut(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("ANDROID_AVD_HOME", dir)
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	avd := filepath.Join(dir, "MyApp_task.avd")
	if err := os.MkdirAll(avd, 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(dir, "MyApp_task.ini"), "path="+avd+"\n")
	repo := newRepo(t)
	opts := DefaultOptions()
	opts.NoFetch, opts.DevicePrefixes = true, []string{"MyApp_"}
	opts.Repos = []string{repo, filepath.Join(t.TempDir(), "typo")}
	if got := NotRepositories(opts); len(got) != 1 || got[0] != opts.Repos[1] {
		t.Fatalf("NotRepositories = %v", got)
	}
	items, probs := All(ResolveRepos(opts), opts)
	told := false
	for _, p := range probs {
		told = told || p.Code == ProblemRepoNotFound && p.Repo == opts.Repos[1]
	}
	if !told {
		t.Fatalf("no repo_not_found problem for the folder left out: %+v", probs)
	}
	for _, it := range items {
		if it.Category == CatAVD && it.Name == "MyApp_task" {
			if it.Verdict != Review || it.ReasonCode != CodeTaskUnknown {
				t.Fatalf("got %s %s (%s), want REVIEW task_unknown", it.Verdict, it.ReasonCode, it.Reason)
			}
			return
		}
	}
	t.Fatal("the emulator is not listed")
}

// A repository with no remote has no pull requests to miss: gh failing there hides no task.
func TestARepositoryWithNoRemoteHasNoPullRequestsToMiss(t *testing.T) {
	repo := newRepo(t)
	if !hasRemote(repo) {
		t.Fatal("a clone reads as having no remote")
	}
	mustGit(t, repo, "remote", "remove", "origin")
	if hasRemote(repo) {
		t.Fatal("no remote left, but hasRemote is true")
	}
	if !hasRemote(t.TempDir()) {
		t.Fatal("where git can't tell, the cautious answer is true")
	}
}
