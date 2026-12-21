package scan

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

const day = 24 * time.Hour

var branchOpts = Options{MinIdle: day, BranchIdle: DefaultBranchIdle, AlwaysKeep: DefaultAlwaysKeep}

func gitAt(t *testing.T, age time.Duration, dir string, args ...string) string {
	t.Helper()
	at := fmt.Sprintf("%d +0000", time.Now().Add(-age).Unix())
	out, err := gitx.Run(dir, []string{"GIT_COMMITTER_DATE=" + at, "GIT_AUTHOR_DATE=" + at}, "git", args...)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// commitOn adds a commit made age ago on top of parent and returns it.
func commitOn(t *testing.T, repo, parent string, age time.Duration) string {
	t.Helper()
	return gitAt(t, age, repo, "commit-tree", parent+"^{tree}", "-p", parent, "-m", fmt.Sprintf("work %s", t.Name()))
}

// newBranch makes a branch of n commits on main, last touched age ago, and
// returns its commit.
func newBranch(t *testing.T, repo, name string, n int, age time.Duration) string {
	t.Helper()
	head := mustGit(t, repo, "rev-parse", "main")
	for i := 0; i < n; i++ {
		head = commitOn(t, repo, head, age)
	}
	gitAt(t, age, repo, "branch", name, head)
	return head
}

func prIndex(prs ...PR) PRIndex {
	idx := PRIndex{all: map[string][]PR{}, ok: true}
	for _, pr := range prs {
		idx.all[pr.HeadRefName] = append(idx.all[pr.HeadRefName], pr)
	}
	return idx
}

func branchItems(t *testing.T, repo string, prs PRIndex, opts Options) map[string]*Item {
	t.Helper()
	items, err := scanBranches(repo, prs, opts, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]*Item{}
	for _, it := range items {
		checkCodeVerdict(t, it.Verdict, it.ReasonCode)
		out[it.Name] = it
	}
	return out
}

// TestBranchVerdicts has every row of the verdict table, on real repositories.
func TestBranchVerdicts(t *testing.T) {
	noGH := func(string) PRIndex { return PRIndex{} }
	pr := func(state string) func(string) PRIndex {
		return func(head string) PRIndex {
			return prIndex(PR{Number: 7, State: state, HeadRefName: "task", HeadRefOid: head})
		}
	}
	none := func(string) PRIndex { return prIndex() }
	cases := []struct {
		name    string
		commits int
		age     time.Duration
		after   int // commits made after the PR's head
		prs     func(head string) PRIndex
		opts    func(*Options)
		verdict Verdict
		code    ReasonCode
	}{
		{"PR merged (squashed), nothing after it", 2, 5 * day, 0, pr("MERGED"), nil, Remove, CodePRMerged},
		{"PR merged today: no wait", 2, time.Hour, 0, pr("MERGED"), nil, Remove, CodePRMerged},
		{"no commits, idle", 0, 5 * day, 0, none, nil, Remove, CodeNoCommitsIdle},
		{"no commits, idle, without GitHub", 0, 5 * day, 0, noGH, nil, Remove, CodeNoCommitsIdle},
		{"PR merged, commits after it", 2, 5 * day, 1, pr("MERGED"), nil, Review, CodeCommitsAfterMerge},
		{"PR closed", 2, 5 * day, 0, pr("CLOSED"), nil, Review, CodePRClosed},
		{"no PR, untouched for 3 months", 2, 91 * day, 0, none, nil, Review, CodeNoPRIdle},
		{"no PR, untouched for the chosen month", 2, 31 * day, 0, none, func(o *Options) { o.BranchIdle = 30 * day }, Review, CodeNoPRIdle},
		{"no PR, never by age", 2, 900 * day, 0, none, func(o *Options) { o.BranchIdle = 0 }, Keep, CodeNoPRRecent},
		{"no PR, younger than the age", 2, 60 * day, 0, none, nil, Keep, CodeNoPRRecent},
		{"unmerged without GitHub, at any age", 2, 2 * day, 0, noGH, nil, Review, CodeMergeUnknown},
		{"unmerged without GitHub, never by age", 2, 2 * day, 0, noGH, func(o *Options) { o.BranchIdle = 0 }, Review, CodeMergeUnknown},
		{"PR open", 2, 200 * day, 0, pr("OPEN"), nil, Keep, CodePROpen},
		{"recently active", 2, time.Hour, 0, none, nil, Keep, CodeBranchActive},
		{"recently active, without GitHub", 2, time.Hour, 0, noGH, nil, Keep, CodeBranchActive},
		{"just started", 0, time.Hour, 0, none, nil, Keep, CodeNoCommitsActive},
		{"a name used again after its PR merged, just started", 0, time.Hour, 0,
			func(string) PRIndex {
				return prIndex(PR{Number: 7, State: "MERGED", HeadRefName: "task", HeadRefOid: strings.Repeat("a", 40)})
			}, nil, Keep, CodeNoCommitsActive},
		{"the merged PR's head is not here", 2, 5 * day, 0,
			func(string) PRIndex {
				return prIndex(PR{Number: 7, State: "MERGED", HeadRefName: "task", HeadRefOid: strings.Repeat("a", 40)})
			}, nil, Review, CodeMergeUnverified},
		{"always keep", 2, 200 * day, 0, pr("MERGED"), func(o *Options) { o.AlwaysKeep = []string{"t*k"} }, Keep, CodeAlwaysKeep},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			repo := newRepo(t)
			gitAt(t, 1000*day, repo, "commit", "-q", "--amend", "--no-edit", "--reset-author")
			mustGit(t, repo, "push", "-q", "--force", "origin", "main")
			head := newBranch(t, repo, "task", c.commits, c.age)
			prs := c.prs(head)
			for i := 0; i < c.after; i++ {
				next := commitOn(t, repo, "refs/heads/task", c.age)
				gitAt(t, c.age, repo, "branch", "-f", "task", next)
			}
			opts := branchOpts
			if c.opts != nil {
				c.opts(&opts)
			}
			items := branchItems(t, repo, prs, opts)
			it := items["task"]
			if it == nil || it.Verdict != c.verdict || it.ReasonCode != c.code {
				t.Fatalf("got %+v, want %s %s", it, c.verdict, c.code)
			}
			if main := items["main"]; main.Verdict != Keep {
				t.Fatalf("main: %s %s", main.Verdict, main.ReasonCode)
			}
		})
	}
}

