package scan

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// EventRestored is the history event of a worktree restore brought back.
const EventRestored = "restored"

// Restored is a worktree brought back from its history record.
type Restored struct {
	Name   string `json:"name"`
	ID     string `json:"id"`
	Path   string `json:"path"`
	Repo   string `json:"repo"`
	Branch string `json:"branch"`
	// BackupRef is the saved uncommitted work put back; empty when there was none.
	BackupRef string `json:"backup_ref,omitempty"`
	// Uncommitted is how many files came back changed or untracked.
	Uncommitted int `json:"uncommitted"`
}

// RestoreOptions are restore's flags.
type RestoreOptions struct {
	// Path is where the worktree goes; empty: where it was.
	Path string
	// Branch is the branch to put it on; empty: the one it was on.
	Branch string
}

// FindRemovedWorktree is the newest record of a removed worktree with this
// id, or with this name when only one folder had it.
func FindRemovedWorktree(recs []HistoryRecord, nameOrID string) (HistoryRecord, error) {
	return findRemoved(recs, nameOrID, "worktree",
		func(r HistoryRecord) bool { return r.Category == CatWorktree },
		func(r HistoryRecord) string { return r.Path })
}

// repoOf is the repository a removed worktree belonged to: its record says,
// or (records before 1.0) the nearest folder above it that holds its backup.
// verified tells whether that search already found the backup ref there.
func repoOf(rec HistoryRecord) (repo string, verified bool, err error) {
	if rec.Repo != "" {
		return rec.Repo, false, nil
	}
	for dir := filepath.Dir(rec.Path); dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		repo, err := repoRoot(dir)
		if err != nil {
			continue
		}
		if rec.BackupRef == "" {
			return repo, false, nil
		}
		if commitExists(repo, rec.BackupRef) {
			return repo, true, nil
		}
	}
	return "", false, fmt.Errorf("can't find the repository of %s: none of the folders above it holds it", rec.Path)
}

func commitExists(repo, rev string) bool {
	_, err := gitx.Git(repo, "rev-parse", "--verify", "--quiet", rev+"^{commit}")
	return err == nil
}

// firstMissing is the outermost folder of path that does not exist yet: what
// git worktree add makes, and what a failed restore takes away.
func firstMissing(path string) string {
	missing := path
	for dir := filepath.Dir(path); dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		if _, err := os.Lstat(dir); err == nil {
			break
		}
		missing = dir
	}
	return missing
}

// checkedOutIn is the worktree that has branch checked out, or "".
func checkedOutIn(repo, branch string) string {
	out, err := gitx.Git(repo, "worktree", "list", "--porcelain")
	if err != nil {
		return ""
	}
	for _, wt := range parseWorktrees(out) {
		if wt.Branch == branch {
			return wt.Path
		}
	}
	return ""
}

func branchExists(repo, branch string) bool {
	_, err := gitx.Git(repo, "rev-parse", "--verify", "--quiet", "refs/heads/"+branch)
	return err == nil
}

