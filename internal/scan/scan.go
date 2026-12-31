// Package scan finds what AI coding agents left on the disk and decides, item
// by item, whether it can go.
package scan

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
	"github.com/PierreVieira/mobclean/internal/progress"
)

// Phases of a scan, as progress events name them, in the order they run.
// fetch, pull_requests, worktrees and leftovers run once per repository.
const (
	PhaseProcesses    = "processes"
	PhaseFetch        = "fetch"
	PhasePullRequests = "pull_requests"
	PhaseBranches     = "branches"
	PhaseWorktrees    = "worktrees"
	PhaseLeftovers    = "leftovers"
	PhaseEmulators    = "emulators"
	PhaseSimulators   = "simulators"
	PhaseDerivedData  = "deriveddata"
	PhaseXcode        = "xcode"
	PhaseToolchain    = "toolchain"
	PhaseBuildCaches  = "build_caches"
	PhaseAgentData    = "agent_data"
	// PhaseHistory gives the items their ids, keeps the devices the user
	// recreated, and links each task's items.
	PhaseHistory = "history"
	PhaseMeasure = "measure"
	// PhaseClean is the removal itself: the phase of clean_* and item_* events.
	PhaseClean = "clean"
	// PhaseSettle is clean waiting for macOS to free the space.
	PhaseSettle = "settle"
)

// Phases lists every phase, for the contract test and the docs.
var Phases = []string{PhaseProcesses, PhaseFetch, PhasePullRequests, PhaseBranches, PhaseWorktrees, PhaseLeftovers,
	PhaseEmulators, PhaseSimulators, PhaseDerivedData, PhaseXcode, PhaseToolchain, PhaseBuildCaches, PhaseAgentData, PhaseHistory, PhaseMeasure, PhaseClean, PhaseSettle}

// Options are what the command line can change.
type Options struct {
	Repos          []string
	ScanDirs       []string
	WorktreeDirs   []string
	DevicePrefixes []string
	MinIdle        time.Duration
	SimIdle        time.Duration
	PRLimit        int
	All            bool
	KeepBranches   bool
	// NoBranches leaves the branches with no worktree out of the scan.
	NoBranches bool
	// BranchIdle lists a branch with no PR for review once untouched this
	// long; 0 never does.
	BranchIdle time.Duration
	// tasksUnread says why the tasks of a prefixed device can't be told, "" when they
	// can. All sets it.
	tasksUnread string
	// AlwaysKeep are the patterns of branches never to suggest.
	AlwaysKeep []string
	NoFetch    bool
	NoDiscover bool
	// FetchTimeout limits each git fetch; 0 means no limit.
	FetchTimeout time.Duration
	// Progress, when not nil, receives what the scan is doing as it goes.
	Progress *progress.Reporter
	// Context, when not nil, stops the scan once it is done: the commands that
	// can take long (git fetch, gh, simctl, Spotlight, lsof) at once, the rest
	// at the next step or worktree. All then returns what it had, which is not
	// a whole scan.
	Context context.Context
}

// stopped tells whether the scan's context is done.
func (o Options) stopped() bool { return o.Context != nil && o.Context.Err() != nil }

// DefaultOptions are the defaults of the command line's flags, and of mobclean mcp.
func DefaultOptions() Options {
	return Options{MinIdle: 24 * time.Hour, SimIdle: 30 * 24 * time.Hour, FetchTimeout: 60 * time.Second,
		PRLimit: 500, BranchIdle: DefaultBranchIdle, AlwaysKeep: DefaultAlwaysKeep}
}

// repoRoot is the main folder of the repository dir is in (for a linked
// worktree, the repository's, not the worktree's).
func repoRoot(dir string) (string, error) {
	top, err := gitx.Git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
	if err != nil {
		return "", err
	}
	return filepath.Dir(top), nil
}

// hasRemote tells whether the repository has any remote; true when git can't tell.
func hasRemote(repo string) bool {
	out, err := gitx.Git(repo, "remote")
	return err != nil || out != ""
}