func TestDefaultAndCheckedOutBranchesAreKept(t *testing.T) {
	repo := newRepo(t)
	newBranch(t, repo, "release/1.0/hotfix", 1, 200*day)
	newBranch(t, repo, "here", 0, 200*day)
	newBranch(t, repo, "there", 0, 200*day)
	mustGit(t, repo, "symbolic-ref", "refs/heads/alias", "refs/heads/there")
	mustGit(t, repo, "checkout", "-q", "here")
	wt := filepath.Join(filepath.Dir(repo), "wt")
	mustGit(t, repo, "worktree", "add", "-q", wt, "there")

	opts := branchOpts
	opts.AlwaysKeep = []string{"release/*"}
	items := branchItems(t, repo, prIndex(), opts)
	for name, code := range map[string]ReasonCode{"main": CodeDefaultBranch, "release/1.0/hotfix": CodeAlwaysKeep, "here": CodeCheckedOut} {
		if it := items[name]; it == nil || it.ReasonCode != code {
			t.Errorf("%s: %+v, want %s", name, it, code)
		}
	}
	if items["there"] != nil {
		t.Error("a branch of a linked worktree is that worktree's item, not one of its own")
	}
	if items["alias"] != nil {
		t.Error("a symbolic ref is no branch of its own")
	}
	opts.All = true
	if it := branchItems(t, repo, prIndex(), opts)["there"]; it == nil || it.ReasonCode != CodeCheckedOut || it.Details.Worktree != wt {
		t.Errorf("with --all: %+v", it)
	}
}

