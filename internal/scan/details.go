package scan

import (
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Details are the facts behind an item's verdict, for programs to show. Each
// category fills the fields that apply to it; the rest are left out.
type Details struct {
	// PR is the pull request of a worktree's branch, or of a device's task.
	PR *PRDetails `json:"pr,omitempty"`
	// Repo is a branch's repository.
	Repo string `json:"repo,omitempty"`
	// Branch is a worktree's branch, empty when detached, or the branch itself.
	Branch string `json:"branch,omitempty"`
	// DeletesBranch: removing this worktree deletes its branch too.
	DeletesBranch bool `json:"deletes_branch,omitempty"`
	// Worktree counts, set for every worktree whose folder still exists.
	CommitsAhead      *int `json:"commits_ahead,omitempty"`
	Unpushed          *int `json:"unpushed,omitempty"`
	Uncommitted       *int `json:"uncommitted,omitempty"`
	CommitsAfterMerge *int `json:"commits_after_merge,omitempty"`
	// Head and HeadDate are a branch's last commit, its whole hash.
	Head     string     `json:"head,omitempty"`
	HeadDate *time.Time `json:"head_date,omitempty"`
	// OnlyLocal is how many of a branch's commits exist only on this Mac.
	OnlyLocal *int `json:"only_local,omitempty"`
	// OnRemote is whether origin still had the branch at the last fetch.
	OnRemote *bool `json:"on_remote,omitempty"`
	// Worktree is the worktree that has a branch checked out.
	Worktree string `json:"worktree,omitempty"`
	// LastActive is a worktree's last commit, checkout or staging, or when a
	// branch last moved.
	LastActive *time.Time `json:"last_active,omitempty"`
	// LastUsed is when a device, DerivedData folder or Gradle version was last used.
	LastUsed *time.Time `json:"last_used,omitempty"`
	// Version of a toolchain item: Gradle, Android Studio, an app, a runtime,
	// DeviceSupport or a system image's API level.
	Version string `json:"version,omitempty"`
	// Project is the Xcode project a DerivedData folder was built from.
	Project string `json:"project,omitempty"`
	// Linked are the ids of the other items of the same task: a worktree, its
	// emulators, simulators and DerivedData.
	Linked []string `json:"linked,omitempty"`
}

// PRDetails is a pull request as the app shows it.
type PRDetails struct {
	Number int    `json:"number"`
	URL    string `json:"url,omitempty"`
	// State is OPEN, MERGED or CLOSED.
	State    string     `json:"state"`
	MergedAt *time.Time `json:"merged_at,omitempty"`
}

func prDetails(pr *PR) *PRDetails {
	if pr == nil {
		return nil
	}
	d := &PRDetails{Number: pr.Number, URL: pr.URL, State: pr.State}
	if t, err := time.Parse(time.RFC3339, pr.MergedAt); err == nil {
		d.MergedAt = timePtr(t)
	}
	return d
}

// JSONTime is how every time mobclean prints is written: UTC, whole seconds,
// which every RFC 3339 / ISO 8601 reader takes (Swift's .iso8601 rejects
// fractions of a second).
func JSONTime(t time.Time) time.Time { return t.UTC().Truncate(time.Second) }

func intPtr(n int) *int { return &n }

func timePtr(t time.Time) *time.Time {
	if t.IsZero() {
		return nil
	}
	t = JSONTime(t)
	return &t
}

// taskKeyOf ties a device to its task: the task's worktree, live or gone,
// so the worktree and its devices link up; or else its slug, so an emulator
// and a simulator of the same task do. A device named with --device-prefix
// whose task left nothing (task_gone) is keyed by the slug its name gives.
func taskKeyOf(task *Task, slugs []string, prefixed bool) string {
	switch {
	case task != nil && task.Key != "":
		return task.Key
	case task != nil:
		return "task:" + task.Slug
	case prefixed && len(slugs) > 0:
		return "task:" + slugs[0]
	}
	return ""
}

// realPath resolves symlinks (/tmp is /private/tmp) as far as the path
// exists, so two spellings of one folder compare equal even once it is gone.
func realPath(p string) string {
	p = filepath.Clean(p)
	if r, err := filepath.EvalSymlinks(p); err == nil {
		return r
	}
	parent := filepath.Dir(p)
	if parent == p {
		return p
	}
	return filepath.Join(realPath(parent), filepath.Base(p))
}

// newestFileTime is the newest change of the files directly in dir, which an
// emulator writes on every launch.
func newestFileTime(dir string) time.Time {
	var newest time.Time
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if info, err := e.Info(); err == nil && !e.IsDir() && info.ModTime().After(newest) {
			newest = info.ModTime()
		}
	}
	return newest
}

// linkTasks fills Details.Linked. DerivedData joins the task of the worktree
// its project lies in. Runs once the ids are known.
func linkTasks(items []*Item) {
	real := map[string]string{} // worktree key -> its real path
	for _, it := range items {
		if it.Category == CatWorktree && it.taskKey != "" {
			real[it.taskKey] = realPath(it.taskKey)
		}
	}
	for _, it := range items {
		if it.Category != CatDerivedData || it.Details.Project == "" {
			continue
		}
		project, best := realPath(it.Details.Project), ""
		for key, wt := range real {
			// Why: the longest match, for a worktree nested in another.
			if strings.HasPrefix(project, wt+string(filepath.Separator)) && len(wt) > len(best) {
				it.taskKey, best = key, wt
			}
		}
	}
	byTask := map[string][]*Item{}
	for _, it := range items {
		if it.taskKey != "" {
			byTask[it.taskKey] = append(byTask[it.taskKey], it)
		}
	}
	for _, group := range byTask {
		for _, it := range group {
			it.Details.Linked = nil
			for _, other := range group {
				if other != it {
					it.Details.Linked = append(it.Details.Linked, other.ID)
				}
			}
		}
	}
}
