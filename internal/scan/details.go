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
	// Branch is a worktree's branch; empty when detached.
	Branch string `json:"branch,omitempty"`
	// Worktree counts, set for every worktree whose folder still exists.
	CommitsAhead      *int `json:"commits_ahead,omitempty"`
	Unpushed          *int `json:"unpushed,omitempty"`
	Uncommitted       *int `json:"uncommitted,omitempty"`
	CommitsAfterMerge *int `json:"commits_after_merge,omitempty"`
	// LastActive is a worktree's last commit, checkout or staging.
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
	if !pr.MergedAt.IsZero() {
		t := pr.MergedAt
		d.MergedAt = &t
	}
	return d
}

func intPtr(n int) *int { return &n }

func timePtr(t time.Time) *time.Time {
	if t.IsZero() {
		return nil
	}
	return &t
}

// taskKeyOf ties a device to its task: the task's worktree when it still has
// one, so the worktree and its devices link up, or else its slug, so an
// emulator and a simulator of the same task do.
func taskKeyOf(task *Task) string {
	if task == nil {
		return ""
	}
	if task.Worktree != "" {
		return task.Worktree
	}
	return "task:" + task.Slug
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
	var worktrees []string
	for _, it := range items {
		if it.Category == CatWorktree && it.taskKey != "" {
			worktrees = append(worktrees, it.taskKey)
		}
	}
	for _, it := range items {
		if it.Category != CatDerivedData || it.Details.Project == "" {
			continue
		}
		for _, wt := range worktrees {
			if strings.HasPrefix(it.Details.Project, wt+string(filepath.Separator)) {
				it.taskKey = wt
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
