package scan

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// DefaultAlwaysKeep are the branches kept when no --always-keep is given.
var DefaultAlwaysKeep = []string{"main", "develop", "release/*"}

// DefaultBranchIdle is how long a branch with no PR goes untouched before it
// is listed for review.
const DefaultBranchIdle = 90 * 24 * time.Hour

// BranchFacts is what a branch's verdict is decided from.
type BranchFacts struct {
	Name         string
	Head         string    // its commit
	HeadDate     time.Time // when that commit was made
	LastActive   time.Time // last commit, or last time the branch moved
	Base         string    // e.g. origin/main; empty when none was found
	Default      bool      // it is the default branch
	KeepPattern  string    // the always-keep pattern it matches
	CheckedOutIn string    // the worktree that has it checked out
	PR           *PR       // its PR, if any
	PRsRead      bool      // the repository's pull requests could be read
	Ahead        int       // commits not in Base
	AfterPR      int       // commits in neither the merged PR's head nor Base
	OnlyLocal    int       // commits on no remote, nor in its PR or Base
	OnRemote     *bool     // origin still has a branch of this name; nil: no origin
	// What git could not tell. A branch with any of the first two set is never REMOVE.
	AheadUnknown, StateUnknown, OnlyLocalUnknown bool
	// AfterPRUnknown: the merged PR's last commit is not in this repository.
	AfterPRUnknown bool
}

// decideBranch decides for a local branch with no worktree of its own. Age
// alone never removes one, and neither does anything git could not read.
func decideBranch(f BranchFacts, now time.Time, minIdle, branchIdle time.Duration) (Verdict, ReasonCode, string) {
	switch {
	case f.CheckedOutIn != "":
		return Keep, CodeCheckedOut, "checked out in " + f.CheckedOutIn
	case f.Default:
		return Keep, CodeDefaultBranch, "the default branch"
	case f.KeepPattern != "":
		return Keep, CodeAlwaysKeep, "always kept (" + f.KeepPattern + ")"
	case f.PR != nil && f.PR.State == "OPEN":
		return Keep, CodePROpen, fmt.Sprintf("PR #%d open", f.PR.Number)
	}

	unknown := f.AheadUnknown || f.StateUnknown
	merged := f.PR != nil && f.PR.State == "MERGED"
	// Why: a tip that is only in the default branch is not proof the branch is
	// the PR's: its name may have been used again for work that starts now.
	if !unknown && merged && (f.Head == f.PR.HeadRefOid || (f.Ahead > 0 && !f.AfterPRUnknown && f.AfterPR == 0)) {
		return Remove, CodePRMerged, fmt.Sprintf("PR #%d merged", f.PR.Number)
	}
	idle := now.Sub(f.LastActive)
	if idle < minIdle {
		if !f.AheadUnknown && f.Ahead == 0 {
			return Keep, CodeNoCommitsActive, fmt.Sprintf("no commits yet, active %s ago", roundDuration(idle))
		}
		return Keep, CodeBranchActive, fmt.Sprintf("active %s ago", roundDuration(idle))
	}
	switch {
	case unknown && f.Base == "":
		return Review, CodeGitUnreadable, "git could not count its commits: no default branch found (origin/HEAD, main or master)"
	case unknown:
		return Review, CodeGitUnreadable, "git could not read its commits or whether it is checked out"
	case f.Ahead == 0:
		return Remove, CodeNoCommitsIdle, "no commits beyond " + f.Base
	case merged && f.AfterPRUnknown:
		return Review, CodeMergeUnverified, fmt.Sprintf("PR #%d merged, but its last commit is not in this repository: commits made after it can't be ruled out", f.PR.Number)
	case merged:
		return Review, CodeCommitsAfterMerge, fmt.Sprintf("PR #%d merged, but %d commit(s) came after it", f.PR.Number, f.AfterPR)
	case f.PR != nil:
		return Review, CodePRClosed, fmt.Sprintf("PR #%d closed without merging", f.PR.Number)
	case !f.PRsRead:
		return Review, CodeMergeUnknown, fmt.Sprintf("%d commit(s) beyond %s; without GitHub, mobclean can't tell whether they were squash merged", f.Ahead, f.Base)
	case branchIdle > 0 && idle >= branchIdle:
		return Review, CodeNoPRIdle, fmt.Sprintf("no PR, untouched for %s", roundDuration(idle))
	default:
		return Keep, CodeNoPRRecent, fmt.Sprintf("no PR, last active %s ago", roundDuration(idle))
	}
}

