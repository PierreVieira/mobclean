// Package scan finds what AI coding agents left on the disk and decides, item
// by item, whether it can go.
package scan

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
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
	PhaseEmulators, PhaseSimulators, PhaseDerivedData, PhaseXcode, PhaseToolchain, PhaseAgentData, PhaseHistory, PhaseMeasure, PhaseClean, PhaseSettle}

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
	NoFetch        bool
	NoDiscover     bool
	// Progress, when not nil, receives what the scan is doing as it goes.
	Progress *progress.Reporter
}

// ResolveRepos turns --repo and --scan-dir into repository roots; with
// neither, it is the repository of the current folder.
func ResolveRepos(opts Options) []string {
	var repos []string
	seen := map[string]bool{}
	add := func(dir string) {
		top, err := gitx.Git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
		if err != nil {
			return
		}
		root := filepath.Dir(top)
		if !seen[root] {
			seen[root] = true
			repos = append(repos, root)
		}
	}
	for _, r := range opts.Repos {
		add(r)
	}
	for _, d := range opts.ScanDirs {
		entries, _ := os.ReadDir(d)
		for _, e := range entries {
			p := filepath.Join(d, e.Name())
			if st, err := os.Stat(filepath.Join(p, ".git")); err == nil && st.IsDir() {
				add(p)
			}
		}
	}
	if len(opts.Repos) == 0 && len(opts.ScanDirs) == 0 {
		add(".")
	}
	return repos
}

// All scans the repositories and the machine-wide folders. With
// opts.Progress, each step writes phase_start and phase_end events.
func All(repos []string, opts Options) []*Item {
	rep := opts.Progress
	end := rep.Phase(PhaseProcesses, "", nil)
	procs := loadProcesses()
	end(0)
	tasks := TaskIndex{}
	var items []*Item
	// step runs one phase and adds what it found.
	step := func(phase, repo string, find func() []*Item) {
		end := rep.Phase(phase, repo, nil)
		found := find()
		items = append(items, found...)
		end(len(found))
	}
	worktreeDirs := append([]string{".claude/worktrees", ".worktrees"}, opts.WorktreeDirs...)
	for _, repo := range repos {
		if !opts.NoFetch {
			end := rep.Phase(PhaseFetch, repo, nil)
			_, _ = gitx.Git(repo, "fetch", "--quiet", "--prune", "origin")
			end(0)
		}
		end := rep.Phase(PhasePullRequests, repo, nil)
		prs := loadPRs(repo, opts.PRLimit)
		end(0)
		if !prs.ok {
			fmt.Fprintf(os.Stderr, "note: no pull requests read for %s (gh missing or signed out, or no GitHub remote): squash-merged worktrees show as REVIEW\n", repo)
		}
		end = rep.Phase(PhaseBranches, repo, nil)
		tasks.addPRs(prs)
		tasks.addBranches(repo)
		end(0)
		step(PhaseWorktrees, repo, func() []*Item {
			wtItems, facts := scanWorktrees(repo, prs, procs, opts)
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
	step(PhaseEmulators, "", func() []*Item { return scanAVDs(tasks, procs, opts) })
	now := time.Now()
	var sims []simDevice
	step(PhaseSimulators, "", func() []*Item {
		sims = loadSimulators()
		return scanSimulators(sims, tasks, opts, now)
	})
	step(PhaseDerivedData, "", func() []*Item { return scanDerivedData(opts) })
	step(PhaseXcode, "", func() []*Item { return scanXcode(procs, sims, now) })
	step(PhaseToolchain, "", func() []*Item { return scanToolchain(repos, procs, opts, now) })
	step(PhaseAgentData, "", scanAgentData)
	end = rep.Phase(PhaseHistory, "", nil)
	defer func() { end(len(items)) }()
	for _, it := range items {
		it.ID = itemID(it.Category, it.Path, inodeOf(it.Path))
	}
	recs, err := ReadHistory()
	keepRecreated(items, recs)
	if err != nil {
		fmt.Fprintf(os.Stderr, "warning: mobclean history unreadable (%v); devices go to review\n", err)
		distrustDevices(items)
	}
	SetRecreateCommands(items)
	linkTasks(items)
	sortByCategory(items)
	return items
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

// Measure fills in what removing each item alone frees, a few at a time.
// Unlike du, blocks shared with an APFS clone outside the item do not count.
// Items whose size is already known (simulators and runtimes, from simctl)
// keep it. rep, when not nil, gets a measured event per item.
func Measure(items []*Item, rep *progress.Reporter) {
	var todo []*Item
	for _, it := range items {
		if it.Bytes == 0 {
			todo = append(todo, it)
		}
	}
	end := rep.Phase(PhaseMeasure, "", progress.Int(len(todo)))
	var wg sync.WaitGroup
	var mu sync.Mutex
	done := 0
	sem := make(chan struct{}, 8)
	for _, it := range todo {
		wg.Add(1)
		go func(it *Item) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			u := measureUsage(it.Path)
			it.Bytes = freedTogether(u)
			if it.Verdict != Keep {
				// Why: only items that may be removed are added up together.
				it.usage = u
			}
			if rep == nil {
				return
			}
			// Why: under the lock, so done counts up in the order events are written.
			mu.Lock()
			done++
			rep.Emit(progress.Event{Event: progress.Measured, Phase: PhaseMeasure, ID: it.ID, Name: it.Name,
				Bytes: progress.Int64(it.Bytes), Done: progress.Int(done), Total: progress.Int(len(todo))})
			mu.Unlock()
		}(it)
	}
	wg.Wait()
	end(len(todo))
}
