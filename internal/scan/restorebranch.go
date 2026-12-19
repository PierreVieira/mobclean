package scan

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// Codes of a RestoreError, for programs.
const (
	RestoreBranchExists  = "branch_exists"
	RestoreSavedCopyGone = "saved_copy_gone"
)

// RestoreErrorCodes lists every code, for the docs test.
var RestoreErrorCodes = []string{RestoreBranchExists, RestoreSavedCopyGone}

// RestoreError is a refusal a program can act on.
type RestoreError struct {
	Code string
	// Existing is the branch that has the name, for RestoreBranchExists.
	Existing *ExistingBranch
	msg      string
}

func (e *RestoreError) Error() string { return e.msg }

// ExistingBranch is the branch in the way of a restore.
type ExistingBranch struct {
	Branch string `json:"branch"`
	// Head is its commit, and HeadDate when that was made.
	Head     string     `json:"head"`
	HeadDate *time.Time `json:"head_date,omitempty"`
}

// MarkRestorable fills in, for each deleted branch, whether its saved commit
// is still there. A repository that can't be read leaves it nil: unknown.
func MarkRestorable(recs []HistoryRecord) {
	saved := map[string]map[string]string{} // repository -> saved ref -> commit
	for i, r := range recs {
		if r.Category != CatBranch || r.Event != EventRemoved {
			continue
		}
		refs, read := saved[r.Repo]
		if !read {
			// Why: no folder would mean the current one's repository.
			out, err := "", errors.New("no repository")
			if r.Repo != "" {
				out, err = gitx.Git(r.Repo, "for-each-ref", "--format=%(refname) %(objectname)", SavedBranches)
			}
			if err == nil {
				refs = map[string]string{}
				for _, line := range strings.Split(out, "\n") {
					if ref, commit, ok := strings.Cut(line, " "); ok {
						refs[ref] = commit
					}
				}
			}
			saved[r.Repo] = refs
		}
		if refs == nil {
			continue
		}
		ok := r.Head != "" && refs[r.BackupRef] == r.Head
		recs[i].Restorable = &ok
	}
}

func gone(r HistoryRecord) bool { return r.Restorable != nil && !*r.Restorable }

// FindRestorable is the removed worktree or deleted branch to restore: by its
// saved ref (which tells apart several deletions of one branch), by id, or by
// name when only one had it. The newest wins, one whose saved commit is gone
// only when there is no other. recs must have gone through MarkRestorable.
func FindRestorable(recs []HistoryRecord, arg string) (HistoryRecord, error) {
	for _, r := range recs {
		if r.Event == EventRemoved && r.BackupRef != "" && r.BackupRef == arg {
			return r, nil
		}
	}
	find := func(keep func(HistoryRecord) bool) (HistoryRecord, error) {
		return findRemoved(recs, arg, "worktree or branch",
			func(r HistoryRecord) bool { return (r.Category == CatWorktree || r.Category == CatBranch) && keep(r) },
			func(r HistoryRecord) string {
				if r.Category == CatBranch {
					return "branch of " + r.Repo
				}
				return r.Path
			})
	}
	rec, err := find(func(r HistoryRecord) bool { return !gone(r) })
	// Why: an ambiguous name is an answer already, with the ids to pick from.
	if errors.Is(err, errNotRemoved) {
		if lost, lostErr := find(gone); lostErr == nil {
			return lost, nil
		}
	}
	return rec, err
}