// branchDetails are the facts decideBranch used.
func branchDetails(repo string, f BranchFacts) Details {
	d := Details{Repo: repo, Branch: f.Name, Head: f.Head, HeadDate: timePtr(f.HeadDate), LastActive: timePtr(f.LastActive),
		PR: prDetails(f.PR), OnRemote: f.OnRemote, Worktree: f.CheckedOutIn}
	if !f.AheadUnknown {
		d.CommitsAhead = intPtr(f.Ahead)
	}
	if !f.OnlyLocalUnknown {
		d.OnlyLocal = intPtr(f.OnlyLocal)
	}
	if f.PR != nil && f.PR.State == "MERGED" && !f.AfterPRUnknown {
		d.CommitsAfterMerge = intPtr(f.AfterPR)
	}
	return d
}

// keepRule is an always-keep pattern, ready to match.
type keepRule struct {
	pattern string
	re      *regexp.Regexp
}

// keepRules reads the patterns. In one, * stands for any text, "/" included
// (release/* also keeps release/2.0/hotfix), and ? for one character.
func keepRules(patterns []string) []keepRule {
	var rules []keepRule
	for _, p := range patterns {
		if p = strings.TrimSpace(p); p == "" {
			continue
		}
		re := strings.NewReplacer(`\*`, ".*", `\?`, ".").Replace(regexp.QuoteMeta(p))
		rules = append(rules, keepRule{p, regexp.MustCompile("^(?:" + re + ")$")})
	}
	return rules
}

// matchKeep is the first pattern the branch matches, or "".
func matchKeep(rules []keepRule, branch string) string {
	for _, r := range rules {
		if r.re.MatchString(branch) {
			return r.pattern
		}
	}
	return ""
}

// branchID depends on the repository and the branch's name, not on its
// commit, so a branch that moved is still found and said to have moved.
func branchID(repo, branch string) string {
	return itemID(CatBranch, repo+"\x00refs/heads/"+branch, 0)
}

// fullBase is the default branch as a full ref, refs/remotes/origin/main, so
// a local branch or a tag with the same short name can't stand in for it.
// Empty when there is none.
func fullBase(repo string) string {
	candidates := []string{"refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"}
	if ref, err := gitx.Git(repo, "symbolic-ref", "refs/remotes/origin/HEAD"); err == nil && ref != "" {
		candidates = append([]string{ref}, candidates...)
	}
	for _, ref := range candidates {
		if commitExists(repo, ref) {
			return ref
		}
	}
	return ""
}

func shortRef(ref string) string {
	return strings.TrimPrefix(strings.TrimPrefix(ref, "refs/remotes/"), "refs/heads/")
}

// occupiedBranches maps each branch a worktree holds to that worktree: checked
// out, or being rebased or bisected there (HEAD is detached meanwhile, but git
// will come back to the branch).
func occupiedBranches(repo string) (map[string]string, error) {
	out, err := gitx.Git(repo, "worktree", "list", "--porcelain")
	if err != nil {
		return nil, err
	}
	held := map[string]string{}
	for _, wt := range parseWorktrees(out) {
		if wt.Branch != "" {
			held[wt.Branch] = wt.Path
		}
	}
	common, err := gitx.Git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir")
	if err != nil {
		return nil, err
	}
	dirs := map[string]string{common: repo}
	entries, err := os.ReadDir(filepath.Join(common, "worktrees"))
	if err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	for _, e := range entries {
		dir := filepath.Join(common, "worktrees", e.Name())
		path := e.Name()
		if b, err := os.ReadFile(filepath.Join(dir, "gitdir")); err == nil {
			path = filepath.Dir(strings.TrimSpace(string(b)))
		}
		dirs[dir] = path
	}
	for dir, path := range dirs {
		for _, file := range []string{"rebase-merge/head-name", "rebase-apply/head-name", "rebase-merge/update-refs", "BISECT_START"} {
			b, err := os.ReadFile(filepath.Join(dir, file))
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			if err != nil {
				return nil, err
			}
			for _, line := range strings.Split(string(b), "\n") {
				line = strings.TrimSpace(line)
				name, isRef := strings.CutPrefix(line, "refs/heads/")
				// BISECT_START holds the short name; the others, full refs.
				if line == "" || (!isRef && file != "BISECT_START") {
					continue
				}
				if _, seen := held[name]; !seen {
					held[name] = path
				}
			}
		}
	}
	return held, nil
}

