// Command mobclean frees the disk AI coding agents fill on a mobile developer's
// Mac: worktrees whose PR merged, the Android emulators and iOS simulators made
// for those tasks, the Xcode DerivedData their builds left behind, and what
// Xcode, Android Studio and Gradle keep for versions nothing uses anymore.
package main

import (
	"bufio"
	"cmp"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/PierreVieira/mobclean/internal/legal"
	"github.com/PierreVieira/mobclean/internal/mcpserver"
	"github.com/PierreVieira/mobclean/internal/progress"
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
  mobclean history [--json] what clean removed: backups and how to recreate devices
  mobclean recreate ID      make a removed emulator or simulator again, empty
  mobclean restore ID       bring a removed worktree back, with its uncommitted work,
                            or a deleted branch, at its commit
  mobclean delete-copies    delete the saved commits of deleted branches (ID, or --all)
  mobclean mcp              serve AI agents over MCP, on stdin and stdout (removes nothing itself)
  mobclean privacy          the privacy policy, in your language (--lang en, pt-BR or es)
  mobclean terms            the terms of use
  mobclean version

It looks at:
  Git worktrees        removed when their PR merged (squash merges too, via gh),
                       or when they hold no commits beyond the default branch
  Leftover folders     empty shells left in .claude/worktrees and similar
  Git branches         local branches with no worktree whose PR merged, or with no
                       commits beyond the default branch; deleted only by --id, never
                       on GitHub, and restorable
  Android emulators    AVDs named after a task (MyApp_<task>) whose task is done
  iOS simulators       simulators named after a finished task, whose runtime is gone,
                       or not booted for --sim-idle
  Xcode DerivedData    folders whose project no longer exists; those of projects still
                       there, for review
  Xcode leftovers      simulator runtimes no simulator uses, DeviceSupport of system
                       versions your devices moved past (the newest one for review),
                       archives over 90 days old
  Old toolchains       Android Studio versions you upgraded from, older copies of
                       Xcode and Android Studio, system images no emulator uses,
                       Gradle versions no project on the Mac uses (found with Spotlight)
  Build caches         Gradle, Kotlin/Native, JetBrains and Android Studio, Go, npm,
                       Playwright and SwiftPM caches, always for review and kept
                       while their tool runs
  Agent data           large agent leftovers, such as Antigravity's browser recordings

Verdicts:
  REMOVE  safe: the work is merged, pushed or can be rebuilt
  REVIEW  may lose something; removed only with --include-review, or when named by --id
          (caches in use day to day, such as build caches, only by --id)
          (uncommitted work, and small files git ignores such as .env, are saved
          to refs/mobclean/* first; a worktree that changed since the scan is left)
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
	if cmd == "history" {
		hfs := flag.NewFlagSet("mobclean history", flag.ContinueOnError)
		asJSON := hfs.Bool("json", false, "print the history as JSON")
		if err := hfs.Parse(args); err != nil {
			if errors.Is(err, flag.ErrHelp) {
				os.Exit(0)
			}
			os.Exit(2)
		}
		if hfs.NArg() > 0 {
			fmt.Fprintln(os.Stderr, "mobclean: history takes no arguments")
			os.Exit(2)
		}
		os.Exit(history(*asJSON))
	}
	if cmd == "mcp" {
		os.Exit(mcpserver.Main(args, version))
	}
	if cmd == "record-request" {
		os.Exit(recordRequest(args))
	}
	if cmd == "delete-copies" {
		os.Exit(deleteCopies(args))
	}
	if cmd == "recreate" {
		os.Exit(recreate(args))
	}
	if cmd == "restore" {
		os.Exit(restore(args))
	}
	if text := legal.Text(cmd); slices.Contains(legal.Texts, text) {
		os.Exit(legalText(text, args, os.Stdout, os.Stderr))
	}
	if cmd != "scan" && cmd != "clean" {
		fmt.Fprintf(os.Stderr, "unknown command %q\n\n", cmd)
		cmd = "help"
	}

	opts, defaults := scan.Options{}, scan.DefaultOptions()
	var includeReview, yes, asJSON, withProgress bool
	var match string
	var ids []string
	var agent *string
	var requestID string
	var asked int
	var withoutAsking bool
	fs := flag.NewFlagSet("mobclean", flag.ContinueOnError)
	fs.Var((*listFlag)(&opts.Repos), "repo", "git repository to scan (repeatable; default: the one you are in)")
	fs.Var((*listFlag)(&opts.ScanDirs), "scan-dir", "scan every git repository under this folder, at any depth (repeatable)")
	fs.Var((*listFlag)(&opts.WorktreeDirs), "worktree-dir", "extra folder, relative to a repo, where agents put worktrees (repeatable)")
	fs.Var((*listFlag)(&opts.DevicePrefixes), "device-prefix", "only devices named <prefix><task> are task devices, e.g. MyApp_ (repeatable)")
	fs.DurationVar(&opts.MinIdle, "min-idle", defaults.MinIdle, "keep a worktree with no commits yet if it was active within this time")
	fs.DurationVar(&opts.SimIdle, "sim-idle", defaults.SimIdle, "list a simulator not tied to a task for review when unused this long (0 turns it off)")
	fs.DurationVar(&opts.FetchTimeout, "fetch-timeout", defaults.FetchTimeout, "skip a repository's git fetch when it takes longer than this (0: no limit)")
	fs.IntVar(&opts.PRLimit, "pr-limit", defaults.PRLimit, "how many recent pull requests to look up per repository")
	fs.BoolVar(&opts.All, "all", false, "also list devices that are kept")
	fs.BoolVar(&includeReview, "include-review", false, "clean: also remove REVIEW items")
	fs.BoolVar(&opts.KeepBranches, "keep-branches", false, "clean: keep the local branch of a removed merged worktree")
	fs.BoolVar(&opts.NoBranches, "no-branches", false, "do not look at branches with no worktree")
	fs.DurationVar(&opts.BranchIdle, "branch-idle", defaults.BranchIdle, "list a branch with no PR for review when untouched this long (0: never)")
	fs.Var((*listFlag)(&opts.AlwaysKeep), "always-keep", `branches never to suggest, e.g. release/* (repeatable; default: main, develop, release/*; "" for none)`)
	fs.BoolVar(&yes, "yes", false, "clean: do not ask for confirmation")
	fs.BoolVar(&asJSON, "json", false, "print the report as JSON; with clean, needs --yes and prints what was removed")
	fs.BoolVar(&opts.NoFetch, "no-fetch", false, "do not run git fetch --prune first")
	fs.BoolVar(&opts.NoDiscover, "no-discover", false, "count only the scanned repositories as Gradle users, not every project Spotlight finds")
	fs.BoolVar(&withProgress, "progress", false, "write progress to stderr as JSON lines (NDJSON), for apps")
	fs.StringVar(&match, "match", "", "only items whose name or path contains this text")
	fs.Var((*listFlag)(&ids), "id", "clean: remove exactly this item, by the id a scan printed, REVIEW ones too (repeatable); for a branch, ID@COMMIT skips it when it is no longer at that commit; ID=VERDICT:REASON_CODE (or ID@COMMIT=...) skips it when its verdict or reason is no longer that one")
	fs.Func("agent", "clean: the agent connection that asked, such as claude-code, for the history; every --id must then say what was approved (ID=VERDICT:REASON_CODE)",
		func(v string) error { agent = &v; return nil })
	fs.StringVar(&requestID, "request", "", "clean: the request of --agent this answers, for the history (req-...)")
	fs.IntVar(&asked, "asked", 0, "clean: how many items of --request the user was asked about")
	fs.BoolVar(&withoutAsking, "without-asking", false, "clean: --request goes without asking, as the user chose in the app; REMOVE items only")
	fs.Usage = func() {
		fmt.Fprint(os.Stderr, usage)
		fs.PrintDefaults()
	}
	if cmd == "help" {
		fs.Usage()
		os.Exit(2)
	}
	wantsJSON := cmd == "clean" && flagOn(args, "json")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			os.Exit(0)
		}
		usageError(wantsJSON, err.Error())
	}
	ids = splitIDs(ids)
	if opts.AlwaysKeep == nil {
		opts.AlwaysKeep = defaults.AlwaysKeep
	}
	switch {
	case agent != nil && cmd != "clean":
		usageError(false, "--agent only goes with clean")
	case (requestID != "" || asked != 0 || withoutAsking) && cmd != "clean":
		usageError(false, "--request, --asked and --without-asking only go with clean")
	case len(ids) > 0 && cmd != "clean":
		usageError(false, "--id only goes with clean")
	}
	named, err := scan.ParseTargets(ids, agent)
	if err != nil {
		usageError(wantsJSON, err.Error())
	}
	request, err := scan.NewAgentRequest(requestID, asked, withoutAsking, agent, named)
	if err != nil {
		usageError(wantsJSON, err.Error())
	}
	switch {
	case len(ids) > 0 && match != "":
		usageError(wantsJSON, "--id and --match can't be combined: the ids already name the items")
	case len(ids) > 0:
		// Why: an id may name an item only --all lists (a device in use, an
		// idle simulator); listing every item lets Select say why it is kept.
		opts.All = true
	case cmd == "clean":
		// Why: without ids clean never deletes a branch, so it shows none.
		opts.NoBranches = true
	}

	if cmd == "clean" && asJSON && !yes {
		// Why: a JSON reader can't answer the y/N prompt.
		usageError(true, "clean --json needs --yes")
	}

	if withProgress {
		opts.Progress = progress.New(os.Stderr)
		// Why: a reader that closes stderr must not kill a clean halfway.
		signal.Ignore(syscall.SIGPIPE)
	}
	repos := scan.ResolveRepos(opts)
	items, problems := scan.All(repos, opts)
	for _, p := range problems {
		fmt.Fprintln(os.Stderr, "note:", p.Message)
	}
	if match != "" {
		items = scan.Filter(items, match)
	}
	if cmd == "clean" && len(ids) > 0 {
		// Why: only the named items are shown and removed, so only they are measured.
		targets, skipped := scan.Select(items, named, includeReview)
		if agent != nil {
			scan.SetAgent(targets, *agent, request)
		}
		scan.Measure(targets, opts.Progress)
		if asJSON {
			os.Exit(cleanJSON(targets, skipped, problems, opts.Progress))
		}
		report.Table(os.Stdout, targets, repos)
		os.Exit(clean(targets, skipped, yes, opts.Progress))
	}
	scan.Measure(items, opts.Progress)

	if cmd == "clean" && asJSON {
		targets, skipped := scan.Select(items, nil, includeReview)
		os.Exit(cleanJSON(targets, skipped, problems, opts.Progress))
	}
	if asJSON {
		_ = report.JSON(os.Stdout, repos, items, problems)
	} else {
		report.Table(os.Stdout, items, repos)
	}
	if cmd == "clean" {
		targets, skipped := scan.Select(items, nil, includeReview)
		os.Exit(clean(targets, skipped, yes, opts.Progress))
	}
}

// flagOn tells whether the boolean flag -name (or --name) is on, as the flag
// package will parse it: the last one wins, and --name=false turns it off. It
// runs before parsing, so a usage error can be printed in the format the caller
// asked for. A value that is not a boolean counts as on.
func flagOn(args []string, name string) bool {
	on := false
	for _, a := range args {
		if a == "--" {
			break
		}
		switch {
		case a == "-"+name || a == "--"+name:
			on = true
		case strings.HasPrefix(a, "-"+name+"=") || strings.HasPrefix(a, "--"+name+"="):
			_, v, _ := strings.Cut(a, "=")
			b, err := strconv.ParseBool(v)
			on = b || err != nil
		}
	}
	return on
}

// splitIDs accepts --id a,b as well as --id a --id b.
func splitIDs(raw []string) []string {
	var ids []string
	for _, r := range raw {
		for _, id := range strings.Split(r, ",") {
			if id = strings.TrimSpace(id); id != "" {
				ids = append(ids, id)
			}
		}
	}
	return ids
}

// usageError exits 2, as a CleanResult when the caller asked for JSON.
func usageError(asJSON bool, msg string) {
	if asJSON {
		res := report.NewCleanResult()
		res.Error = msg
		_ = report.WriteJSON(os.Stdout, res)
	} else {
		fmt.Fprintln(os.Stderr, "mobclean:", msg)
	}
	os.Exit(2)
}

// removeAll deletes the targets and returns what went, how many failed (one
// Delete left alone with a scan.SkipError goes to onSkipped instead), the
// items it did not reach, and whether stop said to stop (also when that came
// during the last item, leaving none unreached): it asks before each item,
// so the one being removed is always finished. rep, when not nil, gets
// clean_start, item_* events for each item, and clean_end.
func removeAll(targets []*scan.Item, rep *progress.Reporter, stop func() bool, onRemoved func(*scan.Item), onFailed func(*scan.Item, error), onSkipped func(scan.Skip)) (removed []*scan.Item, failed int, notReached []*scan.Item, stopped bool) {
	total, skipped := len(targets), 0
	// emit writes an item event; nothing is built when progress is off.
	emit := func(kind string, it *scan.Item, done int, err error) {
		if rep == nil {
			return
		}
		e := progress.Event{Event: kind, Phase: scan.PhaseClean, ID: it.ID, Name: it.Name, Done: progress.Int(done), Total: progress.Int(total)}
		if err != nil {
			e.Error = err.Error()
		} else {
			e.Bytes = progress.Int64(it.Bytes)
		}
		rep.Emit(e)
	}
	if rep != nil {
		var sum int64
		for _, it := range targets {
			sum += it.Bytes
		}
		rep.Emit(progress.Event{Event: progress.CleanStart, Phase: scan.PhaseClean, Total: progress.Int(total), Bytes: progress.Int64(sum)})
		defer func() {
			e := progress.Event{Event: progress.CleanEnd, Phase: scan.PhaseClean, Total: progress.Int(total), Removed: progress.Int(len(removed)),
				Failed: progress.Int(failed), Skipped: progress.Int(skipped), FreedBytes: progress.Int64(scan.TotalBytes(removed))}
			if stopped {
				e.Stopped, e.NotReached = true, progress.Int(len(notReached))
			}
			rep.Emit(e)
		}()
	}
	for i, it := range targets {
		if stopped = stop != nil && stop(); stopped {
			notReached = targets[i:]
			break
		}
		emit(progress.ItemStarted, it, i, nil)
		if err := it.Delete(); err != nil {
			var skip *scan.SkipError
			if errors.As(err, &skip) {
				skipped++
				s := skip.Skip
				s.ID, s.Name = it.ID, it.Name
				emit(progress.ItemSkipped, it, i+1, err)
				onSkipped(s)
				continue
			}
			failed++
			_, statErr := os.Lstat(it.Path)
			went := os.IsNotExist(statErr)
			if it.Category == scan.CatBranch {
				// Its path is the repository; a saved commit says it went.
				went = it.BackupRef != ""
			}
			if went {
				// Why: it failed after its folder went (an AVD's .ini, say);
				// without a record, how to recreate it would be lost.
				if herr := scan.AppendHistory(it, time.Now()); herr != nil {
					fmt.Fprintf(os.Stderr, "  warning: %s is gone but not recorded in history: %v\n", it.Name, herr)
				}
			}
			emit(progress.ItemFailed, it, i+1, err)
			onFailed(it, err)
			continue
		}
		removed = append(removed, it)
		if err := scan.AppendHistory(it, time.Now()); err != nil {
			fmt.Fprintf(os.Stderr, "  warning: %s was removed but not recorded in history: %v\n", it.Name, err)
		}
		emit(progress.ItemRemoved, it, i+1, nil)
		onRemoved(it)
	}
	// Why: a signal during the last item stops nothing more, but the caller
	// still reports it, as the user asked.
	stopped = stop != nil && stop()
	return removed, failed, notReached, stopped
}

// history prints what clean removed, newest first.
func history(asJSON bool) int {
	recs, err := scan.ReadHistory()
	if err != nil {
		fmt.Fprintln(os.Stderr, "mobclean:", err)
		return 1
	}
	scan.MarkRestorable(recs)
	if asJSON {
		if recs == nil {
			recs = []scan.HistoryRecord{}
		}
		_ = report.WriteJSON(os.Stdout, recs)
		return 0
	}
	if len(recs) == 0 {
		fmt.Println("Nothing removed yet.")
		return 0
	}
	for _, r := range recs {
		if r.Event == scan.EventDenied || r.Event == scan.EventExpired {
			how := "you did not allow it"
			if r.Event == scan.EventExpired {
				how = "it expired"
			}
			if r.Action != "" && len(r.Items) > 0 {
				fmt.Printf("%s  %-8s %s asked to %s %s: %s, and nothing was changed\n", r.Time.Local().Format("2006-01-02 15:04"), "", r.Agent, r.Action, cmp.Or(r.Items[0].Name, r.Items[0].ID), how)
				continue
			}
			fmt.Printf("%s  %-8s %s asked to remove items (%d): %s, and nothing was removed\n", r.Time.Local().Format("2006-01-02 15:04"), "", r.Agent, len(r.Items), how)
			continue
		}
		if r.Event == scan.EventRecreated {
			fmt.Printf("%s  %-8s %s  (%s, recreated%s)\n", r.Time.Local().Format("2006-01-02 15:04"), "", r.Name, r.Category, askedBy(r))
			continue
		}
		if r.Event == scan.EventRestored && r.Category == scan.CatBranch {
			fmt.Printf("%s  %-8s %s  (%s, restored at %s in %s%s)\n", r.Time.Local().Format("2006-01-02 15:04"), "", r.Name, r.Category, scan.ShortHash(r.Head), r.Repo, askedBy(r))
			continue
		}
		if r.Event == scan.EventRestored {
			fmt.Printf("%s  %-8s %s  (%s, restored at %s on %s%s)\n", r.Time.Local().Format("2006-01-02 15:04"), "", r.Name, r.Category, r.Path, r.Branch, askedBy(r))
			continue
		}
		fmt.Printf("%s  %-8s %s  (%s, id %s)\n", r.Time.Local().Format("2006-01-02 15:04"), report.HumanBytes(r.Bytes), r.Name, r.Category, r.ID)
		if r.Agent != "" {
			fmt.Printf("    asked by %s%s\n", r.Agent, howApproved(r.Request))
		}
		if r.Category == scan.CatBranch {
			at := fmt.Sprintf("    was at %s in %s", scan.ShortHash(r.Head), r.Repo)
			if r.Restorable != nil && *r.Restorable {
				fmt.Printf("%s (mobclean restore %s)\n", at, r.BackupRef)
			} else if r.Restorable == nil {
				fmt.Printf("%s; that repository can't be read now\n", at)
			} else {
				fmt.Printf("%s; its saved copy is gone\n", at)
			}
		} else if r.BackupRef != "" {
			fmt.Printf("    uncommitted work saved: %s (mobclean restore %s)\n", r.BackupRef, r.ID)
		} else if r.Category == scan.CatWorktree {
			fmt.Printf("    bring it back: mobclean restore %s\n", r.ID)
		}
		if r.Device != nil && r.Device.Recreate != "" {
			fmt.Printf("    recreate (empty): %s\n", r.Device.Recreate)
			if r.Device.Note != "" {
				fmt.Printf("    note: %s\n", r.Device.Note)
			}
		}
	}
	if path, err := scan.HistoryPath(); err == nil {
		fmt.Printf("\nHistory file: %s\n", path)
	}
	return 0
}

// askedBy names the agent something was brought back for, if one asked.
func askedBy(r scan.HistoryRecord) string {
	if r.Agent == "" {
		return ""
	}
	return ", asked by " + r.Agent
}

// howApproved says how an agent's request was answered, after "asked by NAME".
func howApproved(r *scan.AgentRequest) string {
	switch {
	case r == nil:
		return ""
	case r.WithoutAsking:
		return ", removed without asking, as you chose in the app"
	case r.Asked == 0:
		return ""
	}
	return fmt.Sprintf("; you approved %d of %d", r.Approved, r.Asked)
}

// cleanJSON removes the targets and prints one JSON object.
func cleanJSON(targets []*scan.Item, skipped []scan.Skip, problems []scan.Problem, rep *progress.Reporter) int {
	res := report.NewCleanResult()
	res.Skipped = append(res.Skipped, skipped...)
	res.Problems = append(res.Problems, problems...)
	res.FreeBefore = scan.FreeBytes()
	stop := catchStop()
	defer stop.release()
	removed, failed, notReached, stopped := removeAll(targets, rep, stop.stopped,
		func(it *scan.Item) {
			res.Removed = append(res.Removed, report.Removed{ID: it.ID, Name: it.Name, Path: it.Path, Bytes: it.Bytes, BackupRef: it.BackupRef, Device: it.Device})
		},
		func(it *scan.Item, err error) {
			res.Failed = append(res.Failed, report.Failed{ID: it.ID, Name: it.Name, Error: err.Error()})
		},
		func(s scan.Skip) { res.Skipped = append(res.Skipped, s) })
	for _, it := range notReached {
		res.NotReached = append(res.NotReached, report.NotReached{ID: it.ID, Name: it.Name, Bytes: it.Bytes})
	}
	res.Stopped = stopped
	// Why: once removal is over a signal has its usual effect: no wait
	// for the free space to settle holds it back.
	stop.release()
	res.FreedBytes = scan.TotalBytes(removed)
	if res.FreeBefore > 0 {
		res.FreeAfter = freeAfter(rep, res.FreeBefore, res.FreedBytes, res.Stopped)
	}
	_ = report.WriteJSON(os.Stdout, res)
	if res.Stopped {
		return stop.exitCode()
	}
	if failed > 0 || len(res.Skipped) > 0 {
		return 1
	}
	return 0
}

// freeAfter is the free space once macOS has freed what was removed, in the
// settle phase. A stopped clean does not wait for it: it reads it once.
func freeAfter(rep *progress.Reporter, before, freed int64, stopped bool) int64 {
	if stopped {
		return scan.FreeBytes()
	}
	end := rep.Phase(scan.PhaseSettle, "", nil)
	defer end(0)
	return scan.SettledFreeBytes(before, freed, scan.FreeBytes, time.Sleep, scan.DefaultSettle())
}

// confirm asks a y/N question on the terminal.
func confirm(question string) bool {
	fmt.Printf("\n%s [y/N] ", question)
	answer, _ := bufio.NewReader(os.Stdin).ReadString('\n')
	a := strings.ToLower(strings.TrimSpace(answer))
	return a == "y" || a == "yes"
}

// clean removes the targets after a confirmation.
func clean(targets []*scan.Item, skipped []scan.Skip, yes bool, rep *progress.Reporter) int {
	for _, s := range skipped {
		fmt.Fprintf(os.Stderr, "  skipped %s %s: %s\n", s.ID, s.Name, s.Reason)
	}
	size := scan.TotalBytes(targets)
	if len(targets) == 0 {
		fmt.Println("Nothing to remove.")
		if len(skipped) > 0 {
			return 1
		}
		return 0
	}
	if !yes {
		if !confirm(fmt.Sprintf("Remove %d item(s), %s?", len(targets), report.HumanBytes(size))) {
			fmt.Println("Nothing removed.")
			return 1
		}
	}
	before := scan.FreeBytes()
	stop := catchStop()
	defer stop.release()
	removed, failed, notReached, stopped := removeAll(targets, rep, stop.stopped,
		func(it *scan.Item) {
			if it.Category == scan.CatBranch {
				fmt.Printf("  deleted branch %s; mobclean restore %s brings it back\n", it.Name, it.ID)
				return
			}
			if it.BackupRef != "" {
				fmt.Printf("  saved uncommitted work of %s to %s\n", it.Name, it.BackupRef)
			}
			fmt.Printf("  removed %s\n", it.Name)
		},
		func(it *scan.Item, err error) { fmt.Fprintf(os.Stderr, "  failed %s: %v\n", it.Name, err) },
		func(s scan.Skip) {
			skipped = append(skipped, s)
			fmt.Fprintf(os.Stderr, "  skipped %s %s: %s\n", s.ID, s.Name, s.Reason)
		})
	stop.release()
	freed := scan.TotalBytes(removed)
	fmt.Printf("Removed %s.\n", report.HumanBytes(freed))
	if stopped {
		fmt.Printf("Stopped: %d item(s), %s, not removed.\n", len(notReached), report.HumanBytes(scan.TotalBytes(notReached)))
	}
	if before > 0 {
		if freed > 0 && !stopped {
			fmt.Println("Waiting for macOS to free the space...")
		}
		after := freeAfter(rep, before, freed, stopped)
		fmt.Printf("Free space: %s -> %s.\n", report.HumanBytes(before), report.HumanBytes(after))
	}
	if stopped {
		return stop.exitCode()
	}
	if failed > 0 || len(skipped) > 0 {
		return 1
	}
	return 0
}

// recreate makes a removed emulator or simulator again from its history record.
func recreate(args []string) int {
	wantsJSON := flagOn(args, "json")
	fail := func(msg string, code int) int {
		if wantsJSON {
			_ = report.WriteJSON(os.Stdout, report.RecreateResult{Error: msg})
		} else {
			fmt.Fprintln(os.Stderr, "mobclean:", msg)
		}
		return code
	}
	fs := flag.NewFlagSet("mobclean recreate", flag.ContinueOnError)
	asJSON := fs.Bool("json", false, "print the result as JSON")
	agent, request := askerFlags(fs)
	if wantsJSON {
		fs.SetOutput(io.Discard)
	}
	// Printed below, once, whatever --json says.
	fs.Usage = func() {}
	// Why: flags can come after NAME too (mobclean recreate X --json).
	names, err := parseMixed(fs, args)
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			fmt.Fprintln(os.Stderr, "Usage: mobclean recreate [--json] [--agent NAME --request ID] ID|NAME\n\nMakes a removed emulator or simulator again, empty, from mobclean history.")
			fs.SetOutput(os.Stderr)
			fs.PrintDefaults()
			return 0
		}
		return fail(err.Error(), 2)
	}
	if len(names) != 1 {
		return fail("recreate takes one device: its id, or its name (see mobclean history)", 2)
	}
	by, err := scan.NewAsker(*agent, *request)
	if err != nil {
		return fail(err.Error(), 2)
	}
	recs, err := scan.ReadHistory()
	if err != nil {
		return fail(err.Error(), 1)
	}
	rec, err := scan.FindRemovedDevice(recs, names[0])
	if err != nil {
		return fail(err.Error(), 1)
	}
	out, err := scan.Recreate(rec, by, time.Now())
	if err != nil && out == nil {
		return fail(err.Error(), 1)
	}
	if *asJSON {
		r := report.RecreateResult{Recreated: out}
		if err != nil {
			r.Error = err.Error()
		}
		_ = report.WriteJSON(os.Stdout, r)
	} else {
		fmt.Printf("Recreated %s at %s. It starts empty: apps and data from before are gone.\n", out.Name, out.Path)
		if err != nil {
			fmt.Fprintln(os.Stderr, "mobclean:", err)
		}
	}
	if err != nil {
		return 1
	}
	return 0
}
