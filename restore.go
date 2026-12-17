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
with the uncommitted files clean saved (backup_ref). ID or NAME as mobclean
history prints them.

`

// restore brings a removed worktree back from its history record.
func restore(args []string) int {
	wantsJSON := flagOn(args, "json")
	fail := func(msg string, code int) int {
		if wantsJSON {
			_ = report.WriteJSON(os.Stdout, report.RestoreResult{Error: msg})
		} else {
			fmt.Fprintln(os.Stderr, "mobclean:", msg)
		}
		return code
	}
	fs := flag.NewFlagSet("mobclean restore", flag.ContinueOnError)
	asJSON := fs.Bool("json", false, "print the result as JSON")
	var opts scan.RestoreOptions
	fs.StringVar(&opts.Path, "path", "", "put the worktree in this folder instead of where it was")
	fs.StringVar(&opts.Branch, "branch", "", "put it on this branch instead of the one it was on (made when it does not exist)")
	fs.Usage = func() {
		fmt.Fprint(os.Stderr, restoreUsage)
		fs.PrintDefaults()
	}
	if wantsJSON {
		fs.SetOutput(io.Discard)
	}
	// Why: flags may come after ID (mobclean restore X --path ../y).
	var names []string
	for rest := args; ; {
		if err := fs.Parse(rest); err != nil {
			if errors.Is(err, flag.ErrHelp) {
				return 0
			}
			return fail(err.Error(), 2)
		}
		if fs.NArg() == 0 {
			break
		}
		// Why: after "--" everything is a name, even one starting with "-".
		if consumed := rest[:len(rest)-fs.NArg()]; len(consumed) > 0 && consumed[len(consumed)-1] == "--" {
			names = append(names, fs.Args()...)
			break
		}
		names = append(names, fs.Arg(0))
		rest = fs.Args()[1:]
	}
	if len(names) != 1 {
		return fail("restore takes one worktree: its id, or its name (see mobclean history)", 2)
	}
	recs, err := scan.ReadHistory()
	if err != nil {
		return fail(err.Error(), 1)
	}
	rec, err := scan.FindRemovedWorktree(recs, names[0])
	if err != nil {
		return fail(err.Error(), 1)
	}
	// Why: restore is short and runs git shielded from Ctrl-C; held signals
	// let it finish, or undo itself, rather than leave a half-made worktree.
	held := make(chan os.Signal, 2)
	signal.Notify(held, syscall.SIGINT, syscall.SIGTERM)
	defer signal.Stop(held)
	out, err := scan.Restore(rec, opts, time.Now())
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
		fmt.Printf("Restored %s at %s, on branch %s", out.Name, out.Path, out.Branch)
		if out.BackupRef != "" {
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