func TestNothingGitCouldNotReadIsRemoved(t *testing.T) {
	old := now.Add(-400 * day)
	merged := &PR{Number: 7, State: "MERGED", HeadRefOid: "aaa"}
	for _, f := range []BranchFacts{
		{Base: "origin/main", AheadUnknown: true},
		{Base: "origin/main", AheadUnknown: true, PR: merged},
		{Base: "origin/main", StateUnknown: true},
		{Base: "origin/main", StateUnknown: true, PR: merged},
		{AheadUnknown: true},
	} {
		f.Head, f.LastActive, f.PRsRead = "aaa", old, true
		if v, code, _ := decideBranch(f, now, day, DefaultBranchIdle); v != Review || code != CodeGitUnreadable {
			t.Errorf("%+v: %s %s", f, v, code)
		}
	}
	// No default branch at all.
	repo := newRepo(t)
	newBranch(t, repo, "task", 1, 400*day)
	mustGit(t, repo, "branch", "-m", "main", "trunk")
	mustGit(t, repo, "update-ref", "-d", "refs/remotes/origin/main")
	if it := branchItems(t, repo, prIndex(), branchOpts)["task"]; it.ReasonCode != CodeGitUnreadable || it.Details.CommitsAhead != nil {
		t.Errorf("no default branch: %+v", it)
	}
}

func TestAForksPRWithTheSameNameIsNotTheBranchs(t *testing.T) {
	repo := newRepo(t)
	head := newBranch(t, repo, "fix", 1, 100*day)
	stranger := PR{Number: 9, HeadRefName: "fix", HeadRefOid: strings.Repeat("b", 40), IsCrossRepository: true}
	for _, state := range []string{"OPEN", "MERGED", "CLOSED"} {
		stranger.State = state
		if it := branchItems(t, repo, prIndex(stranger), branchOpts)["fix"]; it.ReasonCode != CodeNoPRIdle || it.Details.PR != nil {
			t.Errorf("a stranger's %s PR: %s, pr %+v", state, it.ReasonCode, it.Details.PR)
		}
		own := PR{Number: 5, State: "MERGED", HeadRefName: "fix", HeadRefOid: head}
		if it := branchItems(t, repo, prIndex(stranger, own), branchOpts)["fix"]; it.ReasonCode != CodePRMerged || it.Details.PR.Number != 5 {
			t.Errorf("a stranger's newer %s PR hides the branch's own: %s", state, it.ReasonCode)
		}
	}
	// The user's own PR, sent from their fork, holds the branch's commit.
	mine := PR{Number: 6, State: "MERGED", HeadRefName: "fix", HeadRefOid: head, IsCrossRepository: true}
	if it := branchItems(t, repo, prIndex(mine), branchOpts)["fix"]; it.ReasonCode != CodePRMerged {
		t.Errorf("own fork: %s", it.ReasonCode)
	}
}

func TestBranchDetails(t *testing.T) {
	repo := newRepo(t)
	first := newBranch(t, repo, "task", 1, 100*day)
	mustGit(t, repo, "push", "-q", "origin", "task")
	second := commitOn(t, repo, first, 100*day)
	gitAt(t, 100*day, repo, "branch", "-f", "task", second)
	it := branchItems(t, repo, prIndex(), branchOpts)["task"]
	d := it.Details
	if d.Repo != repo || d.Branch != "task" || d.Head != second || *d.CommitsAhead != 2 || *d.OnlyLocal != 1 || !*d.OnRemote || d.PR != nil {
		t.Fatalf("details %+v", d)
	}
	if age := time.Since(*d.HeadDate); age < 99*day || age > 101*day {
		t.Fatalf("head date %s", d.HeadDate)
	}
	// Gone from GitHub, but its PR there still holds the first commit.
	mustGit(t, repo, "push", "-q", "origin", "--delete", "task")
	d = branchItems(t, repo, prIndex(PR{Number: 3, State: "CLOSED", HeadRefName: "task", HeadRefOid: first}), branchOpts)["task"].Details
	if *d.OnlyLocal != 1 || *d.OnRemote {
		t.Fatalf("details %+v", d)
	}
	if it.Path != repo || it.Bytes != 0 {
		t.Fatalf("item %+v", it)
	}
	Measure([]*Item{it}, nil)
	if it.Bytes != 0 || TotalBytes([]*Item{it}) != 0 {
		t.Fatalf("a branch was measured: %d bytes", it.Bytes)
	}
}

