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
)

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

// All scans the repositories and the machine-wide folders.
func All(repos []string, opts Options) []*Item {
	procs := loadProcesses()
	tasks := TaskIndex{}
	var items []*Item
	worktreeDirs := append([]string{".claude/worktrees", ".worktrees"}, opts.WorktreeDirs...)
	for _, repo := range repos {
		if !opts.NoFetch {
			_, _ = gitx.Git(repo, "fetch", "--quiet", "--prune", "origin")
		}
		prs := loadPRs(repo, opts.PRLimit)
		if !prs.ok {
			fmt.Fprintf(os.Stderr, "note: no pull requests read for %s (gh missing or signed out, or no GitHub remote): squash-merged worktrees show as REVIEW\n", repo)
		}
		tasks.addPRs(prs)
		tasks.addBranches(repo)
		wtItems, facts := scanWorktrees(repo, prs, procs, opts)
		for _, f := range facts {
			tasks.addWorktree(f, verdictFor(wtItems, f.Path))
		}
		for _, it := range wtItems {
			if it.ReasonCode == CodeWorktreeGone {
				tasks.addGoneWorktree(it.Path, it.Details.Branch)
			}
		}
		items = append(items, wtItems...)
		items = append(items, scanLeftovers(repo, worktreeDirs)...)
	}
	items = append(items, scanAVDs(tasks, procs, opts)...)
	now := time.Now()
	sims := loadSimulators()
	items = append(items, scanSimulators(sims, tasks, opts, now)...)
	items = append(items, scanDerivedData(opts)...)
	items = append(items, scanXcode(procs, sims, now)...)
	items = append(items, scanToolchain(repos, procs, opts, now)...)
	items = append(items, scanAgentData()...)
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
// keep it.
func Measure(items []*Item) {
	var wg sync.WaitGroup
	sem := make(chan struct{}, 8)
	for _, it := range items {
		if it.Bytes > 0 {
			continue
		}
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
		}(it)
	}
	wg.Wait()
}