// Restore brings a removed worktree back, on its branch (or opts.Branch),
// with the uncommitted files clean saved under its backup ref, records it in
// the history, and returns where it is. It changes nothing when it fails.
func Restore(rec HistoryRecord, opts RestoreOptions, now time.Time) (*Restored, error) {
	repo, verified, err := repoOf(rec)
	if err != nil {
		return nil, err
	}
	path := rec.Path
	if opts.Path != "" {
		if path, err = filepath.Abs(opts.Path); err != nil {
			return nil, err
		}
	}
	if _, err := os.Lstat(path); err == nil {
		return nil, fmt.Errorf("%s already exists; pick another folder with --path", path)
	}
	branch := opts.Branch
	if branch == "" {
		branch = rec.Branch
	}
	if branch == "" {
		return nil, fmt.Errorf("the history has no branch for %s (it was on a detached HEAD, or removed before mobclean 1.0); name one with --branch", rec.Name)
	}
	// Why: git's own check, and its expansion (@{-1} names a real branch).
	name, err := gitx.Git(repo, "check-ref-format", "--branch", branch)
	if err != nil || strings.HasPrefix(name, "-") {
		return nil, fmt.Errorf("%q is not a valid branch name", branch)
	}
	branch = name
	if rec.BackupRef != "" && !verified && !commitExists(repo, rec.BackupRef) {
		return nil, fmt.Errorf("its saved work %s is no longer in %s", rec.BackupRef, repo)
	}

	exists := branchExists(repo, branch)
	if exists {
		if other := checkedOutIn(repo, branch); other != "" {
			return nil, fmt.Errorf("branch %s is checked out in another worktree (%s); restore it onto a new branch with --branch NEW", branch, other)
		}
	}
	// start is where a branch restore makes begins: the commit the worktree
	// was on (the backup's parent, or the recorded head), else the branch it
	// was on, when that still exists.
	start := ""
	switch {
	case exists:
	case rec.BackupRef != "":
		start = rec.BackupRef + "^"
	case rec.Head != "" && commitExists(repo, rec.Head):
		start = rec.Head
	case rec.Branch != "" && rec.Branch != branch && branchExists(repo, rec.Branch):
		start = rec.Branch
	default:
		return nil, fmt.Errorf("branch %s is gone and nothing of %s is left to restore: no saved work, and its commit is no longer in the repository", branch, rec.Name)
	}

	made := firstMissing(path)
	undo := func() {
		_, _ = gitx.GitShielded(repo, "worktree", "remove", "--force", "--force", path)
		_, _ = gitx.GitShielded(repo, "worktree", "prune")
		_ = os.RemoveAll(made)
		if !exists && branchExists(repo, branch) {
			_, _ = gitx.GitShielded(repo, "branch", "-D", branch)
		}
	}
	// Why: shielded, so a Ctrl-C can't kill git halfway; restore is short.
	if start == "" {
		_, err = gitx.GitShielded(repo, "worktree", "add", path, branch)
	} else {
		_, err = gitx.GitShielded(repo, "worktree", "add", "-b", branch, path, start)
	}
	if err != nil {
		undo()
		return nil, fmt.Errorf("git worktree add: %s", firstLine(err))
	}

	if real, err := filepath.EvalSymlinks(path); err == nil {
		// Why: the id must be the one a scan computes, from git's own path
		// (/tmp/x is /private/tmp/x to git).
		path = real
	}
	out := &Restored{Name: filepath.Base(path), Path: path, Repo: repo, Branch: branch, BackupRef: rec.BackupRef}
	if rec.BackupRef != "" {
		if err := applyBackup(path, rec.BackupRef); err != nil {
			undo()
			return nil, err
		}
	}
	status, _ := gitx.Git(path, "status", "--porcelain")
	out.Uncommitted = countLines(status)
	out.ID = itemID(CatWorktree, path, inodeOf(path))
	head, _ := gitx.Git(path, "rev-parse", "HEAD")
	mark := &Item{ID: out.ID, Category: CatWorktree, Name: out.Name, Path: path, BackupRef: rec.BackupRef,
		Details: Details{Branch: branch}, repo: repo, head: head}
	if err := appendRecord(mark, EventRestored, now); err != nil {
		return out, fmt.Errorf("restored, but not recorded in the history: %w", err)
	}
	return out, nil
}

// applyBackup puts the saved changes back as uncommitted work: the backup
// commit's change is applied without committing, then unstaged, so files the
// worktree had untracked are untracked again.
func applyBackup(path, ref string) error {
	if _, err := gitx.GitShielded(path, "cherry-pick", "--no-commit", ref); err != nil {
		return fmt.Errorf("its saved work does not apply to the branch as it is now (%s); restore it onto a new branch, as it was, with --branch NEW", firstLine(err))
	}
	if _, err := gitx.GitShielded(path, "reset", "--quiet"); err != nil {
		return fmt.Errorf("unstaging the restored work: %s", firstLine(err))
	}
	return nil
}
