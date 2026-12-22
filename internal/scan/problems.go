package scan

import (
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
	// Repo is the repository it happened in, for per-repository problems
	// (the folder the Mac app shows it under).
	Repo string `json:"path,omitempty"`
}

// Problem codes.
const (
	ProblemFetchTimeout      = "fetch_timeout"
	ProblemFetchFailed       = "fetch_failed"
	ProblemBranchesFailed    = "branches_failed"
	ProblemWorktreesFailed   = "worktrees_failed"
	ProblemRepoNotFound      = "repo_not_found"
	ProblemGHMissing         = "gh_missing"
	ProblemGHUnavailable     = "gh_unavailable"
	ProblemSimctlFailed      = "simctl_failed"
	ProblemSpotlightOff      = "spotlight_off"
	ProblemHistoryUnreadable = "history_unreadable"
	ProblemAVDsNotFound      = "avds_not_found"
)

// ProblemCodes lists every code, for the docs test.
var ProblemCodes = []string{ProblemFetchTimeout, ProblemFetchFailed, ProblemBranchesFailed, ProblemWorktreesFailed, ProblemRepoNotFound,
	ProblemGHMissing, ProblemGHUnavailable,
	ProblemSimctlFailed, ProblemSpotlightOff, ProblemHistoryUnreadable, ProblemAVDsNotFound}

// problems collects what a scan could not read.
type problems struct{ list []Problem }

func (p *problems) add(pr Problem) {
	if pr.Categories == nil {
		pr.Categories = []Category{}
	}
	p.list = append(p.list, pr)
}

// firstLine is the first line of an error, without the command that failed:
// gitx errors read "<command>: exit status 1: <stderr>".
func firstLine(err error) string {
	msg := err.Error()
	if i := strings.Index(msg, ": exit status "); i >= 0 {
		if _, rest, ok := strings.Cut(msg[i+2:], ": "); ok && strings.TrimSpace(rest) != "" {
			msg = rest
		}
	}
	msg, _, _ = strings.Cut(strings.TrimSpace(msg), "\n")
	return msg
}

// spotlightOff tells whether Spotlight indexing is off for the volume user
// files are on: the Data volume on macOS 10.15 and later (/ is the sealed
// system volume), else the startup disk.
func spotlightOff() bool {
	if !gitx.HasCommand("mdutil") {
		return false
	}
	vol := "/System/Volumes/Data"
	if _, err := os.Stat(vol); err != nil {
		vol = "/"
	}
	out, err := gitx.Run("", nil, "mdutil", "-s", vol)
	return err == nil && strings.Contains(strings.ToLower(out), "disabled")
}
