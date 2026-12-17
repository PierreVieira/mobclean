// Command mobclean frees the disk AI coding agents fill on a mobile developer's
// Mac: worktrees whose PR merged, the Android emulators and iOS simulators made
// for those tasks, the Xcode DerivedData their builds left behind, and what
// Xcode, Android Studio and Gradle keep for versions nothing uses anymore.
package main

import (
	"bufio"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

var version = "dev"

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
  iOS simulators       simulators named after a finished task, whose runtime is gone,
                       or not booted for --sim-idle
  Xcode DerivedData    folders whose project no longer exists
  Xcode leftovers      simulator runtimes no simulator uses, DeviceSupport of system
                       versions your devices moved past, archives over 90 days old
  Old toolchains       Android Studio versions you upgraded from, older copies of
                       Xcode and Android Studio, system images no emulator uses,
                       Gradle versions no project on the Mac uses (found with Spotlight)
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

	var opts scan.Options
	var includeReview, yes, asJSON bool
	var match string
	fs := flag.NewFlagSet("mobclean", flag.ExitOnError)
	fs.Var((*listFlag)(&opts.Repos), "repo", "git repository to scan (repeatable; default: the one you are in)")
	fs.Var((*listFlag)(&opts.ScanDirs), "scan-dir", "scan every git repository directly inside this folder (repeatable)")
	fs.Var((*listFlag)(&opts.WorktreeDirs), "worktree-dir", "extra folder, relative to a repo, where agents put worktrees (repeatable)")
	fs.Var((*listFlag)(&opts.DevicePrefixes), "device-prefix", "only devices named <prefix><task> are task devices, e.g. MyApp_ (repeatable)")
	fs.DurationVar(&opts.MinIdle, "min-idle", 24*time.Hour, "keep a worktree with no commits yet if it was active within this time")
	fs.DurationVar(&opts.SimIdle, "sim-idle", 30*24*time.Hour, "list a simulator not tied to a task for review when unused this long (0 turns it off)")
	fs.IntVar(&opts.PRLimit, "pr-limit", 500, "how many recent pull requests to look up per repository")
	fs.BoolVar(&opts.All, "all", false, "also list devices and DerivedData that are kept")
	fs.BoolVar(&includeReview, "include-review", false, "clean: also remove REVIEW items")
	fs.BoolVar(&opts.KeepBranches, "keep-branches", false, "clean: keep the local branch of a removed merged worktree")
	fs.BoolVar(&yes, "yes", false, "clean: do not ask for confirmation")
	fs.BoolVar(&asJSON, "json", false, "print the report as JSON")
	fs.BoolVar(&opts.NoFetch, "no-fetch", false, "do not run git fetch --prune first")
	fs.BoolVar(&opts.NoDiscover, "no-discover", false, "count only the scanned repositories as Gradle users, not every project Spotlight finds")
	fs.StringVar(&match, "match", "", "only items whose name or path contains this text")
	fs.Usage = func() {
		fmt.Fprint(os.Stderr, usage)
		fs.PrintDefaults()
	}
	if cmd == "help" {
		fs.Usage()
		os.Exit(2)
	}
	_ = fs.Parse(args)

	repos := scan.ResolveRepos(opts)
	items := scan.All(repos, opts)
	if match != "" {
		items = scan.Filter(items, match)
	}
	scan.Measure(items)

	if asJSON {
		_ = report.JSON(os.Stdout, items)
	} else {
		report.Table(os.Stdout, items, repos)
	}
	if cmd == "clean" {
		os.Exit(clean(items, includeReview, yes))
	}
}

// clean removes the REMOVE items, and the REVIEW ones when asked, after a confirmation.
func clean(items []*scan.Item, includeReview, yes bool) int {
	var targets []*scan.Item
	for _, it := range items {
		if it.CanRemove() && (it.Verdict == scan.Remove || (includeReview && it.Verdict == scan.Review)) {
			targets = append(targets, it)
		}
	}
	size := scan.TotalBytes(targets)
	if len(targets) == 0 {
		fmt.Println("Nothing to remove.")
		return 0
	}
	if !yes {
		fmt.Printf("\nRemove %d item(s), %s? [y/N] ", len(targets), report.HumanBytes(size))
		answer, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		if a := strings.ToLower(strings.TrimSpace(answer)); a != "y" && a != "yes" {
			fmt.Println("Nothing removed.")
			return 1
		}
	}
	before := scan.FreeBytes()
	failed := 0
	var removed []*scan.Item
	for _, it := range targets {
		if err := it.Delete(); err != nil {
			failed++
			fmt.Fprintf(os.Stderr, "  failed %s: %v\n", it.Name, err)
			continue
		}
		removed = append(removed, it)
		fmt.Printf("  removed %s\n", it.Name)
	}
	freed := scan.TotalBytes(removed)
	fmt.Printf("Removed %s.\n", report.HumanBytes(freed))
	if before > 0 {
		if freed > 0 {
			fmt.Println("Waiting for macOS to free the space...")
		}
		after := scan.SettledFreeBytes(before, freed, scan.FreeBytes, time.Sleep, scan.DefaultSettle())
		fmt.Printf("Free space: %s -> %s.\n", report.HumanBytes(before), report.HumanBytes(after))
	}
	if failed > 0 {
		return 1
	}
	return 0
}
