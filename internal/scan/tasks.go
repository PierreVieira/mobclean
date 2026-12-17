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
		task.Leaving = verdict == Remove
		if f.PR != nil {
			task.PR = f.PR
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
func (t TaskIndex) addBranches(repo string) {
	out, err := gitx.Git(repo, "for-each-ref", "refs/heads", "--format=%(refname:short)")
	if err != nil {
		return
	}
	for _, b := range strings.Split(out, "\n") {
		if b != "" {
			t.get(branchSlug(b)).Branch = true
		}
	}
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
