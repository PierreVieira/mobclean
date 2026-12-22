package scan

import (
	"errors"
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

// baseRef is the default branch's short name, e.g. origin/main; HEAD when
// there is none.
func baseRef(repo string) string {
	if ref := fullBase(repo); ref != "" {
		return shortRef(ref)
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
// listed is false when git could not list them: none is reported then, and nothing of
// their tasks is known.
func scanWorktrees(repo string, prs PRIndex, procs ProcessIndex, opts Options) (items []*Item, facts []WorktreeFacts, listed bool) {
	out, err := gitx.Git(repo, "worktree", "list", "--porcelain")
	if err != nil {
		return nil, nil, false
	}
	base := baseRef(repo)
	rules := keepRules(opts.AlwaysKeep)
	for _, wt := range parseWorktrees(out) {
		if opts.stopped() {
			break
		}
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
		// longLived: main, develop, a release branch. Its pull requests are merges of the
		// branch into another, not the end of its work, and it is never deleted.
		longLived := wt.Branch != "" && (matchKeep(rules, wt.Branch) != "" || wt.Branch == strings.TrimPrefix(base, "origin/"))
		if wt.Branch != "" && !longLived {
			f.PR = prs.forLocalBranch(wt.Branch, func(pr PR) bool {
				// Why: gh lists a PR by its head branch's name only, so one from another
				// fork may just share it. It is this worktree's when one holds the other's
				// commits.
				// A worktree with no commits of its own holds, and is held by, any PR that
				// starts at the default branch: that relates nothing.
				own := !f.AheadUnknown && f.Ahead > 0
				return pr.HeadRefOid == wt.Head || own && (isAncestor(repo, pr.HeadRefOid, wt.Head) || isAncestor(repo, wt.Head, pr.HeadRefOid))
			})
		}
		if f.PR != nil && f.PR.State == "MERGED" && f.Head != f.PR.HeadRefOid {
			// Why: a merged PR is this worktree's only when its commits are the PR's.
			switch {
			case f.AheadUnknown || f.Ahead == 0 || !commitExists(repo, f.PR.HeadRefOid):
				// With no commit of its own, its tip is only in the default branch: the
				// name may have been used again for work that starts now. And when the
				// PR's last commit is not in this repository, nothing can be told.
				f.PR = nil
			default:
				// A squash-merged branch is usually deleted from the remote, so its own
				// commits look unpushed; only commits beyond the PR's head are at risk.
				if n, err := gitx.Git(wt.Path, "rev-list", "--count", "HEAD", "--not", f.PR.HeadRefOid, "--remotes"); err == nil {
					f.AfterPR = atoiOr0(n)
				} else {
					f.AfterPR = f.Unpushed
				}
				// Commits after the PR that were never pushed keep it: they are what the
				// user is told about. Pushed ones that are in neither the PR nor the
				// default branch are other work under a name used again.
				if f.AfterPR == 0 {
					if n, err := gitx.Git(wt.Path, "rev-list", "--count", "HEAD", "--not", f.PR.HeadRefOid, base); err != nil || atoiOr0(n) > 0 {
						f.PR = nil
					}
				}
			}
		}
		f.InUseBy = procs.inside(wt.Path)
		f.LastActive = lastActive(wt.Path)
		facts = append(facts, f)

		verdict, code, reason := decideWorktree(f, time.Now(), opts.MinIdle)
		// Why: what a scan saw can be minutes old by the time the item goes, so only what
		// can't be read again is kept from it: whether it was judged safe, and whether git
		// could count its changes at all.
		judgedSafe := verdict == Remove
		// Why: like a finished task, a worktree whose work is merged takes its branch
		// with it; a REVIEW one keeps it, since the branch is where its commits live.
		deleteBranch := verdict == Remove && wt.Branch != "" && !opts.KeepBranches && !longLived
		it := &Item{
			Category: CatWorktree, Name: filepath.Base(wt.Path), Path: wt.Path,
			Verdict: verdict, ReasonCode: code, Reason: reason,
			Details: worktreeDetails(f), taskKey: wt.Path, repo: repo, head: wt.Head,
		}
		if deleteBranch {
			it.Details.DeletesBranch = true
		}
		it.remove = func() error {
			ref, err := removeWorktree(repo, wt, judgedSafe)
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
	return items, facts, true
}

// isAncestor tells whether commit a is b or one of its ancestors.
func isAncestor(repo, a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	_, err := gitx.Git(repo, "merge-base", "--is-ancestor", a, b)
	return err == nil
}

// What a backup keeps of the files git ignores. Why: the ones worth keeping are few
// and small (.env, local.properties, a keystore); what fills the disk is ignored too,
// and saving it would undo the cleaning. A repository that ignores *.o beside its
// sources has thousands of them.
const (
	maxIgnoredBackup      = 1 << 20 // one file
	maxIgnoredBackupTotal = 8 << 20 // all of them
	maxIgnoredBackupFiles = 200
)

// removeWorktree deletes a worktree as it is now, not as the scan saw it. Uncommitted
// work, and the small files git ignores, are first saved as a commit under
// refs/mobclean/, so `mobclean restore` brings them back. It refuses a worktree whose
// commit moved since the scan, one locked since, one whose changes git can't read, and
// one judged safe that has uncommitted work now: what the user agreed to remove is no
// longer what is there, or can't be saved. It returns the backup ref, "" when there was
// nothing to save.
func removeWorktree(repo string, wt Worktree, judgedSafe bool) (ref string, err error) {
	if head, err := gitx.Git(wt.Path, "rev-parse", "HEAD"); err == nil && wt.Head != "" && strings.TrimSpace(head) != wt.Head {
		return "", errors.New("it has a new commit since the scan; scan again")
	}
	// Before the backup, so a removal git would refuse leaves no copy behind.
	if out, err := gitx.Git(repo, "worktree", "list", "--porcelain"); err == nil {
		for _, now := range parseWorktrees(out) {
			if now.Path == wt.Path && now.Locked {
				return "", errors.New("it was locked since the scan (git worktree unlock)")
			}
		}
	}
	dirty, ignored, err := worktreeChanges(wt.Path)
	switch {
	case err != nil:
		// Why: with no status there is no telling what a backup would miss.
		return "", fmt.Errorf("git can't read its uncommitted work, so it can't be saved first (%s); remove it yourself with git worktree remove --force", firstLine(err))
	case dirty && judgedSafe:
		return "", errors.New("it has uncommitted work since the scan; scan again")
	}
	if dirty || len(ignored) > 0 {
		if ref, err = backupWorktree(wt, ignored); err != nil {
			return "", fmt.Errorf("backing up uncommitted work: %w", err)
		}
	}
	// One --force: it removes a worktree with changes, which are saved by now, and
	// leaves one locked meanwhile. The copy stays when it fails: git may have deleted
	// part of the folder before it stopped.
	if _, err := gitx.GitShielded(repo, "worktree", "remove", "--force", wt.Path); err != nil {
		return ref, err
	}
	_, err = gitx.GitShielded(repo, "worktree", "prune")
	return ref, err
}

// worktreeChanges reads, now, whether a worktree has uncommitted work, and which of
// the files git ignores are small and few enough to save. A whole ignored folder
// (build/, node_modules/) is listed by git as one entry and is never saved.
func worktreeChanges(path string) (dirty bool, ignored []string, err error) {
	// Why v2: every entry starts with its kind ("1", "2", "u", "?", "!"), never with a
	// space, so gitx trimming the output loses nothing. The short format starts an
	// unstaged change with a space. The two modes are named because the user's
	// status.showUntrackedFiles changes them: "all" lists every file inside an ignored
	// folder, and "no" hides untracked files, which would then be deleted unsaved.
	out, err := gitx.Git(path, "status", "--porcelain=v2", "-z", "--untracked-files=normal", "--ignored=traditional")
	if err != nil {
		return false, nil, err
	}
	var total int64
	entries := strings.Split(out, "\x00")
	for i := 0; i < len(entries); i++ {
		e := entries[i]
		switch {
		case e == "", strings.HasPrefix(e, "# "):
			// A header, which status.showStash and others turn on.
		case strings.HasPrefix(e, "! "):
			name := e[2:]
			st, err := os.Lstat(filepath.Join(path, name))
			if err != nil || !st.Mode().IsRegular() || st.Size() > maxIgnoredBackup ||
				len(ignored) >= maxIgnoredBackupFiles || total+st.Size() > maxIgnoredBackupTotal {
				continue
			}
			total += st.Size()
			ignored = append(ignored, name)
		case strings.HasPrefix(e, "2 "):
			dirty = true
			i++ // the name it was renamed or copied from
		default:
			dirty = true
		}
	}
	return dirty, ignored, nil
}

func backupWorktree(wt Worktree, ignored []string) (string, error) {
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
	if len(ignored) > 0 {
		// From a file, as names: an argument list has a limit, and a name can hold what
		// a pathspec reads as a pattern ("*.cfg", "data[1].env", a leading ":").
		list, err := os.CreateTemp("", "mobclean-ignored-*")
		if err != nil {
			return "", err
		}
		defer os.Remove(list.Name())
		_, werr := list.WriteString(strings.Join(ignored, "\x00") + "\x00")
		if cerr := list.Close(); werr != nil || cerr != nil {
			return "", errors.Join(werr, cerr)
		}
		if _, err := gitx.RunShielded(wt.Path, env, "git", "--literal-pathspecs", "add", "-f",
			"--pathspec-from-file="+list.Name(), "--pathspec-file-nul"); err != nil {
			return "", err
		}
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