// NotRepositories are the --repo folders that are in no git repository: ResolveRepos
// leaves them out.
func NotRepositories(opts Options) []string {
	var missing []string
	for _, r := range opts.Repos {
		if _, err := repoRoot(r); err != nil {
			missing = append(missing, r)
		}
	}
	return missing
}

// ResolveRepos turns --repo and --scan-dir into repository roots; with
// neither, it is the repository of the current folder.
func ResolveRepos(opts Options) []string {
	var repos []string
	seen := map[string]bool{}
	add := func(dir string) {
		root, err := repoRoot(dir)
		if err != nil {
			return
		}
		if !seen[root] {
			seen[root] = true
			repos = append(repos, root)
		}
	}
	for _, r := range opts.Repos {
		add(r)
	}
	home, _ := os.UserHomeDir()
	home = filepath.Clean(home)
	if real, err := filepath.EvalSymlinks(home); err == nil {
		home = real
	}
	for _, d := range opts.ScanDirs {
		// Why: "." and a symlinked home must still be seen as the home folder.
		if abs, err := filepath.Abs(d); err == nil {
			d = abs
		}
		if real, err := filepath.EvalSymlinks(d); err == nil {
			d = real
		}
		// A folder that is itself a repository, such as a home folder under git,
		// only has the repositories directly inside it looked for, as before.
		_, err := os.Stat(filepath.Join(d, ".git"))
		findRepos(d, home, err != nil, opts.stopped, add)
	}
	if len(opts.Repos) == 0 && len(opts.ScanDirs) == 0 {
		add(".")
	}
	return repos
}

// findRepos calls add for every repository under dir, at any depth, or only
// directly inside it when deep is false. It does not look inside a repository,
// a linked worktree or a submodule (their .git is a file), in hidden folders, in
// node_modules, in app and photo library bundles or in the home folder's
// Library. A symlink is followed only when it is a repository: following the
// others could go round in circles. It gives up once stopped says so.
func findRepos(dir, home string, deep bool, stopped func() bool, add func(string)) {
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if stopped() {
			return
		}
		if !e.IsDir() && e.Type()&os.ModeSymlink == 0 {
			continue
		}
		p := filepath.Join(dir, e.Name())
		if st, err := os.Stat(filepath.Join(p, ".git")); err == nil {
			if st.IsDir() {
				add(p)
			}
			continue
		}
		name := e.Name()
		skip := strings.HasPrefix(name, ".") || name == "node_modules" || strings.HasSuffix(name, ".app") ||
			strings.HasSuffix(name, ".photoslibrary") || (name == "Library" && dir == home)
		if deep && e.IsDir() && !skip {
			findRepos(p, home, deep, stopped, add)
		}
	}
}