func TestMatchKeep(t *testing.T) {
	for branch, want := range map[string]string{"main": "main", "maintenance": "", "release/1.0": "release/*", "release/1/x": "release/*",
		"release": "", "my-release/1": "", "develop": "develop", "a.b": ""} {
		if got := matchKeep(keepRules([]string{"main", "", "develop", "release/*", "a?c"}), branch); got != want {
			t.Errorf("%s: %q, want %q", branch, got, want)
		}
	}
}

func TestSelectNeverTakesABranchWithoutItsID(t *testing.T) {
	rm, rv := removable("rm", Remove), removable("rv", Review)
	for _, it := range []*Item{rm, rv} {
		it.Category, it.head = CatBranch, "abcdef1234567890"
	}
	held := &Item{ID: "held", Name: "held", Category: CatBranch, Verdict: Keep, ReasonCode: CodeCheckedOut, Details: Details{Worktree: "/w"}, head: "abcdef1234567890"}
	active := &Item{ID: "act", Name: "act", Category: CatBranch, Verdict: Keep, ReasonCode: CodeBranchActive, head: "1234567abcdef"}
	folder := removable("wt", Remove)
	items := []*Item{rm, rv, held, active, folder}
	if targets, _ := Select(items, nil, true); len(targets) != 1 || targets[0] != folder {
		t.Fatalf("a clean without ids takes %v", names(targets))
	}
	targets, skipped := Select(items, named(t, "rm@ABCDEF1", "rv@1234567", "held@abcdef1", "act@fffffff", "act", "wt@abcdef1"), false)
	if len(targets) != 1 || targets[0] != rm {
		t.Fatalf("targets %v", names(targets))
	}
	want := []ReasonCode{CodeNewCommit, CodeCheckedOut, CodeNewCommit, CodeNotRemovable}
	if len(skipped) != len(want) {
		t.Fatalf("skipped %+v", skipped)
	}
	for i, s := range skipped {
		if s.ReasonCode != want[i] {
			t.Errorf("skip %d: %+v, want %s", i, s, want[i])
		}
	}
	if skipped[0].Head != "abcdef1234567890" || skipped[1].Worktree != "/w" {
		t.Errorf("skips lack their facts: %+v", skipped)
	}
}

// refsOf lists the repository's refs under prefix.
func refsOf(t *testing.T, repo, prefix string) string {
	t.Helper()
	return mustGit(t, repo, "for-each-ref", "--format=%(refname) %(objectname)", prefix)
}

func skipOf(t *testing.T, err error) Skip {
	t.Helper()
	var skip *SkipError
	if !errors.As(err, &skip) {
		t.Fatalf("err %v, want a skip", err)
	}
	return skip.Skip
}

