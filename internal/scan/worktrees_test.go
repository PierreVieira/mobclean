package scan

import (
	"github.com/PierreVieira/mobclean/internal/gitx"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func mustGit(t *testing.T, dir string, args ...string) string {
	t.Helper()
	out, err := gitx.Git(dir, args...)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// newRepo makes a clone of a bare remote with one pushed commit on main.
func newRepo(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	root, _ = filepath.EvalSymlinks(root)
	remote := filepath.Join(root, "remote.git")
	repo := filepath.Join(root, "repo")
	mustGit(t, root, "init", "-q", "--bare", "-b", "main", remote)
	mustGit(t, root, "clone", "-q", remote, repo)
	for _, kv := range [][2]string{{"user.name", "t"}, {"user.email", "t@t"}, {"commit.gpgsign", "false"}} {
		mustGit(t, repo, "config", kv[0], kv[1])
	}
	writeFile(t, filepath.Join(repo, "a.txt"), "a")
	mustGit(t, repo, "add", ".")
	mustGit(t, repo, "commit", "-q", "-m", "init")
	mustGit(t, repo, "push", "-q", "origin", "main")
	return repo
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func itemAt(t *testing.T, items []*Item, path string) *Item {
	t.Helper()
	for _, it := range items {
		if it.Path == path {
			return it
		}
	}
	t.Fatalf("no item for %s", path)
	return nil
}

func TestWorktreeWithNothingNewIsRemovedWithItsBranch(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "done")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/done", wt)

	items, _ := scanWorktrees(repo, PRIndex{}, ProcessIndex{}, Options{})
	it := itemAt(t, items, wt)
	if it.Verdict != Remove {
		t.Fatalf("verdict %s (%s), want REMOVE", it.Verdict, it.Reason)
	}
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(wt); !os.IsNotExist(err) {
		t.Fatal("worktree folder still there")
	}
	if out := mustGit(t, repo, "branch", "--list", "feature/done"); out != "" {
		t.Fatalf("branch not deleted: %q", out)
	}
}

func TestSquashMergedDirtyWorktreeIsBackedUpBeforeRemoval(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "squashed")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/squashed", wt)
	writeFile(t, filepath.Join(wt, "b.txt"), "b")
	mustGit(t, wt, "add", ".")
	mustGit(t, wt, "commit", "-q", "-m", "work")
	head := mustGit(t, wt, "rev-parse", "HEAD")
	writeFile(t, filepath.Join(wt, "notes.txt"), "not committed")

	prs := PRIndex{all: map[string][]PR{"feature/squashed": {{Number: 5, State: "MERGED", HeadRefOid: head}}}}
	items, _ := scanWorktrees(repo, prs, ProcessIndex{}, Options{})
	it := itemAt(t, items, wt)
	if it.Verdict != Review || !strings.Contains(it.Reason, "uncommitted") {
		t.Fatalf("verdict %s (%s), want REVIEW for uncommitted work", it.Verdict, it.Reason)
	}
	d := it.Details
	if d.PR == nil || d.PR.Number != 5 || d.Branch != "feature/squashed" || *d.CommitsAhead != 1 ||
		*d.Uncommitted != 1 || *d.CommitsAfterMerge != 0 || d.LastActive == nil {
		t.Fatalf("details %+v", d)
	}
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	refs := mustGit(t, repo, "for-each-ref", "--format=%(refname)", "refs/mobclean/")
	if refs == "" {
		t.Fatal("no backup ref")
	}
	if it.BackupRef != refs {
		t.Fatalf("item reports backup ref %q, want %q (clean --json prints it)", it.BackupRef, refs)
	}
	if got := mustGit(t, repo, "show", refs+":notes.txt"); got != "not committed" {
		t.Fatalf("backup holds %q", got)
	}
	// A REVIEW removal keeps the branch: its commits live there.
	if out := mustGit(t, repo, "branch", "--list", "feature/squashed"); out == "" {
		t.Fatal("branch of a REVIEW worktree was deleted")
	}
}

func TestLeftoverFolders(t *testing.T) {
	repo := newRepo(t)
	empty := filepath.Join(repo, ".claude", "worktrees", "empty", "build-logic")
	full := filepath.Join(repo, ".claude", "worktrees", "full")
	for _, d := range []string{empty, full} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	writeFile(t, filepath.Join(full, "x"), "x")

	items := scanLeftovers(repo, []string{".claude/worktrees"})
	if v := itemAt(t, items, filepath.Dir(empty)).Verdict; v != Remove {
		t.Errorf("empty shell: %s, want REMOVE", v)
	}
	if v := itemAt(t, items, full).Verdict; v != Review {
		t.Errorf("folder with files: %s, want REVIEW", v)
	}
}

// idleWorktree makes a worktree with nothing beyond main, old enough to be judged safe.
func idleWorktree(t *testing.T, repo, name string) (string, *Item) {
	t.Helper()
	wt := filepath.Join(repo, ".claude", "worktrees", name)
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/"+name, wt)
	items, _ := scanWorktrees(repo, PRIndex{}, ProcessIndex{}, Options{})
	it := itemAt(t, items, wt)
	if it.Verdict != Remove {
		t.Fatalf("verdict %s (%s), want REMOVE", it.Verdict, it.Reason)
	}
	return wt, it
}

func TestWorktreeChangedAfterTheScanIsNotRemoved(t *testing.T) {
	t.Run("uncommitted work", func(t *testing.T) {
		repo := newRepo(t)
		wt, it := idleWorktree(t, repo, "edited")
		writeFile(t, filepath.Join(wt, "wip.txt"), "written while the confirmation waited")
		err := it.remove()
		if err == nil || !strings.Contains(err.Error(), "since the scan") {
			t.Fatalf("remove: %v, want a refusal", err)
		}
		if got, _ := os.ReadFile(filepath.Join(wt, "wip.txt")); string(got) == "" {
			t.Fatal("the work written after the scan is gone")
		}
		if out := mustGit(t, repo, "branch", "--list", "feature/edited"); out == "" {
			t.Fatal("its branch was deleted")
		}
	})
	t.Run("a new commit", func(t *testing.T) {
		repo := newRepo(t)
		wt, it := idleWorktree(t, repo, "committed")
		writeFile(t, filepath.Join(wt, "b.txt"), "b")
		mustGit(t, wt, "add", ".")
		mustGit(t, wt, "commit", "-q", "-m", "after the scan")
		if err := it.remove(); err == nil || !strings.Contains(err.Error(), "new commit") {
			t.Fatalf("remove: %v, want a refusal", err)
		}
		if _, err := os.Stat(wt); err != nil {
			t.Fatal("the worktree is gone")
		}
		if out := mustGit(t, repo, "branch", "--list", "feature/committed"); out == "" {
			t.Fatal("its branch, with the new commit, was deleted")
		}
	})
	t.Run("locked", func(t *testing.T) {
		repo := newRepo(t)
		wt, it := idleWorktree(t, repo, "locked")
		mustGit(t, repo, "worktree", "lock", wt)
		if err := it.remove(); err == nil {
			t.Fatal("a worktree locked after the scan was removed")
		}
		if _, err := os.Stat(wt); err != nil {
			t.Fatal("the worktree is gone")
		}
	})
}

// Work added to a REVIEW worktree after the scan is saved with the rest: naming it
// was the decision, and the backup is made from what is there when it goes.
func TestReviewWorktreeIsBackedUpAsItIsWhenItGoes(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "review")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/review", wt)
	writeFile(t, filepath.Join(wt, "first.txt"), "seen by the scan")
	items, _ := scanWorktrees(repo, PRIndex{}, ProcessIndex{}, Options{})
	it := itemAt(t, items, wt)
	if it.Verdict != Review {
		t.Fatalf("verdict %s, want REVIEW", it.Verdict)
	}
	writeFile(t, filepath.Join(wt, "second.txt"), "written after the scan")
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	if got := mustGit(t, repo, "show", it.BackupRef+":second.txt"); got != "written after the scan" {
		t.Fatalf("backup holds %q", got)
	}
}