// branchMoved is when the branch last moved, from its reflog: zero when it
// has none (git drops old entries), an error when git could not read it.
func branchMoved(repo, branch string) (time.Time, error) {
	out, err := gitx.Git(repo, "log", "-g", "-1", "--date=unix", "--format=%gd", "refs/heads/"+branch, "--")
	if err != nil || out == "" {
		return time.Time{}, err
	}
	i := strings.LastIndex(out, "@{")
	if i < 0 {
		return time.Time{}, fmt.Errorf("unexpected reflog entry %q", out)
	}
	sec, err := strconv.ParseInt(strings.TrimSuffix(out[i+2:], "}"), 10, 64)
	if err != nil {
		return time.Time{}, err
	}
	return time.Unix(sec, 0), nil
}

// scanBranches reports the repository's local branches. One checked out in a
// linked worktree is covered by that worktree: it is listed only with
// opts.All, so clean --id can say where it is checked out.
func scanBranches(repo string, prs PRIndex, opts Options, now time.Time) ([]*Item, error) {
	refs, err := gitx.Git(repo, "for-each-ref", "--sort=-committerdate", "--format=%(refname) %(objectname) %(committerdate:unix) %(symref)", "refs/heads")
	if err != nil {
		return nil, err
	}
	held, heldErr := occupiedBranches(repo)
	base := fullBase(repo)
	var remote map[string]bool
	if !noOrigin(opts.Context, repo, 0) {
		out, err := gitx.Git(repo, "for-each-ref", "--format=%(refname)", "refs/remotes/origin")
		if err == nil {
			remote = map[string]bool{}
			for _, r := range strings.Fields(out) {
				remote[strings.TrimPrefix(r, "refs/remotes/origin/")] = true
			}
		}
	}

	rules := keepRules(opts.AlwaysKeep)
	var list []BranchFacts
	for _, line := range strings.Split(refs, "\n") {
		if opts.stopped() {
			break
		}
		fields := strings.Fields(line)
		// Why: a fourth field is a symbolic ref's target: an alias of another
		// branch, not work of its own.
		if len(fields) != 3 {
			continue
		}
		f := BranchFacts{Name: strings.TrimPrefix(fields[0], "refs/heads/"), Head: fields[1], Base: shortRef(base), PRsRead: prs.ok, StateUnknown: heldErr != nil}
		f.CheckedOutIn = held[f.Name]
		if f.CheckedOutIn != "" && realPath(f.CheckedOutIn) != realPath(repo) && !opts.All {
			continue
		}
		if sec, err := strconv.ParseInt(fields[2], 10, 64); err == nil {
			f.HeadDate = time.Unix(sec, 0)
			f.LastActive = f.HeadDate
		} else {
			f.StateUnknown = true
		}
		f.Default = base == "refs/heads/"+f.Name || base == "refs/remotes/origin/"+f.Name
		f.KeepPattern = matchKeep(rules, f.Name)
		if remote != nil {
			on := remote[f.Name]
			f.OnRemote = &on
		}
		list = append(list, f)
	}

	// Why: a few git commands per branch, and a repository can have hundreds.
	items := make([]*Item, len(list))
	var wg sync.WaitGroup
	sem := make(chan struct{}, 8)
	for i := range list {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			f := &list[i]
			readBranch(repo, base, prs, f)
			verdict, code, reason := decideBranch(*f, now, opts.MinIdle, opts.BranchIdle)
			it := &Item{ID: branchID(repo, f.Name), Category: CatBranch, Name: f.Name, Path: repo, Verdict: verdict, ReasonCode: code, Reason: reason,
				Details: branchDetails(repo, *f), repo: repo, head: f.Head}
			it.remove = func() error {
				ref, err := deleteBranch(repo, it.Name, it.head, time.Now())
				it.BackupRef = ref
				if err == nil {
					it.gitConfig = takeBranchConfig(repo, it.Name)
				}
				return err
			}
			items[i] = it
		}(i)
	}
	wg.Wait()
	return items, nil
}

