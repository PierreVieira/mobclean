// Command mobclean frees the disk AI coding agents fill on a mobile developer's
// Mac: worktrees whose PR merged, the Android emulators and iOS simulators made
// for those tasks, and the Xcode DerivedData their builds left behind.
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

var version = "dev"

// Options are the command-line flags.
type Options struct {
	Repos          []string
	ScanDirs       []string
	WorktreeDirs   []string
	DevicePrefixes []string
	MinIdle        time.Duration
	PRLimit        int
	All            bool
	IncludeReview  bool
	KeepBranches   bool
	Yes            bool
	JSON           bool
	NoFetch        bool
	Match          string
}

type listFlag []string

func (l *listFlag) String() string     { return strings.Join(*l, ",") }
func (l *listFlag) Set(v string) error { *l = append(*l, v); return nil }

const usage = `mobclean frees the disk AI coding agents fill on a mobile dev Mac.

Usage:
  mobclean [scan] [flags]   report what can go (changes nothing)
  mobclean clean [flags]    remove it, after a confirmation
  mobclean version

It looks at:
  Git worktrees        removed when their PR merged (squash merges too, via gh),
                       or when they hold no commits beyond the default branch
  Leftover folders     empty shells left in .claude/worktrees and similar
  Android emulators    AVDs named after a task (MyApp_<task>) whose task is done
  iOS simulators       simulators named after a finished task, or whose runtime is gone
  Xcode DerivedData    folders whose project no longer exists
  Old toolchains       Android Studio versions you upgraded from, system images no
                       emulator uses, Gradle versions no scanned repository uses
  Agent data           large agent leftovers, such as Antigravity's browser recordings

Verdicts:
  REMOVE  safe: the work is merged, pushed or can be rebuilt
  REVIEW  may lose something; removed only with --include-review
          (uncommitted work is saved to refs/mobclean/* first)
  KEEP    in use, running, locked or still needed; never removed

Flags:
`

func main() {
	args := os.Args[1:]
	cmd := "scan"
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		cmd, args = args[0], args[1:]
	}
	if cmd == "version" {
		fmt.Println("mobclean", version)
		return
	}
	if cmd != "scan" && cmd != "clean" {
		fmt.Fprintf(os.Stderr, "unknown command %q\n\n", cmd)
		cmd = "help"
	}

	var opts Options
	fs := flag.NewFlagSet("mobclean", flag.ExitOnError)
	fs.Var((*listFlag)(&opts.Repos), "repo", "git repository to scan (repeatable; default: the one you are in)")
	fs.Var((*listFlag)(&opts.ScanDirs), "scan-dir", "scan every git repository directly inside this folder (repeatable)")
	fs.Var((*listFlag)(&opts.WorktreeDirs), "worktree-dir", "extra folder, relative to a repo, where agents put worktrees (repeatable)")
	fs.Var((*listFlag)(&opts.DevicePrefixes), "device-prefix", "only devices named <prefix><task> are task devices, e.g. MyApp_ (repeatable)")
	fs.DurationVar(&opts.MinIdle, "min-idle", 24*time.Hour, "keep a worktree with no commits yet if it was active within this time")
	fs.IntVar(&opts.PRLimit, "pr-limit", 500, "how many recent pull requests to look up per repository")
	fs.BoolVar(&opts.All, "all", false, "also list devices and DerivedData that are kept")
	fs.BoolVar(&opts.IncludeReview, "include-review", false, "clean: also remove REVIEW items")
	fs.BoolVar(&opts.KeepBranches, "keep-branches", false, "clean: keep the local branch of a removed merged worktree")
	fs.BoolVar(&opts.Yes, "yes", false, "clean: do not ask for confirmation")
	fs.BoolVar(&opts.JSON, "json", false, "print the report as JSON")
	fs.BoolVar(&opts.NoFetch, "no-fetch", false, "do not run git fetch --prune first")
	fs.StringVar(&opts.Match, "match", "", "only items whose name or path contains this text")
	fs.Usage = func() {
		fmt.Fprint(os.Stderr, usage)
		fs.PrintDefaults()
	}
	if cmd == "help" {
		fs.Usage()
		os.Exit(2)
	}
	_ = fs.Parse(args)

	repos := resolveRepos(opts)
	items := scanAll(repos, opts)
	if opts.Match != "" {
		items = filterItems(items, opts.Match)
	}
	measure(items)

	if opts.JSON {
		printJSON(items)
	} else {
		printReport(items, repos)
	}
	if cmd == "clean" {
		os.Exit(clean(items, opts))
	}
}