func TestSmallIgnoredFilesAreSavedAndRestored(t *testing.T) {
	repo := newRepo(t)
	writeFile(t, filepath.Join(repo, ".gitignore"), ".env\nlocal.properties\nbuild/\n*.bin\n")
	if err := os.MkdirAll(filepath.Join(repo, "app"), 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(repo, "app", "build.gradle"), "")
	mustGit(t, repo, "add", ".")
	mustGit(t, repo, "commit", "-q", "-m", "ignore")
	mustGit(t, repo, "push", "-q", "origin", "main")
	wt, it := idleWorktree(t, repo, "secrets")
	writeFile(t, filepath.Join(wt, ".env"), "TOKEN=1")
	if err := os.MkdirAll(filepath.Join(wt, "app", "build"), 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(wt, "app", "local.properties"), "sdk.dir=/x")
	writeFile(t, filepath.Join(wt, "app", "build", "out.o"), "rebuilt")
	writeFile(t, filepath.Join(wt, "big.bin"), strings.Repeat("x", maxIgnoredBackup+1))

	// Ignored files are not uncommitted work: the worktree is still safe to remove.
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	if it.BackupRef == "" {
		t.Fatal("no backup of the ignored files")
	}
	saved := mustGit(t, repo, "ls-tree", "-r", "--name-only", it.BackupRef)
	for _, want := range []string{".env", "app/local.properties"} {
		if !strings.Contains(saved, want) {
			t.Errorf("backup lacks %s: %s", want, saved)
		}
	}
	for _, not := range []string{"out.o", "big.bin"} {
		if strings.Contains(saved, not) {
			t.Errorf("backup holds %s, which fills the disk again", not)
		}
	}

	// And they come back where they were, still ignored.
	mustGit(t, repo, "branch", "feature/secrets", "main")
	mustGit(t, repo, "worktree", "add", "-q", wt, "feature/secrets")
	if err := applyBackup(wt, it.BackupRef); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(filepath.Join(wt, ".env")); string(got) != "TOKEN=1" {
		t.Fatalf(".env restored as %q", got)
	}
	if out := mustGit(t, wt, "status", "--porcelain"); out != "" {
		t.Fatalf("restored ignored files show as changes: %s", out)
	}
}

