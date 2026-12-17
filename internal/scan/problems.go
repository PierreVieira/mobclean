package scan

import (
	"fmt"
	"os"
	"strings"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// Problem is something a scan could not read. The scan still ran, but the
// items of the categories it names may be missing, or decided with less to go
// on (a squash merge seen as REVIEW, say).
type Problem struct {
	// Code is stable: the app translates it. Message is English, for people.
	Code    string `json:"code"`
	Message string `json:"message"`
	// Categories are the categories it affects.
	Categories []Category `json:"categories"`
	// Repo is the repository it happened in, for per-repository problems.
	Repo string `json:"repo,omitempty"`
}

// Problem codes.
const (
	ProblemFetchTimeout      = "fetch_timeout"
	ProblemFetchFailed       = "fetch_failed"
	ProblemGHMissing         = "gh_missing"
	ProblemGHUnavailable     = "gh_unavailable"
	ProblemSimctlFailed      = "simctl_failed"
	ProblemSpotlightOff      = "spotlight_off"
	ProblemHistoryUnreadable = "history_unreadable"
)

// ProblemCodes lists every code, for the docs test.
var ProblemCodes = []string{ProblemFetchTimeout, ProblemFetchFailed, ProblemGHMissing, ProblemGHUnavailable,
	ProblemSimctlFailed, ProblemSpotlightOff, ProblemHistoryUnreadable}

// problems collects what a scan could not read, and prints each as a note on
// stderr, for people reading the table.
type problems struct{ list []Problem }

func (p *problems) add(pr Problem) {
	if pr.Categories == nil {
		pr.Categories = []Category{}
	}
	p.list = append(p.list, pr)
	fmt.Fprintln(os.Stderr, "note:", pr.Message)
}

// firstLine is the first line of an error, without the command that failed:
// gitx errors read "<command>: exit status 1: <stderr>".
func firstLine(err error) string {
	msg := err.Error()
	if i := strings.LastIndex(msg, ": exit status "); i >= 0 {
		if _, rest, ok := strings.Cut(msg[i+2:], ": "); ok && strings.TrimSpace(rest) != "" {
			msg = rest
		}
	}
	msg, _, _ = strings.Cut(strings.TrimSpace(msg), "\n")
	return msg
}

// spotlightOff tells whether Spotlight indexing is off for the startup disk.
func spotlightOff() bool {
	if !gitx.HasCommand("mdutil") {
		return false
	}
	out, err := gitx.Run("", nil, "mdutil", "-s", "/")
	return err == nil && strings.Contains(strings.ToLower(out), "disabled")
}