// RestoreBranch makes a deleted branch again at its saved commit, under
// newName when given, without checking it out, and records it in the history.
// It never moves a branch that exists.
func RestoreBranch(rec HistoryRecord, newName string, now time.Time) (*Restored, error) {
	repo, name := rec.Repo, rec.Branch
	if st, err := os.Stat(repo); repo == "" || err != nil || !st.IsDir() {
		return nil, fmt.Errorf("its repository %s is not there", repo)
	}
	if newName != "" {
		name = newName
	}
	// Why: git's own check, and its expansion (@{-1} names a real branch).
	full, err := gitx.Git(repo, "check-ref-format", "--branch", name)
	if err != nil || strings.HasPrefix(full, "-") {
		return nil, fmt.Errorf("%q is not a valid branch name", name)
	}
	name = full
	saved, err := savedCommit(rec)
	if err != nil {
		return nil, err
	}
	taken := func() error {
		out, err := gitx.Git(repo, "rev-parse", "--verify", "--quiet", "refs/heads/"+name)
		if err != nil {
			return nil
		}
		ex := &ExistingBranch{Branch: name, Head: out}
		if sec, err := gitx.Git(repo, "log", "-1", "--format=%ct", out, "--"); err == nil {
			if n, err := strconv.ParseInt(sec, 10, 64); err == nil {
				ex.HeadDate = timePtr(time.Unix(n, 0))
			}
		}
		return &RestoreError{Code: RestoreBranchExists, Existing: ex,
			msg: fmt.Sprintf("a branch named %s already exists, at %s; restore it under another name with --branch NEW", name, ShortHash(out))}
	}
	if err := taken(); err != nil {
		return nil, err
	}
	// Why: created only if no branch took the name since the check above.
	if _, err := gitx.GitShielded(repo, "update-ref", "-m", "mobclean: restored", "refs/heads/"+name, saved, zeroOf(saved)); err != nil {
		if t := taken(); t != nil {
			return nil, t
		}
		return nil, fmt.Errorf("git could not make the branch: %s", firstLine(err))
	}
	out := &Restored{Category: CatBranch, Name: name, ID: branchID(repo, name), Path: repo, Repo: repo, Branch: name, Head: saved, BackupRef: rec.BackupRef}
	if name == rec.Branch {
		// Why: under another name, its old upstream would be the wrong one.
		putBranchConfig(repo, name, rec.GitConfig)
	}
	mark := &Item{ID: out.ID, Category: CatBranch, Name: name, Path: repo, BackupRef: rec.BackupRef, repo: repo, head: saved}
	if err := appendRecord(mark, EventRestored, now); err != nil {
		return out, fmt.Errorf("restored, but not recorded in the history: %w", err)
	}
	return out, nil
}

// savedCommit is the commit a deleted branch's saved ref holds.
func savedCommit(rec HistoryRecord) (string, error) {
	lost := &RestoreError{Code: RestoreSavedCopyGone,
		msg: fmt.Sprintf("the saved copy of %s (%s) is no longer in %s", rec.Name, ShortHash(rec.Head), rec.Repo)}
	if !strings.HasPrefix(rec.BackupRef, SavedBranches) {
		return "", lost
	}
	out, err := refCommit(rec.Repo, rec.BackupRef)
	if err != nil {
		return "", fmt.Errorf("its repository %s can't be read: %s", rec.Repo, firstLine(err))
	}
	if out == "" || out != rec.Head {
		return "", lost
	}
	return out, nil
}

// FindSavedCopies is every saved copy arg names: one by its ref, or all those
// of a deleted branch by its id. Copies already gone are left out; those of a
// repository that can't be read are not, so deleting them says why it fails.
// recs must have gone through MarkRestorable.
func FindSavedCopies(recs []HistoryRecord, arg string) []HistoryRecord {
	var out []HistoryRecord
	for _, r := range recs {
		if r.Category == CatBranch && r.Event == EventRemoved && r.BackupRef != "" && !gone(r) && (r.ID == arg || r.BackupRef == arg) {
			out = append(out, r)
		}
	}
	return out
}

// AllSavedCopies is every deleted branch's copy still there, newest first.
func AllSavedCopies(recs []HistoryRecord) []HistoryRecord {
	var out []HistoryRecord
	seen := map[string]bool{}
	for _, r := range recs {
		key := r.Repo + "\x00" + r.BackupRef
		if r.Category == CatBranch && r.Restorable != nil && *r.Restorable && !seen[key] {
			seen[key] = true
			out = append(out, r)
		}
	}
	return out
}

// DeleteSavedCopy deletes the saved commit of a deleted branch, which then
// can't be restored. A branch that exists is never touched.
func DeleteSavedCopy(rec HistoryRecord) error {
	commit, err := savedCommit(rec)
	if err != nil {
		return err
	}
	_, err = gitx.GitShielded(rec.Repo, "update-ref", "--no-deref", "-d", rec.BackupRef, commit)
	return err
}