func TestWorktreeWithNothingToSaveLeavesNoBackup(t *testing.T) {
	repo := newRepo(t)
	_, it := idleWorktree(t, repo, "plain")
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	if it.BackupRef != "" || mustGit(t, repo, "for-each-ref", "refs/mobclean/") != "" {
		t.Fatalf("backup %q made of nothing", it.BackupRef)
	}
}

// A worktree on develop is a second checkout of a branch that lives on: the merged
// PR that took develop into main says nothing about it, and develop is never deleted.
func TestWorktreeOnALongLivedBranchIsNotItsMergedPR(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "dev")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "develop", wt)
	writeFile(t, filepath.Join(wt, "b.txt"), "b")
	mustGit(t, wt, "add", ".")
	mustGit(t, wt, "commit", "-q", "-m", "work on develop")
	mustGit(t, wt, "push", "-q", "-u", "origin", "develop")
	old := mustGit(t, repo, "rev-parse", "main")
	prs := PRIndex{ok: true, all: map[string][]PR{"develop": {{Number: 9, State: "MERGED", HeadRefOid: old}}}}
	items, _ := scanWorktrees(repo, prs, ProcessIndex{}, Options{AlwaysKeep: DefaultAlwaysKeep})
	it := itemAt(t, items, wt)
	if it.Verdict == Remove || it.Details.PR != nil {
		t.Fatalf("verdict %s (%s), PR %+v: want it left for review, with no PR", it.Verdict, it.Reason, it.Details.PR)
	}
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	if out := mustGit(t, repo, "branch", "--list", "develop"); out == "" {
		t.Fatal("develop was deleted")
	}
}

