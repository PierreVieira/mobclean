package scan

// ReasonCode names one decision, the same in every language: the app
// translates and groups items by it. Reason is the English text for people.
// Codes are never renamed; a new kind of decision gets a new code.
type ReasonCode string

// Worktrees.
const (
	CodeLocked             ReasonCode = "locked"
	CodeInUse              ReasonCode = "in_use"
	CodePROpen             ReasonCode = "pr_open"
	CodePRMerged           ReasonCode = "pr_merged"
	CodePRClosed           ReasonCode = "pr_closed"
	CodeCommitsAfterMerge  ReasonCode = "commits_after_merge"
	CodeUncommittedChanges ReasonCode = "uncommitted_changes"
	CodeUnpushedCommits    ReasonCode = "unpushed_commits"
	CodePushedNoPR         ReasonCode = "pushed_no_pr"
	CodeNoCommitsIdle      ReasonCode = "no_commits_idle"
	CodeNoCommitsActive    ReasonCode = "no_commits_active"
	CodeWorktreeGone       ReasonCode = "worktree_gone"
)

// Leftover worktree folders.
const (
	CodeLeftoverEmpty ReasonCode = "leftover_empty"
	CodeLeftoverFiles ReasonCode = "leftover_files"
)

// Emulators and simulators.
const (
	CodeDeviceRunning     ReasonCode = "device_running"
	CodeNoTask            ReasonCode = "no_task"
	CodeTaskGone          ReasonCode = "task_gone"
	CodeTaskOpen          ReasonCode = "task_open"
	CodeTaskPROpen        ReasonCode = "task_pr_open"
	CodeTaskPRMerged      ReasonCode = "task_pr_merged"
	CodeTaskPRClosed      ReasonCode = "task_pr_closed"
	CodeTaskDone          ReasonCode = "task_done"
	CodeTaskBranch        ReasonCode = "task_branch"
	CodeTaskUnknown       ReasonCode = "task_unknown"
	CodeRuntimeGone       ReasonCode = "runtime_gone"
	CodeIdleSimulator     ReasonCode = "idle_simulator"
	CodeIdleNoRecord      ReasonCode = "idle_no_record"
	CodeUsedRecently      ReasonCode = "used_recently"
	CodeNeverBooted       ReasonCode = "never_booted"
	CodeIdleCheckOff      ReasonCode = "idle_check_off"
	CodeNoUsageInfo       ReasonCode = "no_usage_info"
	CodeLastUseUnreadable ReasonCode = "last_use_unreadable"
	CodeRecreated         ReasonCode = "recreated"
	CodeHistoryUnreadable ReasonCode = "history_unreadable"
)

// Xcode DerivedData and leftovers.
const (
	CodeProjectGone       ReasonCode = "project_gone"
	CodeProjectExists     ReasonCode = "project_exists"
	CodeRuntimeUnused     ReasonCode = "runtime_unused"
	CodeDeviceSupportOld  ReasonCode = "devicesupport_old"
	CodeArchiveOld        ReasonCode = "archive_old"
	CodeOlderAppCopy      ReasonCode = "older_app_copy"
	CodeAppRunning        ReasonCode = "app_running"
	CodeStudioOldCaches   ReasonCode = "studio_old_caches"
	CodeStudioOldLogs     ReasonCode = "studio_old_logs"
	CodeStudioOldSettings ReasonCode = "studio_old_settings"
	CodeImageUnused       ReasonCode = "image_unused"
	CodeGradleUnused      ReasonCode = "gradle_unused"
	CodeGradleRecentRun   ReasonCode = "gradle_recent_run"
	CodeGradleRunning     ReasonCode = "gradle_running"
	CodeGradleProcsUnread ReasonCode = "gradle_processes_unknown"
	CodeAgentRecording    ReasonCode = "agent_recording"
	CodeAgentBackup       ReasonCode = "agent_backup"
)

// Why clean skipped an id it was asked to remove.
const (
	CodeNotFound     ReasonCode = "not_found"
	CodeKept         ReasonCode = "kept"
	CodeNotRemovable ReasonCode = "not_removable"
)

// SkipCodes lists every code of a skipped id.
var SkipCodes = []ReasonCode{CodeNotFound, CodeKept, CodeNotRemovable}

// ReasonCodes lists every code, for the contract test and the docs.
var ReasonCodes = []ReasonCode{
	CodeLocked, CodeInUse, CodePROpen, CodePRMerged, CodePRClosed, CodeCommitsAfterMerge,
	CodeUncommittedChanges, CodeUnpushedCommits, CodePushedNoPR, CodeNoCommitsIdle,
	CodeNoCommitsActive, CodeWorktreeGone,
	CodeLeftoverEmpty, CodeLeftoverFiles,
	CodeDeviceRunning, CodeNoTask, CodeTaskGone, CodeTaskOpen, CodeTaskPROpen, CodeTaskPRMerged,
	CodeTaskPRClosed, CodeTaskDone, CodeTaskBranch, CodeTaskUnknown, CodeRuntimeGone,
	CodeIdleSimulator, CodeIdleNoRecord, CodeUsedRecently, CodeNeverBooted, CodeIdleCheckOff,
	CodeNoUsageInfo, CodeLastUseUnreadable, CodeRecreated, CodeHistoryUnreadable,
	CodeProjectGone, CodeProjectExists, CodeRuntimeUnused, CodeDeviceSupportOld, CodeArchiveOld,
	CodeOlderAppCopy, CodeAppRunning, CodeStudioOldCaches, CodeStudioOldLogs,
	CodeStudioOldSettings, CodeImageUnused, CodeGradleUnused, CodeGradleRecentRun,
	CodeGradleRunning, CodeGradleProcsUnread, CodeAgentRecording, CodeAgentBackup,
}
