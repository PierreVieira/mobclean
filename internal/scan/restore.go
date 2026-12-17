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
	var byName []HistoryRecord
	for _, r := range recs { // newest first
		if r.Event != EventRemoved || r.Category != CatWorktree {
			continue
		}
		if r.ID == nameOrID {
			return r, nil
		}
		if r.Name == nameOrID {
			byName = append(byName, r)
		}
	}
	if len(byName) == 0 {
		return HistoryRecord{}, fmt.Errorf("no removed worktree named %s in mobclean history", nameOrID)
	}
	for _, r := range byName[1:] {
		if r.Path != byName[0].Path {
			var ids []string
			for _, x := range byName {
				ids = append(ids, x.ID+" ("+x.Path+", "+x.Time.Local().Format("Jan 2 15:04")+")")
			}
			return HistoryRecord{}, fmt.Errorf("more than one worktree was named %s; restore one by id: %s", nameOrID, strings.Join(ids, ", "))
		}
	}
	return byName[0], nil
}

// repoOf is the repository a removed worktree belonged to: its record says,
// or (records before 1.0) the nearest folder above it that holds its backup.
func repoOf(rec HistoryRecord) (string, error) {
	if rec.Repo != "" {
		return rec.Repo, nil
	}
	for dir := filepath.Dir(rec.Path); dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		top, err := gitx.Git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
		if err != nil {
			continue
		}
		repo := filepath.Dir(top)
		if rec.BackupRef == "" {
			return repo, nil
		}
		if _, err := gitx.Git(repo, "rev-parse", "--verify", "--quiet", rec.BackupRef+"^{commit}"); err == nil {
			return repo, nil
		}
	}
	return "", fmt.Errorf("can't find the repository of %s: none of the folders above it holds it", rec.Path)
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
	repo, err := repoOf(rec)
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
		return nil, fmt.Errorf("the history does not say which branch %s was on (removed before mobclean 1.0); name one with --branch", rec.Name)
	}
	if _, err := gitx.Git(repo, "check-ref-format", "--branch", branch); err != nil {
		return nil, fmt.Errorf("%q is not a valid branch name", branch)
	}
	if rec.BackupRef != "" {
		if _, err := gitx.Git(repo, "rev-parse", "--verify", "--quiet", rec.BackupRef+"^{commit}"); err != nil {
			return nil, fmt.Errorf("its saved work %s is no longer in %s", rec.BackupRef, repo)
		}
	}

	exists := branchExists(repo, branch)
	if exists {
		if other := checkedOutIn(repo, branch); other != "" {
			return nil, fmt.Errorf("branch %s is checked out in another worktree (%s); restore it onto a new branch with --branch NEW", branch, other)
		}
	}
	switch {
	case exists:
		_, err = gitx.Git(repo, "worktree", "add", path, branch)
	case rec.BackupRef != "":
		// Why: the backup's parent is the commit the worktree was on.
		_, err = gitx.Git(repo, "worktree", "add", "-b", branch, path, rec.BackupRef+"^")
	default:
		return nil, fmt.Errorf("branch %s is gone and %s had no uncommitted work saved: nothing to restore (its commits, if any, are in its PR)", branch, rec.Name)
	}
	if err != nil {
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
			undoRestore(repo, path, branch, !exists)
			return nil, err
		}
	}
	status, _ := gitx.Git(path, "status", "--porcelain")
	out.Uncommitted = countLines(status)
	out.ID = itemID(CatWorktree, path, inodeOf(path))
	mark := &Item{ID: out.ID, Category: CatWorktree, Name: out.Name, Path: path, BackupRef: rec.BackupRef,
		Details: Details{Branch: branch}, repo: repo}
	if err := appendRecord(mark, EventRestored, now); err != nil {
		return out, fmt.Errorf("restored, but not recorded in the history: %w", err)
	}
	return out, nil
}

// applyBackup puts the saved changes back as uncommitted work: the backup
// commit's change is applied without committing, then unstaged, so files the
// worktree had untracked are untracked again.
func applyBackup(path, ref string) error {
	if _, err := gitx.Git(path, "cherry-pick", "--no-commit", ref); err != nil {
		return fmt.Errorf("its saved work does not apply to the branch as it is now (%s); restore it onto a new branch, as it was, with --branch NEW", firstLine(err))
	}
	if _, err := gitx.Git(path, "reset", "--quiet"); err != nil {
		return fmt.Errorf("unstaging the restored work: %s", firstLine(err))
	}
	return nil
}

// undoRestore takes a failed restore back: the worktree, and the branch when
// restore made it.
func undoRestore(repo, path, branch string, madeBranch bool) {
	_, _ = gitx.Git(repo, "worktree", "remove", "--force", "--force", path)
	_, _ = gitx.Git(repo, "worktree", "prune")
	if madeBranch {
		_, _ = gitx.Git(repo, "branch", "-D", branch)
	}
}
