package main

import (
	"fmt"
	"os"
	"time"

	"github.com/PierreVieira/mobclean/internal/scan"
)

// recordRequest adds to the history an agent's request that removed nothing. The
// app runs it, so that one program writes the history; it is not in the usage.
func recordRequest(args []string) int {
	if len(args) != 1 {
		fmt.Fprintln(os.Stderr, "mobclean: record-request takes one record, in JSON (docs/cli-json.md)")
		return 2
	}
	rec, err := scan.ParseRequest(args[0])
	if err != nil {
		fmt.Fprintln(os.Stderr, "mobclean:", err)
		return 2
	}
	if err := scan.AppendRequest(rec, time.Now()); err != nil {
		fmt.Fprintln(os.Stderr, "mobclean:", err)
		return 1
	}
	return 0
}