func TestABranchThatChangedSinceTheScanIsSkipped(t *testing.T) {
	repo := newRepo(t)
	head := newBranch(t, repo, "task", 1, 100*day)
	next := commitOn(t, repo, head, time.Minute)
	wt := filepath.Join(filepath.Dir(repo), "wt")
	move := func() { mustGit(t, repo, "branch", "-f", "task", next) }
	checkout := func() { mustGit(t, repo, "worktree", "add", "-q", wt, "task") }
	reset := func() {
		if _, err := os.Stat(wt); err == nil {
			mustGit(t, repo, "worktree", "remove", "--force", wt)
		}
		mustGit(t, repo, "branch", "-f", "task", head)
	}
	t.Cleanup(func() { beforeRefDelete = func() {} })
	for _, c := range []struct {
		name         string
		before, race func()
		code         ReasonCode
		at           string
	}{
		{"new commit", move, nil, CodeNewCommit, next},
		{"new commit during the deletion", nil, move, CodeNewCommit, next},
		{"checked out", checkout, nil, CodeCheckedOut, head},
		{"checked out during the deletion", nil, checkout, CodeCheckedOut, head},
	} {
		t.Run(c.name, func(t *testing.T) {
			defer reset()
			it := branchItems(t, repo, prIndex(), branchOpts)["task"]
			if c.before != nil {
				c.before()
			}
			beforeRefDelete = func() {}
			if c.race != nil {
				beforeRefDelete = c.race
			}
			s := skipOf(t, it.Delete())
			if s.ReasonCode != c.code || (c.code == CodeNewCommit && (s.Head != next || s.HeadDate == nil)) || (c.code == CodeCheckedOut && s.Worktree != wt) {
				t.Errorf("skip %+v", s)
			}
			if got := mustGit(t, repo, "rev-parse", "refs/heads/task"); got != c.at {
				t.Errorf("the branch is at %s, want %s", got, c.at)
			}
			if refs := refsOf(t, repo, SavedBranches); refs != "" || it.BackupRef != "" {
				t.Errorf("a skipped branch left a saved copy: %q %q", refs, it.BackupRef)
			}
		})
	}
}

func TestABranchBeingRebasedIsCheckedOut(t *testing.T) {
	repo := newRepo(t)
	mustGit(t, repo, "checkout", "-q", "-b", "task")
	writeFile(t, filepath.Join(repo, "a.txt"), "task")
	mustGit(t, repo, "commit", "-q", "-am", "task")
	mustGit(t, repo, "checkout", "-q", "main")
	writeFile(t, filepath.Join(repo, "a.txt"), "main")
	mustGit(t, repo, "commit", "-q", "-am", "main")
	if _, err := gitx.Git(repo, "rebase", "main", "task"); err == nil {
		t.Fatal("the rebase was meant to stop on a conflict")
	}
	if it := branchItems(t, repo, prIndex(), branchOpts)["task"]; it.ReasonCode != CodeCheckedOut || it.Details.Worktree != repo {
		t.Fatalf("got %+v", it)
	}
}

// deletedBranch deletes a branch as clean would and returns its record.
func deletedBranch(t *testing.T, repo, name string, prs PRIndex) HistoryRecord {
	t.Helper()
	it := branchItems(t, repo, prs, branchOpts)[name]
	if err := it.Delete(); err != nil {
		t.Fatal(err)
	}
	if err := AppendHistory(it, time.Now()); err != nil {
		t.Fatal(err)
	}
	return history(t)[0]
}

func history(t *testing.T) []HistoryRecord {
	t.Helper()
	recs, err := ReadHistory()
	if err != nil {
		t.Fatal(err)
	}
	MarkRestorable(recs)
	return recs
}

