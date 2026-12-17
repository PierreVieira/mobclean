package scan

import (
	"github.com/PierreVieira/mobclean/internal/gitx"
	"os"
	"path/filepath"
	"strings"
	"testing"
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

	prs := PRIndex{byBranch: map[string]PR{"feature/squashed": {Number: 5, State: "MERGED", HeadRefOid: head}}}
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