// Even with nothing beyond main, where the worktree itself can go.
func TestRemovingAWorktreeKeepsItsLongLivedBranch(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "rel")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "release/1.0", wt)
	items, _ := scanWorktrees(repo, PRIndex{}, ProcessIndex{}, Options{AlwaysKeep: DefaultAlwaysKeep})
	it := itemAt(t, items, wt)
	if it.Verdict != Remove {
		t.Fatalf("verdict %s, want REMOVE", it.Verdict)
	}
	if err := it.remove(); err != nil {
		t.Fatal(err)
	}
	if out := mustGit(t, repo, "branch", "--list", "release/1.0"); out == "" {
		t.Fatal("release/1.0 was deleted")
	}
}

// A branch name used again for new, pushed work is not the PR that merged under it.
func TestWorktreeWithWorkBeyondItsMergedPRIsNotRemoved(t *testing.T) {
	repo := newRepo(t)
	merged := mustGit(t, repo, "rev-parse", "main")
	wt := filepath.Join(repo, ".claude", "worktrees", "again")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/again", wt)
	writeFile(t, filepath.Join(wt, "b.txt"), "b")
	mustGit(t, wt, "add", ".")
	mustGit(t, wt, "commit", "-q", "-m", "new work under an old name")
	mustGit(t, wt, "push", "-q", "-u", "origin", "feature/again")
	prs := PRIndex{ok: true, all: map[string][]PR{"feature/again": {{Number: 3, State: "MERGED", HeadRefOid: merged}}}}
	items, _ := scanWorktrees(repo, prs, ProcessIndex{}, Options{})
	if it := itemAt(t, items, wt); it.Verdict != Review || it.ReasonCode != CodePushedNoPR {
		t.Fatalf("got %s %s (%s), want REVIEW pushed_no_pr", it.Verdict, it.ReasonCode, it.Reason)
	}
}

// An open PR of the branch wins over a newer merged one from a fork that shares its name.
func TestWorktreePrefersItsOpenPROverAForksMergedOne(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "mine")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "fix/typo", wt)
	writeFile(t, filepath.Join(wt, "b.txt"), "b")
	mustGit(t, wt, "add", ".")
	mustGit(t, wt, "commit", "-q", "-m", "mine")
	mustGit(t, wt, "push", "-q", "-u", "origin", "fix/typo")
	head := mustGit(t, wt, "rev-parse", "HEAD")
	prs := PRIndex{ok: true, all: map[string][]PR{"fix/typo": {
		{Number: 45, State: "MERGED", HeadRefOid: "0123456789012345678901234567890123456789", IsCrossRepository: true},
		{Number: 40, State: "OPEN", HeadRefOid: head},
	}}}
	items, _ := scanWorktrees(repo, prs, ProcessIndex{}, Options{})
	if it := itemAt(t, items, wt); it.Verdict != Keep || it.ReasonCode != CodePROpen {
		t.Fatalf("got %s %s (%s), want KEEP pr_open", it.Verdict, it.ReasonCode, it.Reason)
	}
}

// git's short status starts an unstaged change with a space, which a trim would eat:
// a one-letter file must still count.
func TestAnUnstagedChangeToAOneLetterFileIsSeen(t *testing.T) {
	repo := newRepo(t)
	writeFile(t, filepath.Join(repo, "a"), "tracked")
	mustGit(t, repo, "add", ".")
	mustGit(t, repo, "commit", "-q", "-m", "one letter")
	mustGit(t, repo, "push", "-q", "origin", "main")
	wt, it := idleWorktree(t, repo, "letter")
	writeFile(t, filepath.Join(wt, "a"), "edited after the scan")
	if dirty, _, err := worktreeChanges(wt); err != nil || !dirty {
		t.Fatalf("dirty %v, err %v: want the edit seen", dirty, err)
	}
	if err := it.remove(); err == nil {
		t.Fatal("removed with an edit made after the scan")
	}
	// A renamed file, and the name it had, are one change.
	mustGit(t, wt, "checkout", "-q", "--", "a")
	mustGit(t, wt, "mv", "a", "b")
	if dirty, ignored, err := worktreeChanges(wt); err != nil || !dirty || len(ignored) != 0 {
		t.Fatalf("rename: dirty %v, ignored %v, err %v", dirty, ignored, err)
	}
}