func TestDeleteAndRestoreABranch(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo := newRepo(t)
	head := newBranch(t, repo, "feature/task", 2, 5*day)
	mustGit(t, repo, "push", "-q", "origin", "feature/task")
	prs := prIndex(PR{Number: 7, State: "MERGED", HeadRefName: "feature/task", HeadRefOid: head})
	rec := deletedBranch(t, repo, "feature/task", prs)
	if branchExists(repo, "feature/task") {
		t.Fatal("still there")
	}
	if mustGit(t, repo, "ls-remote", "origin", "refs/heads/feature/task") == "" {
		t.Fatal("the branch on the remote is never touched")
	}
	if rec.Repo != repo || rec.Branch != "feature/task" || rec.Head != head || rec.ReasonCode != CodePRMerged ||
		rec.Details == nil || rec.Details.PR.Number != 7 || *rec.Details.OnlyLocal != 0 || !*rec.Restorable {
		t.Fatalf("record %+v", rec)
	}
	if got := refsOf(t, repo, "refs/mobclean"); got != rec.BackupRef+" "+head {
		t.Fatalf("saved %q, want %s at %s", got, rec.BackupRef, head)
	}

	found, err := FindRestorable(history(t), rec.ID)
	if err != nil {
		t.Fatal(err)
	}
	out, err := RestoreBranch(found, RestoreOptions{}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if out.Branch != "feature/task" || out.Head != head || out.ID != rec.ID || out.Category != CatBranch {
		t.Fatalf("restored %+v", out)
	}
	if at := mustGit(t, repo, "rev-parse", "refs/heads/feature/task"); at != head {
		t.Fatalf("at %s, want %s", at, head)
	}
	if on := mustGit(t, repo, "symbolic-ref", "HEAD"); on != "refs/heads/main" {
		t.Fatalf("restoring checked out %s", on)
	}

	// Later scans keep it, only its id deletes it again, and from then on a
	// new branch of that name is judged afresh.
	items := branchItems(t, repo, prs, branchOpts)
	it := items["feature/task"]
	keepRecreated([]*Item{it}, history(t))
	if it.Verdict != Keep || it.ReasonCode != CodeRestored {
		t.Fatalf("after a restore: %s %s", it.Verdict, it.ReasonCode)
	}
	if targets, _ := Select([]*Item{it}, named(t, it.ID+"@"+head), false); len(targets) != 1 {
		t.Fatal("its own id must still delete a restored branch")
	}
	deletedBranch(t, repo, "feature/task", prs)
	mustGit(t, repo, "branch", "feature/task", head)
	it = branchItems(t, repo, prs, branchOpts)["feature/task"]
	keepRecreated([]*Item{it}, history(t))
	if it.ReasonCode != CodePRMerged {
		t.Fatalf("an old restore still counts: %s", it.ReasonCode)
	}
}

func TestRestoredBranchWithNewWorkIsActive(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo := newRepo(t)
	head := newBranch(t, repo, "task", 1, 100*day)
	rec := deletedBranch(t, repo, "task", prIndex())
	if _, err := RestoreBranch(rec, RestoreOptions{}, time.Now()); err != nil {
		t.Fatal(err)
	}
	mark := func() *Item {
		it := branchItems(t, repo, prIndex(), branchOpts)["task"]
		keepRecreated([]*Item{it}, history(t))
		return it
	}
	if it := mark(); it.ReasonCode != CodeRestored {
		t.Fatalf("just restored: %s", it.ReasonCode)
	}
	gitAt(t, 5*day, repo, "branch", "-f", "task", commitOn(t, repo, head, 5*day))
	old := branchItems(t, repo, PRIndex{}, Options{})["task"]
	keepRecreated([]*Item{old}, history(t))
	if old.ReasonCode != CodeMergeUnknown {
		t.Fatalf("with a new commit, no longer active: %s", old.ReasonCode)
	}
	mustGit(t, repo, "branch", "-f", "task", commitOn(t, repo, head, 0))
	if it := mark(); it.ReasonCode != CodeBranchActive || it.recreated {
		t.Fatalf("with a new commit: %s", it.ReasonCode)
	}
}

func TestRestoreWhenTheNameIsInUse(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo := newRepo(t)
	head := newBranch(t, repo, "task", 1, 100*day)
	rec := deletedBranch(t, repo, "task", prIndex())
	other := mustGit(t, repo, "rev-parse", "main")
	mustGit(t, repo, "branch", "task", "main")
	_, err := RestoreBranch(rec, RestoreOptions{}, time.Now())
	var refused *RestoreError
	if !errors.As(err, &refused) || refused.Code != RestoreBranchExists || refused.Existing.Branch != "task" ||
		refused.Existing.Head != other || refused.Existing.HeadDate == nil {
		t.Fatalf("err %v, %+v", err, refused)
	}
	if at := mustGit(t, repo, "rev-parse", "refs/heads/task"); at != other {
		t.Fatal("a refused restore moved the branch that has the name")
	}
	out, err := RestoreBranch(rec, RestoreOptions{Branch: "task-2"}, time.Now())
	if err != nil || out.Head != head || out.ID != branchID(repo, "task-2") {
		t.Fatalf("under another name: %+v %v", out, err)
	}
	for _, bad := range []string{"-x", "a..b", "a b"} {
		if _, err := RestoreBranch(rec, RestoreOptions{Branch: bad}, time.Now()); err == nil {
			t.Errorf("%q was accepted", bad)
		}
	}
}

func TestSavedCopiesNeverCollide(t *testing.T) {
	repo := newRepo(t)
	at := time.Now()
	seen := map[string]bool{}
	for _, name := range []string{"fix/a", "fix-a", "FIX_a", "fix-a", "fix-a", "çã", "日本", strings.Repeat("x", 200)} {
		ref, err := saveBranch(repo, name, mustGit(t, repo, "rev-parse", "main"), at)
		if err != nil || seen[ref] {
			t.Fatalf("%s: %s, %v", name, ref, err)
		}
		seen[ref] = true
	}
}

func TestDeletedCopiesAreNotOffered(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo := newRepo(t)
	first := newBranch(t, repo, "task", 1, 100*day)
	older := deletedBranch(t, repo, "task", prIndex())
	newBranch(t, repo, "task", 2, 100*day)
	newer := deletedBranch(t, repo, "task", prIndex())
	newBranch(t, repo, "other", 1, 100*day)
	deletedBranch(t, repo, "other", prIndex())
	if older.ID != newer.ID || older.BackupRef == newer.BackupRef {
		t.Fatalf("one branch, two copies: %+v %+v", older, newer)
	}
	if n := len(FindSavedCopies(history(t), newer.ID)); n != 2 {
		t.Fatalf("its id names %d copies, want 2", n)
	}

	// An older deletion is reached by its ref, or by the id once the newer is gone.
	if r, _ := FindRestorable(history(t), older.BackupRef); r.Head != first {
		t.Fatalf("by ref: %+v", r)
	}
	if err := DeleteSavedCopy(newer); err != nil {
		t.Fatal(err)
	}
	if r, _ := FindRestorable(history(t), newer.ID); r.Head != first {
		t.Fatalf("by id: %+v", r)
	}
	if err := DeleteSavedCopy(older); err != nil {
		t.Fatal(err)
	}
	recs := history(t)
	for _, r := range recs {
		if want := r.Branch == "other"; *r.Restorable != want {
			t.Errorf("%s restorable %v, want %v", r.Branch, *r.Restorable, want)
		}
	}
	rec, err := FindRestorable(recs, "task")
	if err != nil {
		t.Fatal(err)
	}
	_, err = RestoreBranch(rec, RestoreOptions{}, time.Now())
	var refused *RestoreError
	if !errors.As(err, &refused) || refused.Code != RestoreSavedCopyGone {
		t.Fatalf("err %v", err)
	}
	if len(AllSavedCopies(recs)) != 1 {
		t.Fatalf("copies left: %+v", AllSavedCopies(recs))
	}

	// A repository that is gone offers nothing either, and breaks nothing.
	if err := os.RemoveAll(repo); err != nil {
		t.Fatal(err)
	}
	if n := len(AllSavedCopies(history(t))); n != 0 {
		t.Fatalf("%d copies in a repository that is gone", n)
	}
}

func TestDeleteSavedCopyOnlyTouchesSavedBranches(t *testing.T) {
	repo := newRepo(t)
	head := mustGit(t, repo, "rev-parse", "main")
	for _, ref := range []string{"refs/heads/main", "refs/mobclean/work-20261219-100000"} {
		mustGit(t, repo, "update-ref", ref, head)
		if err := DeleteSavedCopy(HistoryRecord{Category: CatBranch, Repo: repo, Branch: "main", Head: head, BackupRef: ref}); err == nil || !commitExists(repo, ref) {
			t.Errorf("%s was deleted (%v)", ref, err)
		}
	}
}

func TestABranchGoneSinceTheScanIsNotFoundAmongItsChildren(t *testing.T) {
	repo := newRepo(t)
	head := newBranch(t, repo, "feature", 1, 100*day)
	it := branchItems(t, repo, prIndex(), branchOpts)["feature"]
	mustGit(t, repo, "branch", "-D", "feature")
	mustGit(t, repo, "branch", "feature/a", head)
	mustGit(t, repo, "branch", "feature/b", head)
	if s := skipOf(t, it.Delete()); s.ReasonCode != CodeNotFound {
		t.Fatalf("skip %+v", s)
	}
}

func TestABranchsUpstreamGoesAndComesBackWithIt(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo := newRepo(t)
	newBranch(t, repo, "fix.a", 1, 100*day)
	newBranch(t, repo, "fix.a.b", 1, 100*day)
	mustGit(t, repo, "push", "-q", "-u", "origin", "fix.a", "fix.a.b")
	rec := deletedBranch(t, repo, "fix.a", prIndex())
	if got := branchConfig(repo, "fix.a"); got != nil {
		t.Fatalf("left behind: %v", got)
	}
	if len(branchConfig(repo, "fix.a.b")) == 0 {
		t.Fatal("another branch lost its upstream")
	}
	if _, err := RestoreBranch(rec, RestoreOptions{Branch: "other"}, time.Now()); err != nil || branchConfig(repo, "other") != nil {
		t.Fatalf("under another name: %v, %v", branchConfig(repo, "other"), err)
	}
	if _, err := RestoreBranch(rec, RestoreOptions{}, time.Now()); err != nil {
		t.Fatal(err)
	}
	if up := mustGit(t, repo, "rev-parse", "--abbrev-ref", "fix.a@{upstream}"); up != "origin/fix.a" {
		t.Fatalf("upstream %s", up)
	}
}

func TestAnUnreadableRepositoryIsNotALostCopy(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo := newRepo(t)
	newBranch(t, repo, "task", 1, 100*day)
	rec := deletedBranch(t, repo, "task", prIndex())
	away := repo + "-away"
	if err := os.Rename(repo, away); err != nil {
		t.Fatal(err)
	}
	if r := history(t)[0]; r.Restorable != nil {
		t.Fatalf("restorable %v while unknown", *r.Restorable)
	}
	var refused *RestoreError
	if _, err := RestoreBranch(rec, RestoreOptions{}, time.Now()); err == nil || errors.As(err, &refused) {
		t.Fatalf("err %v", err)
	}
	copies := FindSavedCopies(history(t), rec.ID)
	if len(copies) != 1 || DeleteSavedCopy(copies[0]) == nil {
		t.Fatalf("copies %+v: deleting one must fail, saying why", copies)
	}
	if err := os.Rename(away, repo); err != nil {
		t.Fatal(err)
	}
	if r := history(t)[0]; !*r.Restorable {
		t.Fatal("back again, it is restorable")
	}
}

func TestAnAmbiguousNameIsNotReplacedByALostBranch(t *testing.T) {
	no := false
	recs := []HistoryRecord{
		{Event: EventRemoved, ID: "c", Category: CatBranch, Name: "x", Repo: "/r", Restorable: &no},
		{Event: EventRemoved, ID: "a", Category: CatWorktree, Name: "x", Path: "/1/x"},
		{Event: EventRemoved, ID: "b", Category: CatWorktree, Name: "x", Path: "/2/x"},
	}
	if r, err := FindRestorable(recs, "x"); err == nil || !strings.Contains(err.Error(), "more than one") {
		t.Fatalf("got %+v, %v", r, err)
	}
}
