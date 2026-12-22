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
	CodeGitUnreadable      ReasonCode = "git_unreadable"
)

// Branches. They share pr_open, pr_merged, pr_closed, commits_after_merge,
// no_commits_*, git_unreadable and restored with worktrees.
const (
	CodeDefaultBranch   ReasonCode = "default_branch"
	CodeAlwaysKeep      ReasonCode = "always_keep"
	CodeCheckedOut      ReasonCode = "checked_out"
	CodeBranchActive    ReasonCode = "branch_active"
	CodeNoPRRecent      ReasonCode = "no_pr_recent"
	CodeNoPRIdle        ReasonCode = "no_pr_idle"
	CodeMergeUnknown    ReasonCode = "merge_unknown"
	CodeMergeUnverified ReasonCode = "merge_unverified"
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
	CodeSimUnavailable    ReasonCode = "simulator_unavailable"
	CodeIdleSimulator     ReasonCode = "idle_simulator"
	CodeIdleNoRecord      ReasonCode = "idle_no_record"
	CodeUsedRecently      ReasonCode = "used_recently"
	CodeNeverBooted       ReasonCode = "never_booted"
	CodeIdleCheckOff      ReasonCode = "idle_check_off"
	CodeNoUsageInfo       ReasonCode = "no_usage_info"
	CodeLastUseUnreadable ReasonCode = "last_use_unreadable"
	CodeRecreated         ReasonCode = "recreated"
	CodeRestored          ReasonCode = "restored"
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

// Developer caches (and live DerivedData and DeviceSupport).
const (
	CodeCacheInUse          ReasonCode = "cache_in_use"
	CodeCacheProcsUnread    ReasonCode = "cache_processes_unknown"
	CodeGradleBuildCache    ReasonCode = "gradle_build_cache"
	CodeGradleVersionCache  ReasonCode = "gradle_version_cache"
	CodeGradleDependencies  ReasonCode = "gradle_dependencies"
	CodeGradleJDKs          ReasonCode = "gradle_jdks"
	CodeKonanToolchain      ReasonCode = "konan_toolchain"
	CodeKonanDependencies   ReasonCode = "konan_dependencies"
	CodeDerivedDataLive     ReasonCode = "deriveddata_live"
	CodeDerivedDataShared   ReasonCode = "deriveddata_shared"
	CodeDeviceSupportNewest ReasonCode = "devicesupport_newest"
	CodeIDECache            ReasonCode = "ide_cache"
	CodeGoBuildCache        ReasonCode = "go_build_cache"
	CodeNPMCache            ReasonCode = "npm_cache"
	CodePlaywrightBrowser   ReasonCode = "playwright_browser"
	CodeSwiftPMCache        ReasonCode = "swiftpm_cache"
)

// Why a verdict was lowered from REMOVE to REVIEW, in Item.Downgrade: the
// item keeps the ReasonCode of its decision.
const (
	DowngradeHistoryUnreadable ReasonCode = "history_unreadable"
)

// Downgrades lists every downgrade, for the docs test.
var Downgrades = []ReasonCode{DowngradeHistoryUnreadable}

// Why clean skipped an id it was asked to remove. A branch checked out since
// the scan is skipped as checked_out, its own code.
const (
	CodeNotFound     ReasonCode = "not_found"
	CodeKept         ReasonCode = "kept"
	CodeNotRemovable ReasonCode = "not_removable"
	CodeNewCommit    ReasonCode = "new_commit"
	CodeChanged      ReasonCode = "changed"
)

// SkipCodes lists every code of a skipped id.
var SkipCodes = []ReasonCode{CodeNotFound, CodeKept, CodeNotRemovable, CodeNewCommit, CodeCheckedOut, CodeChanged}

// codeVerdicts is the verdict each code always comes with (before a
// downgrade): one table for the list, the tests and the docs.
var codeVerdicts = []struct {
	Code    ReasonCode
	Verdict Verdict
}{
	{CodeLocked, Keep}, {CodeInUse, Keep}, {CodePROpen, Keep}, {CodePRMerged, Remove}, {CodePRClosed, Review},
	{CodeCommitsAfterMerge, Review}, {CodeUncommittedChanges, Review}, {CodeUnpushedCommits, Review},
	{CodePushedNoPR, Review}, {CodeNoCommitsIdle, Remove}, {CodeNoCommitsActive, Keep}, {CodeWorktreeGone, Remove}, {CodeGitUnreadable, Review},
	{CodeDefaultBranch, Keep}, {CodeAlwaysKeep, Keep}, {CodeCheckedOut, Keep}, {CodeBranchActive, Keep},
	{CodeNoPRRecent, Keep}, {CodeNoPRIdle, Review}, {CodeMergeUnknown, Review}, {CodeMergeUnverified, Review},
	{CodeLeftoverEmpty, Remove}, {CodeLeftoverFiles, Review},
	{CodeDeviceRunning, Keep}, {CodeNoTask, Keep}, {CodeTaskGone, Remove}, {CodeTaskOpen, Keep},
	{CodeTaskPROpen, Keep}, {CodeTaskPRMerged, Remove}, {CodeTaskPRClosed, Remove}, {CodeTaskDone, Remove},
	{CodeTaskBranch, Keep}, {CodeTaskUnknown, Review}, {CodeSimUnavailable, Review},
	{CodeIdleSimulator, Review}, {CodeIdleNoRecord, Review}, {CodeUsedRecently, Keep}, {CodeNeverBooted, Keep},
	{CodeIdleCheckOff, Keep}, {CodeNoUsageInfo, Keep}, {CodeLastUseUnreadable, Keep}, {CodeRecreated, Keep}, {CodeRestored, Keep},
	{CodeProjectGone, Remove}, {CodeProjectExists, Keep}, {CodeRuntimeUnused, Review},
	{CodeDeviceSupportOld, Review}, {CodeArchiveOld, Review}, {CodeOlderAppCopy, Review}, {CodeAppRunning, Keep},
	{CodeStudioOldCaches, Remove}, {CodeStudioOldLogs, Remove}, {CodeStudioOldSettings, Review},
	{CodeImageUnused, Review}, {CodeGradleUnused, Remove}, {CodeGradleRecentRun, Review},
	{CodeGradleRunning, Keep}, {CodeGradleProcsUnread, Review}, {CodeAgentRecording, Review},
	{CodeAgentBackup, Review},
	{CodeCacheInUse, Keep}, {CodeCacheProcsUnread, Review}, {CodeGradleBuildCache, Review},
	{CodeGradleVersionCache, Review}, {CodeGradleDependencies, Review}, {CodeGradleJDKs, Review},
	{CodeKonanToolchain, Review}, {CodeKonanDependencies, Review}, {CodeDerivedDataLive, Review},
	{CodeDerivedDataShared, Review}, {CodeDeviceSupportNewest, Review}, {CodeIDECache, Review},
	{CodeGoBuildCache, Review}, {CodeNPMCache, Review}, {CodePlaywrightBrowser, Review}, {CodeSwiftPMCache, Review},
}

// ReasonCodes lists every code of an item, for the docs.
var ReasonCodes = func() []ReasonCode {
	codes := make([]ReasonCode, len(codeVerdicts))
	for i, cv := range codeVerdicts {
		codes[i] = cv.Code
	}
	return codes
}()

// VerdictOf is the verdict a code comes with; ok is false for an unknown code.
func VerdictOf(code ReasonCode) (v Verdict, ok bool) {
	for _, cv := range codeVerdicts {
		if cv.Code == code {
			return cv.Verdict, true
		}
	}
	return Keep, false
}