// The PR's last commit is not in this repository (merged from another clone): with
// commits of its own, the worktree can't be told to be that PR.
func TestWorktreeWhoseMergedPRIsNotHereIsNotRemoved(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "elsewhere")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/elsewhere", wt)
	writeFile(t, filepath.Join(wt, "b.txt"), "b")
	mustGit(t, wt, "add", ".")
	mustGit(t, wt, "commit", "-q", "-m", "pushed, never merged")
	mustGit(t, wt, "push", "-q", "-u", "origin", "feature/elsewhere")
	prs := PRIndex{ok: true, all: map[string][]PR{"feature/elsewhere": {{Number: 7, State: "MERGED", HeadRefOid: "0123456789012345678901234567890123456789"}}}}
	items, _ := scanWorktrees(repo, prs, ProcessIndex{}, Options{})
	if it := itemAt(t, items, wt); it.Verdict != Review || it.ReasonCode != CodePushedNoPR {
		t.Fatalf("got %s %s (%s), want REVIEW pushed_no_pr", it.Verdict, it.ReasonCode, it.Reason)
	}
}

// A worktree just made, with no commit of its own, is no merged PR that once had its
// branch's name: it is kept while active.
func TestNewWorktreeIsNotAnOldMergedPROfItsName(t *testing.T) {
	repo := newRepo(t)
	old := mustGit(t, repo, "rev-parse", "main")
	writeFile(t, filepath.Join(repo, "c.txt"), "c")
	mustGit(t, repo, "add", ".")
	mustGit(t, repo, "commit", "-q", "-m", "main moved on")
	mustGit(t, repo, "push", "-q", "origin", "main")
	wt := filepath.Join(repo, ".claude", "worktrees", "fresh")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/fresh", wt)
	prs := PRIndex{ok: true, all: map[string][]PR{"feature/fresh": {
		{Number: 2, State: "MERGED", HeadRefOid: old},
		{Number: 1, State: "MERGED", HeadRefOid: old, IsCrossRepository: true},
	}}}
	items, _ := scanWorktrees(repo, prs, ProcessIndex{}, Options{MinIdle: 24 * time.Hour})
	if it := itemAt(t, items, wt); it.Verdict != Keep || it.ReasonCode != CodeNoCommitsActive {
		t.Fatalf("got %s %s (%s), want KEEP no_commits_active", it.Verdict, it.ReasonCode, it.Reason)
	}
}

// A removal git refuses leaves the worktree, so the copy made for it is taken back:
// no history record would name it.
func TestARefusedRemovalLeavesNoBackup(t *testing.T) {
	repo := newRepo(t)
	wt := filepath.Join(repo, ".claude", "worktrees", "held")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/held", wt)
	writeFile(t, filepath.Join(wt, "wip.txt"), "wip")
	items, _ := scanWorktrees(repo, PRIndex{}, ProcessIndex{}, Options{})
	it := itemAt(t, items, wt)
	mustGit(t, repo, "worktree", "lock", wt)
	if err := it.remove(); err == nil {
		t.Fatal("a worktree locked after the scan was removed")
	}
	if it.BackupRef != "" || mustGit(t, repo, "for-each-ref", "refs/mobclean/") != "" {
		t.Fatalf("a backup (%q) outlived a removal that did not happen", it.BackupRef)
	}
	if got, _ := os.ReadFile(filepath.Join(wt, "wip.txt")); string(got) != "wip" {
		t.Fatal("its work is gone")
	}
}