// readBranch fills in the facts that take git commands of the branch's own.
func readBranch(repo, base string, prs PRIndex, f *BranchFacts) {
	count := func(args ...string) (int, bool) {
		out, err := gitx.Git(repo, append([]string{"rev-list", "--count", f.Head}, args...)...)
		if err != nil {
			return 0, true
		}
		n, err := strconv.Atoi(out)
		return n, err != nil
	}
	moved, err := branchMoved(repo, f.Name)
	if err != nil {
		f.StateUnknown = true
	}
	if moved.After(f.LastActive) {
		f.LastActive = moved
	}
	not := []string{"--not"}
	if base == "" {
		f.AheadUnknown = true
	} else {
		not = append(not, base)
		f.Ahead, f.AheadUnknown = count(not...)
	}

	f.PR = prs.forLocalBranch(f.Name, func(pr PR) bool {
		// Why: gh lists a PR by its head branch's name only, so one from
		// another fork may just share it. It is this branch's when one holds
		// the other's commits.
		contains := func(a, b string) bool {
			_, err := gitx.Git(repo, "merge-base", "--is-ancestor", b, a)
			return err == nil
		}
		return pr.HeadRefOid == f.Head || contains(f.Head, pr.HeadRefOid) ||
			(!f.AheadUnknown && f.Ahead > 0 && contains(pr.HeadRefOid, f.Head))
	})
	if f.PR != nil {
		known := f.PR.HeadRefOid != "" && commitExists(repo, f.PR.HeadRefOid)
		if known {
			not = append(not, f.PR.HeadRefOid)
		}
		if f.PR.State == "MERGED" {
			f.AfterPRUnknown = true
			if known && base != "" {
				f.AfterPR, f.AfterPRUnknown = count(not...)
			}
		}
	}
	f.OnlyLocal, f.OnlyLocalUnknown = count(append(not, "--remotes")...)
}

// SkipError is an item clean left alone because of what it found right before
// removing it. The rest of the batch goes on.
type SkipError struct{ Skip Skip }

func (e *SkipError) Error() string { return e.Skip.Reason }

func checkedOutSkip(path string) Skip {
	return Skip{ReasonCode: CodeCheckedOut, Worktree: path, Reason: "checked out in " + path}
}

func newCommitSkip(head string, date *time.Time) Skip {
	return Skip{ReasonCode: CodeNewCommit, Head: head, HeadDate: date, Reason: "it has a new commit since the scan: " + ShortHash(head)}
}

// commitDate is when a commit was made, nil when git can't say.
func commitDate(repo, hash string) *time.Time {
	out, err := gitx.Git(repo, "log", "-1", "--format=%ct", hash, "--")
	if err != nil {
		return nil
	}
	sec, err := strconv.ParseInt(out, 10, 64)
	if err != nil {
		return nil
	}
	return timePtr(time.Unix(sec, 0))
}

// ShortHash is a commit hash as people read it.
func ShortHash(h string) string {
	if len(h) > 9 {
		return h[:9]
	}
	return h
}

// refCommit is what a ref points at, "" when there is no such ref. An error
// means git could not read the repository.
func refCommit(repo, ref string) (string, error) {
	out, err := gitx.Git(repo, "for-each-ref", "--format=%(refname) %(objectname)", ref)
	// Why: the pattern feature also lists feature/a.
	for _, line := range strings.Split(out, "\n") {
		if name, commit, _ := strings.Cut(line, " "); name == ref {
			return commit, err
		}
	}
	return "", err
}

// branchConfig is the branch's own settings in the repository's config, such
// as its upstream, as key=value lines.
func branchConfig(repo, name string) []string {
	out, err := gitx.Git(repo, "config", "--local", "--null", "--get-regexp", `^branch\.`)
	if err != nil {
		return nil // none, or not readable
	}
	var lines []string
	for _, entry := range strings.Split(out, "\x00") {
		key, value, _ := strings.Cut(entry, "\n")
		if i := strings.LastIndex(key, "."); i > 0 && key[:i] == "branch."+name {
			lines = append(lines, key[i+1:]+"="+value)
		}
	}
	return lines
}

