package scan

import (
	"fmt"
	"github.com/PierreVieira/mobclean/internal/gitx"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

func itoa(n int) string { return strconv.Itoa(n) }

// Worktree is one entry of `git worktree list --porcelain`.
type Worktree struct {
	Path     string
	Head     string
	Branch   string // short name, empty when detached
	Locked   bool
	Prunable bool
	Main     bool
}

func parseWorktrees(porcelain string) []Worktree {
	var out []Worktree
	var cur *Worktree
	for _, line := range strings.Split(porcelain, "\n") {
		key, value, _ := strings.Cut(line, " ")
		switch key {
		case "worktree":
			out = append(out, Worktree{Path: value, Main: len(out) == 0})
			cur = &out[len(out)-1]
		case "HEAD":
			cur.Head = value
		case "branch":
			cur.Branch = strings.TrimPrefix(value, "refs/heads/")
		case "locked":
			cur.Locked = true
		case "prunable":
			cur.Prunable = true
		}
	}
	return out
}

// WorktreeFacts is what the verdict is decided from.
type WorktreeFacts struct {
	Worktree
	Base       string    // e.g. origin/main
	Dirty      int       // uncommitted or untracked files
	Ahead      int       // commits not in Base
	Unpushed   int       // commits on no remote branch
	AfterPR    int       // commits on neither the merged PR's head nor a remote
	PR         *PR       // newest PR of the branch, if any
	InUseBy    string    // a process working inside it
	LastActive time.Time // last commit, checkout or index change
	// The counts git could not give: a failed command, or no default branch
	// to count from. Such a worktree is never removed without review.
	DirtyUnknown, AheadUnknown, UnpushedUnknown bool
}

// decideWorktree is the heart of mobclean: a worktree goes only when its work
// is safe elsewhere. Squash merges are detected by the PR state, not by ancestry.
func decideWorktree(f WorktreeFacts, now time.Time, minIdle time.Duration) (Verdict, ReasonCode, string) {
	switch {
	case f.Locked:
		return Keep, CodeLocked, "locked"
	case f.InUseBy != "":
		return Keep, CodeInUse, "in use by " + f.InUseBy
	}

	if f.DirtyUnknown || f.AheadUnknown || f.UnpushedUnknown {
		what := "its changes or commits"
		if f.AheadUnknown && f.Base == "HEAD" {
			what = "its commits: no default branch found (origin/HEAD, main or master)"
		}
		return Review, CodeGitUnreadable, "git could not count " + what
	}

	// code is set by the cases that would remove it, unless it is dirty.
	code, reason := ReasonCode(""), ""
	switch {
	case f.PR != nil && f.PR.State == "OPEN":
		return Keep, CodePROpen, fmt.Sprintf("PR #%d open", f.PR.Number)
	case f.PR != nil && f.PR.State == "MERGED":
		if f.AfterPR > 0 {
			return Review, CodeCommitsAfterMerge, fmt.Sprintf("PR #%d merged, but %d commit(s) made after it were never pushed", f.PR.Number, f.AfterPR)
		}
		code, reason = CodePRMerged, fmt.Sprintf("PR #%d merged", f.PR.Number)
	case f.Ahead == 0:
		if idle := now.Sub(f.LastActive); idle < minIdle {
			return Keep, CodeNoCommitsActive, fmt.Sprintf("no commits yet, active %s ago", roundDuration(idle))
		}
		code, reason = CodeNoCommitsIdle, "no commits beyond "+f.Base
	case f.PR != nil && f.PR.State == "CLOSED":
		return Review, CodePRClosed, fmt.Sprintf("PR #%d closed without merging", f.PR.Number)
	case f.Unpushed > 0:
		return Review, CodeUnpushedCommits, fmt.Sprintf("%d unpushed commit(s), no PR", f.Unpushed)
	default:
		return Review, CodePushedNoPR, "pushed branch without a PR"
	}

	if f.Dirty > 0 {
		return Review, CodeUncommittedChanges, fmt.Sprintf("%s, but %d uncommitted change(s)", reason, f.Dirty)
	}
	return Remove, code, reason
}

// worktreeDetails are the facts decideWorktree used.
func worktreeDetails(f WorktreeFacts) Details {
	known := func(n int, unknown bool) *int {
		if unknown {
			return nil
		}
		return intPtr(n)
	}
	d := Details{
		PR: prDetails(f.PR), Branch: f.Branch,
		CommitsAhead: known(f.Ahead, f.AheadUnknown), Unpushed: known(f.Unpushed, f.UnpushedUnknown),
		Uncommitted: known(f.Dirty, f.DirtyUnknown), LastActive: timePtr(f.LastActive),
	}
	if f.PR != nil && f.PR.State == "MERGED" {
		d.CommitsAfterMerge = known(f.AfterPR, f.UnpushedUnknown)
	}
	return d
}

func roundDuration(d time.Duration) string {
	switch {
	case d < time.Hour:
		return fmt.Sprintf("%dm", int(d.Minutes()))
	case d < 48*time.Hour:
		return fmt.Sprintf("%dh", int(d.Hours()))
	default:
		return fmt.Sprintf("%dd", int(d.Hours()/24))
	}
}

// baseRef is the remote default branch, e.g. origin/main.
func baseRef(repo string) string {
	if ref, err := gitx.Git(repo, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"); err == nil && ref != "" {
		return ref
	}
	for _, ref := range []string{"origin/main", "origin/master", "main", "master"} {
		if _, err := gitx.Git(repo, "rev-parse", "--verify", "--quiet", ref); err == nil {
			return ref
		}
	}
	return "HEAD"
}

func countLines(s string) int {
	if s == "" {
		return 0
	}
	return len(strings.Split(s, "\n"))
}

func atoiOr0(s string) int {
	n, _ := strconv.Atoi(strings.TrimSpace(s))
	return n
}

// lastActive is the newest of the worktree's git metadata changes (commits,
// checkouts, staging), which an agent touches whenever it works there.
func lastActive(wtPath string) time.Time {
	gitDir, err := gitx.Git(wtPath, "rev-parse", "--absolute-git-dir")
	if err != nil {
		return time.Time{}
	}
	var newest time.Time
	for _, name := range []string{"HEAD", "index", "logs/HEAD"} {
		if st, err := os.Stat(filepath.Join(gitDir, name)); err == nil && st.ModTime().After(newest) {
			newest = st.ModTime()
		}
	}
	return newest
}

// scanWorktrees reports every linked worktree of repo.
func scanWorktrees(repo string, prs PRIndex, procs ProcessIndex, opts Options) ([]*Item, []WorktreeFacts) {
	out, err := gitx.Git(repo, "worktree", "list", "--porcelain")
	if err != nil {
		return nil, nil
	}
	base := baseRef(repo)
	var items []*Item
	var facts []WorktreeFacts
	for _, wt := range parseWorktrees(out) {
		if wt.Main {
			continue
		}
		if wt.Prunable {
			items = append(items, &Item{
				Category: CatWorktree, Name: filepath.Base(wt.Path), Path: wt.Path,
				Verdict: Remove, ReasonCode: CodeWorktreeGone, Reason: "folder already gone; stale git record",
				Details: Details{Branch: wt.Branch}, taskKey: wt.Path, repo: repo, head: wt.Head,
				remove: func() error { _, err := gitx.GitShielded(repo, "worktree", "prune"); return err },
			})
			continue
		}
		f := WorktreeFacts{Worktree: wt, Base: base}
		status, err := gitx.Git(wt.Path, "status", "--porcelain")
		f.Dirty = countLines(status)
		f.DirtyUnknown = err != nil
		if base == "HEAD" {
			f.AheadUnknown = true
		} else {
			ahead, err := gitx.Git(wt.Path, "rev-list", "--count", base+"..HEAD")
			f.Ahead, f.AheadUnknown = atoiOr0(ahead), err != nil
		}
		unpushed, err := gitx.Git(wt.Path, "rev-list", "--count", "HEAD", "--not", "--remotes")
		f.Unpushed, f.UnpushedUnknown = atoiOr0(unpushed), err != nil
		if wt.Branch != "" {
			f.PR = prs.forBranch(wt.Branch)
		}
		if f.PR != nil && f.PR.State == "MERGED" && f.Head != f.PR.HeadRefOid {
			// Why: a squash-merged branch is usually deleted from the remote, so its own
			// commits look unpushed; only commits beyond the PR's head are really at risk.
			if n, err := gitx.Git(wt.Path, "rev-list", "--count", "HEAD", "--not", f.PR.HeadRefOid, "--remotes"); err == nil {
				f.AfterPR = atoiOr0(n)
			} else {
				f.AfterPR = f.Unpushed
			}
		}
		f.InUseBy = procs.inside(wt.Path)
		f.LastActive = lastActive(wt.Path)
		facts = append(facts, f)

		verdict, code, reason := decideWorktree(f, time.Now(), opts.MinIdle)
		dirty := f.Dirty > 0
		// Why: like a finished task, a worktree whose work is merged takes its branch
		// with it; a REVIEW one keeps it, since the branch is where its commits live.
		deleteBranch := verdict == Remove && wt.Branch != "" && !opts.KeepBranches
		it := &Item{
			Category: CatWorktree, Name: filepath.Base(wt.Path), Path: wt.Path,
			Verdict: verdict, ReasonCode: code, Reason: reason,
			Details: worktreeDetails(f), taskKey: wt.Path, repo: repo, head: wt.Head,
		}
		it.remove = func() error {
			ref, err := removeWorktree(repo, wt, dirty)
			it.BackupRef = ref
			if err != nil {
				return err
			}
			if deleteBranch {
				// -D: a squash-merged branch never looks merged to git.
				_, err := gitx.GitShielded(repo, "branch", "-D", wt.Branch)
				return err
			}
			return nil
		}
		items = append(items, it)
	}
	return items, facts
}

// removeWorktree deletes a worktree. Uncommitted work is first saved as a commit
// under refs/mobclean/, so `git worktree add <dir> <ref>` brings it back.
// It returns the backup ref, "" when there was nothing to save.
func removeWorktree(repo string, wt Worktree, dirty bool) (ref string, err error) {
	if dirty {
		if ref, err = backupWorktree(wt); err != nil {
			return "", fmt.Errorf("backing up uncommitted work: %w", err)
		}
	}
	if _, err := gitx.GitShielded(repo, "worktree", "remove", "--force", "--force", wt.Path); err != nil {
		return ref, err
	}
	_, err = gitx.GitShielded(repo, "worktree", "prune")
	return ref, err
}

func backupWorktree(wt Worktree) (string, error) {
	tmp, err := os.CreateTemp("", "mobclean-index-*")
	if err != nil {
		return "", err
	}
	tmp.Close()
	defer os.Remove(tmp.Name())
	env := []string{"GIT_INDEX_FILE=" + tmp.Name()}
	if _, err := gitx.RunShielded(wt.Path, env, "git", "read-tree", "HEAD"); err != nil {
		return "", err
	}
	if _, err := gitx.RunShielded(wt.Path, env, "git", "add", "-A"); err != nil {
		return "", err
	}
	tree, err := gitx.RunShielded(wt.Path, env, "git", "write-tree")
	if err != nil {
		return "", err
	}
	commit, err := gitx.GitShielded(wt.Path, "commit-tree", tree, "-p", "HEAD", "-m", "mobclean: uncommitted work of "+wt.Path)
	if err != nil {
		return "", err
	}
	ref := fmt.Sprintf("refs/mobclean/%s-%s", slug(filepath.Base(wt.Path)), time.Now().Format("20060102-150405"))
	if _, err := gitx.GitShielded(wt.Path, "update-ref", ref, commit); err != nil {
		return "", err
	}
	return ref, nil
}

// scanLeftovers finds folders in the agents' worktree dirs that git no longer
// knows, such as the empty shells some agents leave after removing a worktree.
func scanLeftovers(repo string, dirs []string) []*Item {
	registered := map[string]bool{}
	if out, err := gitx.Git(repo, "worktree", "list", "--porcelain"); err == nil {
		for _, wt := range parseWorktrees(out) {
			registered[wt.Path] = true
		}
	}
	var items []*Item
	for _, rel := range dirs {
		parent := filepath.Join(repo, rel)
		entries, err := os.ReadDir(parent)
		if err != nil {
			continue
		}
		for _, e := range entries {
			path := filepath.Join(parent, e.Name())
			if !e.IsDir() || registered[path] {
				continue
			}
			if hasNoFiles(path) {
				items = append(items, &Item{
					Category: CatLeftover, Name: filepath.Join(rel, e.Name()), Path: path,
					Verdict: Remove, ReasonCode: CodeLeftoverEmpty, Reason: "empty folder git no longer tracks",
					remove: func() error { return os.RemoveAll(path) },
				})
			} else {
				items = append(items, &Item{
					Category: CatLeftover, Name: filepath.Join(rel, e.Name()), Path: path,
					Verdict: Review, ReasonCode: CodeLeftoverFiles, Reason: "folder with files that is not a git worktree",
					remove: func() error { return os.RemoveAll(path) },
				})
			}
		}
	}
	return items
}

func hasNoFiles(dir string) bool {
	empty := true
	_ = filepath.WalkDir(dir, func(_ string, d os.DirEntry, err error) error {
		if err != nil {
			empty = false
			return filepath.SkipAll
		}
		if !d.IsDir() {
			empty = false
			return filepath.SkipAll
		}
		return nil
	})
	return empty
}