// All scans the repositories and the machine-wide folders, and says what it
// could not read. With opts.Progress, each step writes phase_start and
// phase_end events.
func All(repos []string, opts Options) ([]*Item, []Problem) {
	var probs problems
	rep := opts.Progress
	end := rep.Phase(PhaseProcesses, "", nil)
	procs := loadProcesses(opts.Context)
	end(0)
	tasks := TaskIndex{}
	var items []*Item
	// step runs one phase and adds what it found.
	step := func(phase, repo string, find func() []*Item) {
		if opts.stopped() {
			return
		}
		end := rep.Phase(phase, repo, nil)
		found := find()
		items = append(items, found...)
		end(len(found))
	}
	worktreeDirs := append([]string{".claude/worktrees", ".worktrees"}, opts.WorktreeDirs...)
	// withBranches adds the branches to the categories a problem affects.
	withBranches := func(cats ...Category) []Category {
		if opts.NoBranches {
			return cats
		}
		return append(cats, CatBranch)
	}
	if !opts.NoFetch {
		for _, p := range fetchAll(repos, opts) {
			p.Categories = withBranches(p.Categories...)
			probs.add(p)
		}
	}
	devices := withBranches(CatWorktree, CatAVD, CatSimulator)
	// tasksUnread: why the tasks are not all known, "" when they are. The first cause
	// found stays.
	tasksUnread := ""
	unread := func(why string) {
		if tasksUnread == "" {
			tasksUnread = why
		}
	}
	if len(repos) == 0 {
		unread("no repository was scanned")
	}
	for _, r := range NotRepositories(opts) {
		unread("a --repo is not a git repository, and was not scanned")
		probs.add(Problem{Code: ProblemRepoNotFound, Repo: r, Categories: devices,
			Message: fmt.Sprintf("--repo %s is not a git repository: it is not scanned, and devices named after its tasks wait for review", r)})
	}
	if len(repos) > 0 && !gitx.HasCommand("gh") {
		probs.add(Problem{Code: ProblemGHMissing, Categories: devices,
			Message: "no pull requests read: gh is not installed (brew install gh, then gh auth login); squash-merged worktrees and branches show as REVIEW"})
	}
	for _, repo := range repos {
		if opts.stopped() {
			break
		}
		end := rep.Phase(PhasePullRequests, repo, nil)
		prs := loadPRs(opts.Context, repo, opts.PRLimit)
		end(0)
		// Why: a repository with no remote has no pull requests to miss.
		if !prs.ok && hasRemote(repo) {
			unread("the pull requests could not be read")
		}
		switch {
		case prs.missing:
			// Said once above, for the whole Mac.
		case !prs.ok:
			probs.add(Problem{Code: ProblemGHUnavailable, Repo: repo, Categories: devices,
				Message: fmt.Sprintf("no pull requests read for %s (%s): gh is signed out, offline, or the repository has no GitHub remote; squash-merged worktrees and branches show as REVIEW", repo, firstLine(prs.err))})
		}
		step(PhaseBranches, repo, func() []*Item {
			tasks.addPRs(prs)
			if !tasks.addBranches(repo) {
				unread("git could not list a repository's branches")
			}
			if opts.NoBranches {
				return nil
			}
			found, err := scanBranches(repo, prs, opts, time.Now())
			if err != nil {
				probs.add(Problem{Code: ProblemBranchesFailed, Repo: repo, Categories: []Category{CatBranch},
					Message: fmt.Sprintf("git could not list the branches of %s (%s): none of them is listed", repo, firstLine(err))})
			}
			return found
		})
		step(PhaseWorktrees, repo, func() []*Item {
			wtItems, facts, listed := scanWorktrees(repo, prs, procs, opts)
			if !listed && !opts.stopped() {
				unread("git could not list a repository's worktrees")
				probs.add(Problem{Code: ProblemWorktreesFailed, Repo: repo, Categories: []Category{CatWorktree, CatAVD, CatSimulator},
					Message: fmt.Sprintf("git could not list the worktrees of %s: none of them is listed, and devices named after its tasks wait for review", repo)})
			}
			for _, f := range facts {
				tasks.addWorktree(f, verdictFor(wtItems, f.Path))
			}
			for _, it := range wtItems {
				if it.ReasonCode == CodeWorktreeGone {
					tasks.addGoneWorktree(it.Path, it.Details.Branch)
				}
			}
			return wtItems
		})
		step(PhaseLeftovers, repo, func() []*Item { return scanLeftovers(repo, worktreeDirs) })
	}
	opts.tasksUnread = tasksUnread
	step(PhaseEmulators, "", func() []*Item { return scanAVDs(tasks, procs, opts) })
	now := time.Now()
	var sims []simDevice
	step(PhaseSimulators, "", func() []*Item {
		var err error
		if sims, err = readSimulators(opts.Context); err != nil {
			probs.add(Problem{Code: ProblemSimctlFailed, Categories: []Category{CatSimulator, CatXcode},
				Message: fmt.Sprintf("simctl failed (%s): simulators and simulator runtimes are not listed; if the Xcode license is not accepted, run sudo xcodebuild -license", firstLine(err))})
		}
		return scanSimulators(sims, tasks, opts, now)
	})
	step(PhaseDerivedData, "", func() []*Item { return scanDerivedData(procs) })
	step(PhaseXcode, "", func() []*Item { return scanXcode(opts.Context, procs, sims, now) })
	step(PhaseToolchain, "", func() []*Item { return scanToolchain(repos, procs, opts, now, probs.add) })
	step(PhaseBuildCaches, "", func() []*Item { return scanBuildCaches(procs, items) })
	step(PhaseAgentData, "", scanAgentData)
	if opts.stopped() {
		return items, probs.list
	}
	end = rep.Phase(PhaseHistory, "", nil)
	defer func() { end(len(items)) }()
	for _, it := range items {
		if it.ID == "" { // a branch has its own: it is no file
			it.ID = itemID(it.Category, it.Path, inodeOf(it.Path))
		}
	}
	recs, err := ReadHistory()
	keepRecreated(items, recs)
	if err != nil {
		probs.add(Problem{Code: ProblemHistoryUnreadable, Categories: []Category{CatAVD, CatSimulator},
			Message: fmt.Sprintf("mobclean history unreadable (%v): emulators and simulators that would be removed wait for review", err)})
		distrustDevices(items)
	}
	SetRecreateCommands(items)
	linkTasks(items)
	sortByCategory(items)
	if probs.list == nil {
		probs.list = []Problem{}
	}
	return items, probs.list
}

