package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

const copiesUsage = `Usage: mobclean delete-copies [--yes] [--json] (--all | ID|REF...)

Deletes the saved commits of branches clean deleted. Such a branch can't be
restored afterwards. ID names every copy of a branch, REF (backup_ref) just
one, as mobclean history prints them; --all is the copies of every deleted
branch. Branches that exist, and the saved work of worktrees, stay.

`

// deleteCopies deletes the saved commits of deleted branches.
func deleteCopies(args []string) int {
	wantsJSON := flagOn(args, "json")
	fail := func(msg string, code int) int {
		if wantsJSON {
			res := report.NewCopiesResult()
			res.Error = msg
			_ = report.WriteJSON(os.Stdout, res)
		} else {
			fmt.Fprintln(os.Stderr, "mobclean:", msg)
		}
		return code
	}
	fs := flag.NewFlagSet("mobclean delete-copies", flag.ContinueOnError)
	asJSON := fs.Bool("json", false, "print the result as JSON; needs --yes")
	yes := fs.Bool("yes", false, "do not ask for confirmation")
	all := fs.Bool("all", false, "the copies of every deleted branch")
	fs.Usage = func() {
		fmt.Fprint(os.Stderr, copiesUsage)
		fs.PrintDefaults()
	}
	if wantsJSON {
		fs.SetOutput(io.Discard)
	}
	names, err := parseMixed(fs, args)
	switch {
	case errors.Is(err, flag.ErrHelp):
		return 0
	case err != nil:
		return fail(err.Error(), 2)
	case *all == (len(names) > 0):
		return fail("delete-copies takes ids or refs (see mobclean history), or --all", 2)
	case *asJSON && !*yes:
		// Why: a JSON reader can't answer the y/N prompt.
		return fail("delete-copies --json needs --yes", 2)
	}
	recs, err := scan.ReadHistory()
	if err != nil {
		return fail(err.Error(), 1)
	}
	scan.MarkRestorable(recs)

	res := report.NewCopiesResult()
	var copies []scan.HistoryRecord
	if *all {
		copies = scan.AllSavedCopies(recs)
	}
	picked := map[string]bool{}
	for _, name := range names {
		found := scan.FindSavedCopies(recs, name)
		if len(found) == 0 {
			res.NotFound = append(res.NotFound, name)
		}
		for _, r := range found {
			if key := r.Repo + "\x00" + r.BackupRef; !picked[key] {
				picked[key] = true
				copies = append(copies, r)
			}
		}
	}
	if !*asJSON {
		for _, n := range res.NotFound {
			fmt.Fprintf(os.Stderr, "  no saved copy of %s\n", n)
		}
		if len(copies) == 0 {
			fmt.Println("No saved copies to delete.")
		}
	}
	if len(copies) > 0 && !*yes {
		for _, r := range copies {
			fmt.Printf("  %s  %s  (%s, deleted %s)\n", r.Head[:min(9, len(r.Head))], r.Branch, r.Repo, r.Time.Local().Format("2006-01-02"))
		}
		fmt.Printf("\nDelete %d saved copy(ies)? Those branches can't be restored afterwards. [y/N] ", len(copies))
		answer, _ := bufio.NewReader(os.Stdin).ReadString('\n')
		if a := strings.ToLower(strings.TrimSpace(answer)); a != "y" && a != "yes" {
			fmt.Println("Nothing deleted.")
			return 1
		}
	}
	for _, r := range copies {
		c := report.Copy{ID: r.ID, Repo: r.Repo, Branch: r.Branch, Head: r.Head, BackupRef: r.BackupRef}
		if err := scan.DeleteSavedCopy(r); err != nil {
			c.Error = err.Error()
			res.Failed = append(res.Failed, c)
			if !*asJSON {
				fmt.Fprintf(os.Stderr, "  failed %s: %v\n", r.Branch, err)
			}
			continue
		}
		res.Deleted = append(res.Deleted, c)
		if !*asJSON {
			fmt.Printf("  deleted the saved copy of %s\n", r.Branch)
		}
	}
	if *asJSON {
		_ = report.WriteJSON(os.Stdout, res)
	}
	if len(res.Failed) > 0 || len(res.NotFound) > 0 {
		return 1
	}
	return 0
}
