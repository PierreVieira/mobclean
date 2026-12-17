package scan

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// removedDirtyWorktree makes a worktree with a commit, a changed file, a
// deleted file and an untracked one, removes it as clean would, and returns
// its history record.
func removedDirtyWorktree(t *testing.T) (repo string, rec HistoryRecord) {
	t.Helper()
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	repo = newRepo(t)
	writeFile(t, filepath.Join(repo, "gone.txt"), "will be deleted")
	mustGit(t, repo, "add", ".")
	mustGit(t, repo, "commit", "-q", "-m", "gone")
	mustGit(t, repo, "push", "-q", "origin", "main")
	wt := filepath.Join(repo, ".claude", "worktrees", "dirty")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "feature/dirty", wt)
	writeFile(t, filepath.Join(wt, "b.txt"), "b")
	mustGit(t, wt, "add", ".")
	mustGit(t, wt, "commit", "-q", "-m", "work")
	writeFile(t, filepath.Join(wt, "a.txt"), "changed")
	writeFile(t, filepath.Join(wt, "notes.txt"), "not committed")
	if err := os.Remove(filepath.Join(wt, "gone.txt")); err != nil {
		t.Fatal(err)
	}

	items, _ := scanWorktrees(repo, PRIndex{}, ProcessIndex{}, Options{})
	it := itemAt(t, items, wt)
	it.ID = "abc123"
	if err := it.Delete(); err != nil {
		t.Fatal(err)
	}
	if err := AppendHistory(it, time.Now()); err != nil {
		t.Fatal(err)
	}
	recs, err := ReadHistory()
	if err != nil {
		t.Fatal(err)
	}
	if rec, err = FindRemovedWorktree(recs, "dirty"); err != nil {
		t.Fatal(err)
	}
	if rec.Repo != repo || rec.Branch != "feature/dirty" || rec.BackupRef == "" {
		t.Fatalf("record %+v", rec)
	}
	return repo, rec
}

func TestRestoreBringsTheWorktreeBackWithItsUncommittedWork(t *testing.T) {
	repo, rec := removedDirtyWorktree(t)
	out, err := Restore(rec, RestoreOptions{}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if out.Path != rec.Path || out.Branch != "feature/dirty" || out.Repo != repo || out.Uncommitted != 3 {
		t.Fatalf("restored %+v", out)
	}
	if got := mustGit(t, rec.Path, "rev-parse", "--abbrev-ref", "HEAD"); got != "feature/dirty" {
		t.Fatalf("on %s", got)
	}
	status := mustGit(t, rec.Path, "status", "--porcelain")
	for _, want := range []string{"M a.txt", "D gone.txt", "?? notes.txt"} {
		if !strings.Contains(status, want) {
			t.Errorf("status %q lacks %q: the work comes back uncommitted, as it was", status, want)
		}
	}
	recs, _ := ReadHistory()
	if recs[0].Event != EventRestored || recs[0].ID != out.ID || recs[0].Branch != "feature/dirty" {
		t.Fatalf("history %+v", recs[0])
	}
	// The folder is there now: a second restore would overwrite it.
	if _, err := Restore(rec, RestoreOptions{}, time.Now()); err == nil || !strings.Contains(err.Error(), "--path") {
		t.Fatalf("restoring over an existing folder: %v", err)
	}
}

func TestRestoreRemakesAGoneBranchFromTheBackup(t *testing.T) {
	repo, rec := removedDirtyWorktree(t)
	mustGit(t, repo, "branch", "-D", "feature/dirty")
	out, err := Restore(rec, RestoreOptions{}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	// The branch comes back at the commit the worktree was on, b.txt included.
	if _, err := os.Stat(filepath.Join(out.Path, "b.txt")); err != nil || out.Uncommitted != 3 {
		t.Fatalf("restored %+v, b.txt: %v", out, err)
	}
}

func TestRestoreRefusesABranchCheckedOutElsewhere(t *testing.T) {
	repo, rec := removedDirtyWorktree(t)
	other := filepath.Join(t.TempDir(), "other")
	mustGit(t, repo, "worktree", "add", "-q", other, "feature/dirty")
	_, err := Restore(rec, RestoreOptions{}, time.Now())
	if err == nil || !strings.Contains(err.Error(), "checked out") || !strings.Contains(err.Error(), "--branch") {
		t.Fatalf("err %v, want a refusal that suggests --branch", err)
	}
	if _, statErr := os.Stat(rec.Path); !os.IsNotExist(statErr) {
		t.Fatal("a refused restore must change nothing")
	}
	elsewhere := filepath.Join(t.TempDir(), "again")
	out, err := Restore(rec, RestoreOptions{Branch: "feature/dirty-again", Path: elsewhere}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if real, _ := filepath.EvalSymlinks(elsewhere); out.Path != real || out.Branch != "feature/dirty-again" || out.Uncommitted != 3 {
		t.Fatalf("restored %+v", out)
	}
}

func TestRestoreUndoesItselfWhenTheWorkNoLongerApplies(t *testing.T) {
	repo, rec := removedDirtyWorktree(t)
	// The branch moved on and changed a.txt too: the saved change conflicts.
	tmp := filepath.Join(t.TempDir(), "mover")
	mustGit(t, repo, "worktree", "add", "-q", tmp, "feature/dirty")
	writeFile(t, filepath.Join(tmp, "a.txt"), "other change")
	mustGit(t, tmp, "commit", "-q", "-am", "moved")
	mustGit(t, repo, "worktree", "remove", tmp)
	_, err := Restore(rec, RestoreOptions{}, time.Now())
	if err == nil || !strings.Contains(err.Error(), "--branch") {
		t.Fatalf("err %v", err)
	}
	if _, statErr := os.Stat(rec.Path); !os.IsNotExist(statErr) {
		t.Fatal("the half-restored worktree was left behind")
	}
	if out := mustGit(t, repo, "branch", "--list", "feature/dirty"); out == "" {
		t.Fatal("the branch it did not make was deleted")
	}
}

func TestFindRemovedWorktree(t *testing.T) {
	recs := []HistoryRecord{
		{Event: EventRemoved, Category: CatWorktree, ID: "a1", Name: "x", Path: "/r1/x"},
		{Event: EventRemoved, Category: CatAVD, ID: "d1", Name: "y", Path: "/avd/y"},
		{Event: EventRemoved, Category: CatWorktree, ID: "b2", Name: "x", Path: "/r2/x"},
	}
	if r, err := FindRemovedWorktree(recs, "b2"); err != nil || r.ID != "b2" {
		t.Fatalf("by id: %v %v", r.ID, err)
	}
	if _, err := FindRemovedWorktree(recs, "x"); err == nil || !strings.Contains(err.Error(), "a1") {
		t.Fatalf("two worktrees named x: %v", err)
	}
	if _, err := FindRemovedWorktree(recs, "y"); err == nil {
		t.Fatal("an emulator is no worktree")
	}
}