// fetchAll fetches the repositories a few at a time, so unreachable remotes
// cost about one timeout, not one each. It returns their problems in the
// order of repos.
func fetchAll(repos []string, opts Options) []Problem {
	found := make([]*Problem, len(repos))
	var wg sync.WaitGroup
	sem := make(chan struct{}, 4)
	for i, repo := range repos {
		wg.Add(1)
		go func(i int, repo string) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			if opts.stopped() {
				return
			}
			end := opts.Progress.Phase(PhaseFetch, repo, nil)
			found[i] = fetch(opts.Context, repo, opts.FetchTimeout)
			end(0)
		}(i, repo)
	}
	wg.Wait()
	var out []Problem
	for _, p := range found {
		if p != nil {
			out = append(out, *p)
		}
	}
	return out
}

// fetch runs git fetch --prune in repo, stopped after timeout (0: no limit).
// It returns the problem when the fetch timed out or failed. A repository with no
// origin remote has nothing to fetch: it is decided from its local refs, and that
// is no problem. That is asked only when the fetch fails, so a repository with an
// origin costs one git process, as before.
func fetch(ctx context.Context, repo string, timeout time.Duration) *Problem {
	_, err := gitx.RunContext(ctx, repo, timeout, "git", "fetch", "--quiet", "--prune", "origin")
	switch {
	case errors.Is(err, gitx.ErrTimeout):
		return &Problem{Code: ProblemFetchTimeout, Repo: repo, Categories: []Category{CatWorktree},
			Message: fmt.Sprintf("git fetch of %s took more than %s and was skipped: worktrees and branches are decided from what was fetched before (--fetch-timeout)", repo, timeout)}
	case err != nil:
		if noOrigin(ctx, repo, timeout) {
			return nil
		}
		return &Problem{Code: ProblemFetchFailed, Repo: repo, Categories: []Category{CatWorktree},
			Message: fmt.Sprintf("git fetch of %s failed (%s): worktrees and branches are decided from what was fetched before", repo, firstLine(err))}
	}
	return nil
}

// noOrigin reports whether git lists repo's remotes and origin isn't one of them.
// When git can't list them (a broken config, an unreadable repository), it says
// false, so the fetch's failure is reported.
func noOrigin(ctx context.Context, repo string, timeout time.Duration) bool {
	out, err := gitx.RunContext(ctx, repo, timeout, "git", "remote")
	if err != nil {
		return false
	}
	for _, name := range strings.Fields(out) {
		if name == "origin" {
			return false
		}
	}
	return true
}

