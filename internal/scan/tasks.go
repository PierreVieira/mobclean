package scan

import (
	"fmt"
	"github.com/PierreVieira/mobclean/internal/gitx"
	"strings"
)

// Task ties a slug (from a worktree folder or branch) to what is known about it,
// so per-task devices can follow their task's fate.
type Task struct {
	Slug     string
	Worktree string // path, when a worktree of it is still there
	Leaving  bool   // that worktree is being removed in this run
	Branch   bool   // a local branch of it still exists
	PR       *PR    // its newest PR
	// Key groups the items of the task for Details.Linked: the path of its
	// worktree, live or gone, so a worktree and its devices share it.
	Key string
}

type TaskIndex map[string]*Task

func (t TaskIndex) get(s string) *Task {
	if task, ok := t[s]; ok {
		return task
	}
	task := &Task{Slug: s}
	t[s] = task
	return task
}

// addWorktree registers a worktree under its folder and branch slugs.
func (t TaskIndex) addWorktree(f WorktreeFacts, verdict Verdict) {
	slugs := []string{slugOfPath(f.Path)}
	if f.Branch != "" {
		slugs = append(slugs, branchSlug(f.Branch))
	}
	for _, s := range slugs {
		task := t.get(s)
		task.Worktree = f.Path
		task.Key = f.Path
		task.Leaving = verdict == Remove
		if f.PR != nil {
			task.PR = f.PR
		}
	}
}

// addGoneWorktree registers a worktree whose folder is gone, only so its
// devices link to its record: it decides nothing.
func (t TaskIndex) addGoneWorktree(path, branch string) {
	slugs := []string{slugOfPath(path)}
	if branch != "" {
		slugs = append(slugs, branchSlug(branch))
	}
	for _, s := range slugs {
		if task := t.get(s); task.Key == "" {
			task.Key = path
		}
	}
}

func (t TaskIndex) addPRs(prs PRIndex) {
	for s, pr := range prs.bySlug {
		task := t.get(s)
		if task.PR == nil {
			task.PR = &pr
		}
	}
}

// addBranches registers local branches, which also cover tasks done in place.
// It is false when git could not list them.
func (t TaskIndex) addBranches(repo string) bool {
	out, err := gitx.Git(repo, "for-each-ref", "refs/heads", "--format=%(refname:short)")
	if err != nil {
		return false
	}
	for _, b := range strings.Split(out, "\n") {
		if b != "" {
			t.get(branchSlug(b)).Branch = true
		}
	}
	return true
}

// find returns the first task one of the slugs names, longest slug first.
func (t TaskIndex) find(slugs []string) *Task {
	for _, s := range slugs {
		if task, ok := t[s]; ok {
			return task
		}
	}
	return nil
}

// distrustVanished holds back a device whose only reason to go is that nothing of its
// task was found, when the tasks could not all be read: a mistyped --repo, or gh signed
// out, makes every task look gone.
func distrustVanished(v Verdict, code ReasonCode, reason string, opts Options) (Verdict, ReasonCode, string) {
	if code == CodeTaskGone && opts.tasksUnread != "" {
		return Review, CodeTaskUnknown, "nothing of its task was found, but " + opts.tasksUnread
	}
	return v, code, reason
}

// decideDevice decides for an emulator or simulator made for one task. prefixed
// means the name matched a --device-prefix, so it surely belongs to some task.
func decideDevice(task *Task, running, prefixed bool) (Verdict, ReasonCode, string) {
	switch {
	case running:
		return Keep, CodeDeviceRunning, "running"
	case task == nil && prefixed:
		return Remove, CodeTaskGone, "no worktree, branch or PR is left of its task"
	case task == nil:
		return Keep, CodeNoTask, "not tied to a task"
	case task.Worktree != "" && !task.Leaving:
		return Keep, CodeTaskOpen, "its task's worktree is still there"
	case task.PR != nil && task.PR.State == "OPEN":
		return Keep, CodeTaskPROpen, fmt.Sprintf("its task's PR #%d is open", task.PR.Number)
	case task.PR != nil && task.PR.State == "MERGED":
		return Remove, CodeTaskPRMerged, fmt.Sprintf("its task's PR #%d merged", task.PR.Number)
	case task.PR != nil && task.PR.State == "CLOSED":
		return Remove, CodeTaskPRClosed, fmt.Sprintf("its task's PR #%d closed", task.PR.Number)
	case task.Leaving:
		return Remove, CodeTaskDone, "its task's worktree is being removed"
	case task.Branch:
		return Keep, CodeTaskBranch, "its task's branch still exists"
	default:
		return Review, CodeTaskUnknown, "its task has no worktree and no PR"
	}
}