func resolveRepos(opts Options) []string {
	var repos []string
	seen := map[string]bool{}
	add := func(dir string) {
		top, err := git(dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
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

func scanAll(repos []string, opts Options) []*Item {
	procs := loadProcesses()
	tasks := TaskIndex{}
	var items []*Item
	worktreeDirs := append([]string{".claude/worktrees", ".worktrees"}, opts.WorktreeDirs...)
	for _, repo := range repos {
		if !opts.NoFetch {
			_, _ = git(repo, "fetch", "--quiet", "--prune", "origin")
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
		items = append(items, wtItems...)
		items = append(items, scanLeftovers(repo, worktreeDirs)...)
	}
	items = append(items, scanAVDs(tasks, procs, opts)...)
	items = append(items, scanSimulators(tasks, opts)...)
	items = append(items, scanDerivedData(opts)...)
	items = append(items, scanToolchain(repos, opts, time.Now())...)
	items = append(items, scanAgentData()...)
	return items
}

func verdictFor(items []*Item, path string) Verdict {
	for _, it := range items {
		if it.Path == path {
			return it.Verdict
		}
	}
	return Keep
}

func filterItems(items []*Item, match string) []*Item {
	var out []*Item
	for _, it := range items {
		if strings.Contains(it.Name, match) || strings.Contains(it.Path, match) {
			out = append(out, it)
		}
	}
	return out
}

// measure fills in sizes with du, a few folders at a time.
func measure(items []*Item) {
	var wg sync.WaitGroup
	sem := make(chan struct{}, 8)
	for _, it := range items {
		wg.Add(1)
		go func(it *Item) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			out, _ := run("", nil, "du", "-sk", it.Path)
			if f := strings.Fields(out); len(f) > 0 {
				it.Bytes = int64(atoiOr0(f[0])) * 1024
			}
		}(it)
	}
	wg.Wait()
}

func humanBytes(b int64) string {
	const unit = 1024
	if b < unit {
		return fmt.Sprintf("%dB", b)
	}
	div, exp := int64(unit), 0
	for n := b / unit; n >= unit; n /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f%c", float64(b)/float64(div), "KMGTPE"[exp])
}

func printReport(items []*Item, repos []string) {
	byCat := map[Category][]*Item{}
	for _, it := range items {
		byCat[it.Category] = append(byCat[it.Category], it)
	}
	fmt.Printf("Repositories: %s\n", strings.Join(repos, ", "))
	for _, cat := range categoryOrder {
		list := byCat[cat]
		if len(list) == 0 {
			continue
		}
		sort.SliceStable(list, func(i, j int) bool {
			if list[i].Verdict != list[j].Verdict {
				return list[i].Verdict > list[j].Verdict
			}
			return list[i].Bytes > list[j].Bytes
		})
		fmt.Printf("\n%s\n", cat)
		for _, it := range list {
			fmt.Printf("  %-6s %7s  %-40s %s\n", it.Verdict, humanBytes(it.Bytes), it.Name, it.Reason)
		}
	}
	remove, review := totals(items)
	if len(items) == 0 {
		fmt.Println("\nNothing to clean.")
		return
	}
	fmt.Printf("\nREMOVE frees %s. REVIEW holds %s more (--include-review).\n", humanBytes(remove), humanBytes(review))
}

func totals(items []*Item) (remove, review int64) {
	for _, it := range items {
		switch it.Verdict {
		case Remove:
			remove += it.Bytes
		case Review:
			review += it.Bytes
		}
	}
	return
}

func printJSON(items []*Item) {
	type row struct {
		*Item
		Verdict string `json:"verdict"`
	}
	rows := make([]row, 0, len(items))
	for _, it := range items {
		rows = append(rows, row{Item: it, Verdict: it.Verdict.String()})
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	_ = enc.Encode(rows)
}

func clean(items []*Item, opts Options) int {
	var targets []*Item
	var size int64
	for _, it := range items {
		if it.remove != nil && (it.Verdict == Remove || (opts.IncludeReview && it.Verdict == Review)) {
			targets = append(targets, it)
			size += it.Bytes
		}
	}
	if len(targets) == 0 {
		fmt.Println("Nothing to remove.")
		return 0
	}
	if !opts.Yes {
		fmt.Printf("\nRemove %d item(s), %s? [y/N] ", len(targets), humanBytes(size))
		answer, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		if a := strings.ToLower(strings.TrimSpace(answer)); a != "y" && a != "yes" {
			fmt.Println("Nothing removed.")
			return 1
		}
	}
	before := freeBytes()
	failed := 0
	var freed int64
	for _, it := range targets {
		if err := it.remove(); err != nil {
			failed++
			fmt.Fprintf(os.Stderr, "  failed %s: %v\n", it.Name, err)
			continue
		}
		freed += it.Bytes
		fmt.Printf("  removed %s\n", it.Name)
	}
	fmt.Printf("Removed %s.", humanBytes(freed))
	if before > 0 {
		fmt.Printf(" Free space: %s -> %s.", humanBytes(before), humanBytes(freeBytes()))
	}
	fmt.Println()
	if failed > 0 {
		return 1
	}
	return 0
}