// sortByCategory puts the items in CategoryOrder, keeping the order they were
// found in within a category: with several repositories, worktrees of each
// repository are found in turn with its leftover folders.
func sortByCategory(items []*Item) {
	rank := map[Category]int{}
	for i, c := range CategoryOrder {
		rank[c] = i
	}
	sort.SliceStable(items, func(i, j int) bool { return rank[items[i].Category] < rank[items[j].Category] })
}

func verdictFor(items []*Item, path string) Verdict {
	for _, it := range items {
		if it.Path == path {
			return it.Verdict
		}
	}
	return Keep
}

// Filter keeps the items whose name or path contains match.
func Filter(items []*Item, match string) []*Item {
	var out []*Item
	for _, it := range items {
		if strings.Contains(it.Name, match) || strings.Contains(it.Path, match) {
			out = append(out, it)
		}
	}
	return out
}

// measuringEvery is how often a measuring event says what was counted so far.
const measuringEvery = 250 * time.Millisecond

// Measure fills in what removing each item alone frees, a few at a time.
// Unlike du, blocks shared with an APFS clone outside the item do not count.
// Items whose size is already known (simulators and runtimes, from simctl)
// keep it, and branches take none. rep, when not nil, gets a measured event per
// item and, while a big one is read, measuring events with what was counted so far.
func Measure(items []*Item, rep *progress.Reporter) { MeasureUntil(context.Background(), items, rep) }

// MeasureUntil is Measure that stops, leaving sizes unknown, once ctx is done.
func MeasureUntil(ctx context.Context, items []*Item, rep *progress.Reporter) {
	measure(ctx, items, rep, measuringEvery)
}

// measure is MeasureUntil with how often it says what was counted so far.
func measure(ctx context.Context, items []*Item, rep *progress.Reporter, every time.Duration) {
	var todo []*Item
	var known int64
	for _, it := range items {
		// Why: a branch's path is its whole repository.
		if it.Bytes == 0 && it.Category != CatBranch {
			todo = append(todo, it)
		}
		known += it.Bytes
	}
	end := rep.PhaseOf(progress.Event{Phase: PhaseMeasure, Total: progress.Int(len(todo)), KnownBytes: progress.Int64(known)})
	var wg sync.WaitGroup
	// Why: mu makes done and counted go up in the order events are written.
	var mu sync.Mutex
	done := 0
	var counted atomic.Int64
	// said is the count the last event gave, under mu.
	var said int64
	emit := func(e progress.Event) {
		said = counted.Load()
		e.Phase, e.Done, e.Total = PhaseMeasure, progress.Int(done), progress.Int(len(todo))
		e.CountedBytes = progress.Int64(said)
		rep.Emit(e)
	}
	stop, ticking := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(ticking)
		if rep == nil {
			return
		}
		t := time.NewTicker(every)
		defer t.Stop()
		for {
			select {
			case <-stop:
				return
			case <-t.C:
				mu.Lock()
				// Why: a measured event may have just said it.
				if counted.Load() != said {
					emit(progress.Event{Event: progress.Measuring})
				}
				mu.Unlock()
			}
		}
	}()
	sem := make(chan struct{}, 8)
	for _, it := range todo {
		wg.Add(1)
		go func(it *Item) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			if ctx.Err() != nil {
				return
			}
			u := measureUsage(ctx, it.Path, it.spare, &counted)
			it.Bytes = freedTogether(u)
			// Why: a clone or hard link whose every copy is in the item only counts now.
			counted.Add(max(0, it.Bytes-u.own))
			if it.Verdict != Keep {
				// Why: only items that may be removed are added up together.
				it.usage = u
			}
			if rep == nil {
				return
			}
			mu.Lock()
			done++
			emit(progress.Event{Event: progress.Measured, ID: it.ID, Name: it.Name, Bytes: progress.Int64(it.Bytes)})
			mu.Unlock()
		}(it)
	}
	wg.Wait()
	close(stop)
	<-ticking
	end(len(todo))
}
