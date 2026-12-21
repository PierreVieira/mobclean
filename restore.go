package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

const restoreUsage = `Usage: mobclean restore [--path DIR] [--branch NEW] [--json] ID|NAME

Brings a worktree clean removed back from mobclean history: on its branch,
with the uncommitted files clean saved (backup_ref). Or a branch clean deleted,
at the commit it was at, without checking it out. ID or NAME as mobclean
history prints them; a branch's backup_ref works too, for an older copy.

`

// restore brings a removed worktree or branch back from its history record.
func restore(args []string) int {
	wantsJSON := flagOn(args, "json")
	var refused *scan.RestoreError
	fail := func(msg string, code int) int {
		if wantsJSON {
			r := report.RestoreResult{Error: msg}
			if refused != nil {
				r.ErrorCode, r.Existing = refused.Code, refused.Existing
			}
			_ = report.WriteJSON(os.Stdout, r)
		} else {
			fmt.Fprintln(os.Stderr, "mobclean:", msg)
		}
		return code
	}
	fs := flag.NewFlagSet("mobclean restore", flag.ContinueOnError)
	asJSON := fs.Bool("json", false, "print the result as JSON")
	var opts scan.RestoreOptions
	fs.StringVar(&opts.Path, "path", "", "put the worktree in this folder instead of where it was")
	fs.StringVar(&opts.Branch, "branch", "", "put it on this branch instead of the one it was on (made when it does not exist); for a branch, restore it under this name")
	fs.Usage = func() {
		fmt.Fprint(os.Stderr, restoreUsage)
		fs.PrintDefaults()
	}
	agent, request := askerFlags(fs)
	if wantsJSON {
		fs.SetOutput(io.Discard)
	}
	names, err := parseMixed(fs, args)
	if errors.Is(err, flag.ErrHelp) {
		return 0
	}
	if err != nil {
		return fail(err.Error(), 2)
	}
	if len(names) != 1 {
		return fail("restore takes one worktree or branch: its id, or its name (see mobclean history)", 2)
	}
	if opts.By, err = scan.NewAsker(*agent, *request); err != nil {
		return fail(err.Error(), 2)
	}
	recs, err := scan.ReadHistory()
	if err != nil {
		return fail(err.Error(), 1)
	}
	scan.MarkRestorable(recs)
	rec, err := scan.FindRestorable(recs, names[0])
	if err != nil {
		return fail(err.Error(), 1)
	}
	isBranch := rec.Category == scan.CatBranch
	if isBranch && opts.Path != "" {
		return fail("--path only goes with a worktree: a restored branch is not checked out", 1)
	}
	// Why: restore is short and runs git shielded from Ctrl-C; held signals
	// let it finish, or undo itself, rather than leave a half-made worktree.
	held := make(chan os.Signal, 2)
	signal.Notify(held, syscall.SIGINT, syscall.SIGTERM)
	defer signal.Stop(held)
	var out *scan.Restored
	if isBranch {
		out, err = scan.RestoreBranch(rec, opts, time.Now())
	} else {
		out, err = scan.Restore(rec, opts, time.Now())
	}
	errors.As(err, &refused)
	if err != nil && out == nil {
		return fail(err.Error(), 1)
	}
	if *asJSON {
		r := report.RestoreResult{Restored: out}
		if err != nil {
			r.Error = err.Error()
		}
		_ = report.WriteJSON(os.Stdout, r)
	} else {
		if isBranch {
			fmt.Printf("Restored branch %s at %s in %s, not checked out", out.Branch, scan.ShortHash(out.Head), out.Repo)
		} else {
			fmt.Printf("Restored %s at %s, on branch %s", out.Name, out.Path, out.Branch)
		}
		if !isBranch && out.BackupRef != "" {
			fmt.Printf(", with %d uncommitted file(s) from %s", out.Uncommitted, out.BackupRef)
		}
		fmt.Println(".")
		if err != nil {
			fmt.Fprintln(os.Stderr, "mobclean:", err)
		}
	}
	if err != nil {
		return 1
	}
	return 0
}

// askerFlags are the flags with which the app says which agent's request a restore
// or a recreate answers, for the history.
func askerFlags(fs *flag.FlagSet) (agent, request *string) {
	return fs.String("agent", "", "the agent connection that asked, such as claude-code, for the history; needs --request"),
		fs.String("request", "", "the request of --agent this answers, for the history (req-...)")
}

// parseMixed parses args whose flags may come after the names (mobclean
// restore X --path ../y) and returns the names.
func parseMixed(fs *flag.FlagSet, args []string) ([]string, error) {
	var names []string
	for rest := args; ; {
		if err := fs.Parse(rest); err != nil {
			return nil, err
		}
		if fs.NArg() == 0 {
			return names, nil
		}
		// Why: after "--" everything is a name, even one starting with "-".
		if consumed := rest[:len(rest)-fs.NArg()]; len(consumed) > 0 && consumed[len(consumed)-1] == "--" {
			return append(names, fs.Args()...), nil
		}
		names = append(names, fs.Arg(0))
		rest = fs.Args()[1:]
	}
}