// takeBranchConfig removes a deleted branch's settings, as git branch -d
// does, so a new branch of that name does not inherit its upstream. It
// returns them, for restore.
func takeBranchConfig(repo, name string) []string {
	lines := branchConfig(repo, name)
	if len(lines) > 0 {
		_, _ = gitx.GitShielded(repo, "config", "--local", "--remove-section", "branch."+name)
	}
	return lines
}

// putBranchConfig gives a restored branch its settings back, unless it has some.
func putBranchConfig(repo, name string, lines []string) {
	if len(branchConfig(repo, name)) > 0 {
		return
	}
	for _, l := range lines {
		if key, value, ok := strings.Cut(l, "="); ok {
			_, _ = gitx.GitShielded(repo, "config", "--local", "--add", "branch."+name+"."+key, value)
		}
	}
}

// beforeRefDelete lets a test act between the last check and the deletion.
var beforeRefDelete = func() {}

// deleteBranch deletes a local branch that is still at head, after saving that
// commit under refs/mobclean/branches/, and returns the saved ref. The branch
// on GitHub is never touched. git deletes the ref only if it still holds head,
// so a commit made meanwhile is never lost; then, and when a worktree has the
// branch, it returns a *SkipError and changes nothing.
func deleteBranch(repo, name, head string, now time.Time) (string, error) {
	held, err := occupiedBranches(repo)
	if err != nil {
		return "", fmt.Errorf("can't tell whether it is checked out: %w", err)
	}
	if path := held[name]; path != "" {
		return "", &SkipError{checkedOutSkip(path)}
	}
	// moved is the skip for a branch no longer at head; nil when it still is.
	moved := func() error {
		at, err := refCommit(repo, "refs/heads/"+name)
		switch {
		case err != nil:
			return err
		case at == "":
			return &SkipError{Skip{ReasonCode: CodeNotFound, Reason: "not found: the branch is already gone"}}
		case at != head:
			return &SkipError{newCommitSkip(at, commitDate(repo, at))}
		}
		return nil
	}
	if err := moved(); err != nil {
		return "", err
	}
	ref, err := saveBranch(repo, name, head, now)
	if err != nil {
		return "", fmt.Errorf("saving its commit: %w", err)
	}
	discard := func() { _, _ = gitx.GitShielded(repo, "update-ref", "--no-deref", "-d", ref, head) }
	beforeRefDelete()
	if _, err := gitx.GitShielded(repo, "update-ref", "--no-deref", "-d", "refs/heads/"+name, head); err != nil {
		discard()
		if m := moved(); m != nil {
			return "", m
		}
		return "", err
	}
	// Why: git's plumbing does not mind a checked-out branch, so one checked
	// out since the check above is put back.
	held, err = occupiedBranches(repo)
	if path := held[name]; err == nil && path != "" {
		if _, err := gitx.GitShielded(repo, "update-ref", "refs/heads/"+name, head, zeroOf(head)); err != nil {
			return ref, fmt.Errorf("it was checked out in %s meanwhile and could not be put back (%s); its commit is saved at %s", path, firstLine(err), ref)
		}
		discard()
		return "", &SkipError{checkedOutSkip(path)}
	}
	return ref, nil
}

// zeroOf is git's "this ref must not exist", as long as the repository's hashes.
func zeroOf(head string) string { return strings.Repeat("0", len(head)) }

// SavedBranches is where deleted branches' commits are kept.
const SavedBranches = "refs/mobclean/branches/"

// saveBranch keeps head under a ref of its own, so git never collects it. The
// name holds the branch's id, which tells apart names that read alike
// (fix/a and fix-a), and the ref is only ever created, never moved: the same
// branch deleted twice in a second gets a second one.
func saveBranch(repo, name, head string, now time.Time) (string, error) {
	s := slug(name)
	if len(s) > 60 {
		s = strings.TrimSuffix(s[:60], "-")
	}
	if s != "" {
		s += "-"
	}
	stem := SavedBranches + s + branchID(repo, name) + "-" + now.Format("20060102-150405")
	for n := 1; ; n++ {
		ref := stem
		if n > 1 {
			ref += "-" + itoa(n)
		}
		_, err := gitx.GitShielded(repo, "update-ref", "-m", "mobclean: deleted branch "+name, ref, head, zeroOf(head))
		if err == nil {
			return ref, nil
		}
		if n == 100 || !commitExists(repo, ref) {
			return "", err
		}
	}
}
