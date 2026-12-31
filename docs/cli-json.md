# mobclean JSON contract

This is what mobclean prints for programs: the Mac app, scripts and agents. Every command that
takes `--json` prints **one JSON document on stdout** (an object or an array, indented) and nothing
else there, except where an exit code table below says stdout is empty. Notes and warnings go to
stderr as plain text; a program may show or ignore them. `--help` (or `-h`) prints usage on stderr,
nothing on stdout, and exits 0, with or without `--json`. `--json=false` turns JSON off, as for any
boolean flag; the last `--json` given wins.

Rules a reader can rely on:

- Fields are only added, never renamed or removed, within a major version. Ignore fields you don't
  know.
- Lists are `[]`, never `null`, unless this document says a field can be missing.
- Sizes are bytes (`int64`). Times are RFC 3339 in UTC with whole seconds (`2026-12-17T20:30:42Z`),
  which ISO 8601 decoders such as Swift's `.iso8601` read. (History records written before 1.0 are
  printed the same way.)
- An `id` is 12 hex characters. It stays the same while the item stays where it is (same category,
  path and inode); an item removed and made again at the same path gets a new id. A branch's id
  depends on its repository and name only, so it stays the same when the branch gets a commit, or is
  deleted and made again; name the commit too (`ID@COMMIT`, see [clean](#clean---yes---json)).
- Fields marked *omitempty* are left out when empty.

Commands:

| Command | Prints | Section |
| --- | --- | --- |
| `mobclean scan --json` | one scan result: items and problems | [scan](#scan---json) |
| `mobclean clean --yes --json` | one clean result | [clean](#clean---yes---json) |
| `mobclean history --json` | array of history records | [history](#history---json) |
| `mobclean recreate ID\|NAME --json` | one recreate result | [recreate](#recreate-idname---json) |
| `mobclean restore ID\|NAME --json` | one restore result | [restore](#restore-idname---json) |
| `mobclean delete-copies --yes --json` | one result: the saved copies of deleted branches that went | [delete-copies](#delete-copies---json) |
| `mobclean privacy --json`, `mobclean terms --json` | a legal text | [privacy, terms](#privacyterms---json) |
| | a removed device's record, in clean and history | [device](#device) |
| | what a scan could not read, in scan and clean | [problems](#problems) |
| `scan --progress`, `clean --progress` | events on stderr while it works | [progress](#progress) |
| `mobclean version` | `mobclean <version>` as text | |

## scan --json

```bash
mobclean scan --json [--repo DIR]... [--scan-dir DIR]... [--all] [other scan flags]
```

Flags about [branches](#branches): `--no-branches` leaves them out; `--branch-idle 2160h` is how long
a branch with no PR goes untouched before it is REVIEW (default 2160h, 90 days; `0`: never);
`--always-keep PATTERN` (repeatable) names branches never to suggest. Patterns given replace the
defaults, `main`, `develop` and `release/*`, so pass the whole list; `--always-keep ""` alone means
none. `*` stands for any text, `/` included, and `?` for one character.

Prints one object:

| Field | Type | Meaning |
| --- | --- | --- |
| `repos` | array of string | The repositories scanned (from `--repo`, `--scan-dir`, or the current folder). |
| `items` | array | What was found, one object per item (fields below). Grouped by category in the order of the [Categories](#categories) table, and within a category in the order they were found. The table output (without `--json`) sorts by verdict and size; the JSON does not, so sort as you need. |
| `problems` | array | What the scan could not read; `[]` when nothing went wrong. See [problems](#problems). |

Before 1.0, `scan --json` printed the items array alone.

```json
{
  "repos": ["/Users/me/StudioProjects/app"],
  "items": [
  {
    "id": "7f263ec25c13",
    "category": "Git worktrees",
    "name": "bp-hero",
    "path": "/Users/me/StudioProjects/app/.claude/worktrees/bp-hero",
    "bytes": 9987654321,
    "reason": "PR #806 merged",
    "reason_code": "pr_merged",
    "details": {
      "pr": {
        "number": 806,
        "url": "https://github.com/me/app/pull/806",
        "state": "MERGED",
        "merged_at": "2026-12-15T14:02:11Z"
      },
      "branch": "feature/bp-hero",
      "commits_ahead": 3,
      "unpushed": 3,
      "uncommitted": 0,
      "commits_after_merge": 0,
      "last_active": "2026-12-15T16:58:40Z",
      "linked": ["899ebc567e06", "1f0c2a9b7d44"]
    },
    "verdict": "REMOVE"
  }
  ],
  "problems": []
}
```

Each item:

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | string | Stable id; pass it to `clean --id`. |
| `category` | string | One of the categories below. |
| `name` | string | What to show: a worktree folder, a branch, a device name, a path relative to the home folder. Not unique. |
| `path` | string | Absolute path of what removing the item deletes. For a worktree whose folder is already gone, the path it had. For a simulator runtime, its disk image. For a branch, its repository: deleting the branch removes no file there, so never measure or show it as what goes. |
| `bytes` | int64 | What removing this item alone frees (APFS clones and hard links shared with something outside it are not counted). `0` when unknown or empty, and for every branch. iOS simulators and simulator runtimes report the size `simctl` gives, which may count blocks shared with other items. |
| `reason` | string | Why the verdict, in English, for people. Wording may change; don't parse it. |
| `reason_code` | string | The same decision as a stable snake_case code; see [reason codes](#reason-codes). Translate and group by it. |
| `downgrade` | string | *omitempty.* Set when a safety check lowered a REMOVE decision to REVIEW; `reason_code` still names the decision. See [downgrades](#downgrades). |
| `details` | object | The facts behind the verdict; always present, `{}` when there are none. See [details](#details). |
| `verdict` | string | `REMOVE`, `REVIEW` or `KEEP`. |
| `by_id_only` | bool | *omitempty.* `true` on a cache in use day to day (build caches, DerivedData of a live project or shared by all, DeviceSupport of a device's newest system): only `--id` removes it, `--include-review` leaves it. |
| `backup_ref` | string | *omitempty.* Not set by a scan. |

Verdicts:

| Verdict | Meaning | Removed by `clean` |
| --- | --- | --- |
| `REMOVE` | The work is merged, pushed or rebuilt on demand. | Yes; a branch only when named by `--id` |
| `REVIEW` | Removing it may lose something. | With `--include-review`, or when named by `--id`; a branch, or an item with `by_id_only`, only by `--id` |
| `KEEP` | In use, running, locked, or still needed. Devices not tied to a task, recreated devices whose task is gone, and branches checked out in a linked worktree are listed only with `--all`; other KEEP items always are. | Never (except a recreated device, or a restored worktree or branch, named by `--id`) |

### details

Each category fills the fields that apply to it; every field is *omitempty*. A count of `0` is
printed (it is a fact); a field is missing when it does not apply or is unknown (a count git could
not give is missing, and the worktree is `git_unreadable`).

| Field | Type | Set for | Meaning |
| --- | --- | --- | --- |
| `pr` | object | Git worktrees, Git branches, Android emulators, iOS simulators | The pull request of the worktree's branch or of the branch: its open one if any, else the newest; a PR from another fork that only shares the name is ignored. For a device, the newest of its task. A worktree has none when its branch is the default one or matches `--always-keep` (their PRs merge the branch into another, and the branch is never deleted with the worktree), or when a merged PR is not its work: it has no commit of its own, the PR's last commit is not in this repository, or it holds pushed commits that are in neither the PR nor the default branch (the name was used again). Commits after the PR that were never pushed keep it, as `commits_after_merge`. Missing too when there is none, or `gh` could not be read. |
| `pr.number` | int | | PR number. |
| `pr.url` | string | | *omitempty.* Its GitHub page. |
| `pr.state` | string | | `OPEN`, `MERGED` or `CLOSED`. |
| `pr.merged_at` | string | | *omitempty.* When it merged. |
| `repo` | string | Git branches | The branch's repository. |
| `branch` | string | Git worktrees, Git branches | The checked-out branch, missing when detached; or the branch itself. |
| `deletes_branch` | bool | Git worktrees | *omitempty.* `true` when removing the worktree deletes its branch too: a REMOVE one, unless `--keep-branches` is given or the branch is the default one or matches `--always-keep`. |
| `head` | string | Git branches | The branch's last commit, its whole hash. Pass it back to `clean --id ID@COMMIT`. |
| `head_date` | string | Git branches | When that commit was made. |
| `only_local` | int | Git branches | Commits that exist only on this Mac: on no remote branch, not in the branch's PR, not in the default branch. When the PR's last commit is not in this repository, its commits count here too. |
| `on_remote` | bool | Git branches | Whether `origin` (GitHub) still has a branch of this name, as of the last `git fetch`. Missing when the repository has no `origin`. |
| `worktree` | string | Git branches checked out | The worktree that has it. |
| `commits_ahead` | int | Git worktrees, Git branches | Commits not in the default branch (`origin/HEAD`, else `origin/main`, `origin/master`, `main` or `master`). |
| `unpushed` | int | Git worktrees | Commits on no remote branch. After a squash merge the branch is often deleted, so its commits count here; see `commits_after_merge`. |
| `uncommitted` | int | Git worktrees | Changed and untracked files. |
| `commits_after_merge` | int | Git worktrees and branches whose PR merged | Commits on neither the merged PR's head nor a remote: work that would be lost. For a branch, commits in neither the PR nor the default branch, pushed or not; missing when the PR's last commit is not in this repository. |
| `last_active` | string | Git worktrees, Git branches | Last commit, checkout or staging in it; for a branch, its last commit or the last time it moved (its reflog), whichever is later. |
| `last_used` | string | Android emulators, iOS simulators, Xcode DerivedData, Gradle versions, Gradle and Kotlin/Native caches | When it was last used: an emulator's newest file change, a simulator's `lastUsedAt` (Xcode 15+), DerivedData's last access, a Gradle version's newest cache or daemon change. |
| `version` | string | Old toolchain versions, Xcode leftovers, Build caches | Android Studio, app, Gradle, runtime or DeviceSupport version; a system image's API level (`android-36`). Missing for archives. |
| `project` | string | Xcode DerivedData | The Xcode project or workspace it was built from. |
| `linked` | array of string | Any item of a task | Ids of the other items of the same task: a worktree (its folder there or gone), the emulators and simulators named after it, and the DerivedData built from inside it (symlinks resolved). An emulator and a simulator of a task that left no worktree link to each other. An id can name an item `--match` filtered out, or one listed only with `--all`. |

Worktrees whose folder is already gone (`worktree_gone`) only have `branch`.

### Reason codes

Each item has one `reason_code`, the decision behind its verdict. Codes are never renamed; a new
kind of decision gets a new code, so show an unknown code with its `reason` text. Each code always
comes with the verdict in its row, except when a [downgrade](#downgrades) lowered it to REVIEW.

| Code | Verdict | Category | Meaning |
| --- | --- | --- | --- |
| `locked` | KEEP | Git worktrees | The worktree is locked (`git worktree lock`). |
| `in_use` | KEEP | Git worktrees | A process works inside it. |
| `pr_open` | KEEP | Git worktrees, Git branches | Its branch's PR is open. |
| `pr_merged` | REMOVE | Git worktrees, Git branches | Its branch's PR merged (squash merges too). |
| `pr_closed` | REVIEW | Git worktrees, Git branches | Its PR was closed without merging. |
| `commits_after_merge` | REVIEW | Git worktrees, Git branches | The PR merged, but commits made after it were never pushed (for a branch: pushed or not). |
| `uncommitted_changes` | REVIEW | Git worktrees | It would go (PR merged, or no commits), but has uncommitted changes. |
| `unpushed_commits` | REVIEW | Git worktrees | Commits on no remote, and no PR. |
| `pushed_no_pr` | REVIEW | Git worktrees | Its branch is pushed, but has no PR. |
| `no_commits_idle` | REMOVE | Git worktrees, Git branches | No commits beyond the default branch, idle for `--min-idle`. |
| `no_commits_active` | KEEP | Git worktrees, Git branches | No commits yet, but active within `--min-idle`. |
| `worktree_gone` | REMOVE | Git worktrees | Its folder is already gone; only git's record is left. |
| `git_unreadable` | REVIEW | Git worktrees, Git branches | git could not count its changes or commits, or tell whether a branch is checked out (a command failed, or there is no default branch to count from: no `origin/HEAD`, `main` or `master`). |
| `default_branch` | KEEP | Git branches | The default branch. |
| `always_keep` | KEEP | Git branches | It matches an `--always-keep` pattern. |
| `checked_out` | KEEP | Git branches | Checked out, or being rebased or bisected, in the worktree `details.worktree`. In a linked worktree it is listed only with `--all`: the worktree's own item covers it. |
| `branch_active` | KEEP | Git branches | It moved within `--min-idle`. |
| `no_pr_recent` | KEEP | Git branches | No PR, and not untouched for `--branch-idle` yet (or `--branch-idle 0`). |
| `no_pr_idle` | REVIEW | Git branches | No PR, untouched for `--branch-idle`. |
| `merge_unknown` | REVIEW | Git branches | It has commits of its own and the repository's PRs could not be read, so a squash merge can't be told from unmerged work. At any age. |
| `merge_unverified` | REVIEW | Git branches | Its PR merged, but the PR's last commit is not in this repository (pushed from elsewhere, or "Update branch" on GitHub), so commits made after it can't be ruled out. |
| `leftover_empty` | REMOVE | Leftover worktree folders | An empty folder git no longer tracks. |
| `leftover_files` | REVIEW | Leftover worktree folders | A folder with files that is not a worktree. |
| `device_running` | KEEP | Android emulators, iOS simulators | The emulator runs, or the simulator is booted. A booted simulator not tied to a task is listed only with `--all`. |
| `no_task` | KEEP | Android emulators | Not tied to a task (listed with `--all`). A simulator not tied to a task gets one of the idle codes below instead. |
| `task_gone` | REMOVE | Android emulators, iOS simulators | Named with `--device-prefix`, and no worktree, branch or PR is left of its task. Only when the tasks were all read: every `--repo` is a repository, git listed the worktrees and branches of each, and the pull requests of each one that has a remote were read. |
| `task_open` | KEEP | Android emulators, iOS simulators | Its task's worktree is still there. |
| `task_pr_open` | KEEP | Android emulators, iOS simulators | Its task's PR is open. |
| `task_pr_merged` | REMOVE | Android emulators, iOS simulators | Its task's PR merged. |
| `task_pr_closed` | REMOVE | Android emulators, iOS simulators | Its task's PR was closed. |
| `task_done` | REMOVE | Android emulators, iOS simulators | Its task's worktree is removed in this same run. |
| `task_branch` | KEEP | Android emulators, iOS simulators | Its task's branch still exists. |
| `task_unknown` | REVIEW | Android emulators, iOS simulators | Its task has no worktree and no PR. Also a device named with `--device-prefix` whose task was not found while the tasks were not all read (`repo_not_found`, `worktrees_failed`, branches not listed, `gh_missing` or `gh_unavailable` for a repository with a remote, or no repository scanned): every task looks gone then. |
| `recreated` | KEEP | Android emulators, iOS simulators | You recreated it with `mobclean recreate`; only `clean --id` removes it. |
| `restored` | KEEP | Git worktrees, Git branches | You restored it with `mobclean restore`; only `clean --id` removes it (a restored worktree in use or locked, or a restored branch with new commits, keeps the code it would have). |
| `simulator_unavailable` | REVIEW | iOS simulators | `simctl` reports it unavailable: usually its runtime is not installed or its disk image is not mounted (the English `reason` quotes simctl's message). Reinstalling the runtime brings it back. |
| `idle_simulator` | REVIEW | iOS simulators | Not booted for `--sim-idle`. |
| `idle_no_record` | REVIEW | iOS simulators | Holds data but has no record of its last use. |
| `used_recently` | KEEP | iOS simulators | Booted within `--sim-idle` (listed with `--all`). |
| `never_booted` | KEEP | iOS simulators | Never booted, nearly empty (listed with `--all`). |
| `idle_check_off` | KEEP | iOS simulators | `--sim-idle 0` (listed with `--all`). |
| `no_usage_info` | KEEP | iOS simulators | This Xcode does not report when simulators were used (listed with `--all`). |
| `last_use_unreadable` | KEEP | iOS simulators | Its last-use date can't be read (listed with `--all`). |
| `project_gone` | REMOVE | Xcode DerivedData | The project it was built from no longer exists. |
| `project_exists` | KEEP | Xcode DerivedData | Not given anymore: a live project is `deriveddata_live`, or `cache_in_use` while something uses its folder. |
| `deriveddata_live` | REVIEW | Xcode DerivedData | Build output of a project that still exists. |
| `deriveddata_shared` | REVIEW | Xcode DerivedData | A cache all projects share (`*.noindex`). |
| `runtime_unused` | REVIEW | Xcode leftovers | A simulator runtime no simulator uses. |
| `devicesupport_old` | REVIEW | Xcode leftovers | DeviceSupport of an older system version of a device model. |
| `devicesupport_newest` | REVIEW | Xcode leftovers | DeviceSupport of the newest system version of a device model. |
| `archive_old` | REVIEW | Xcode leftovers | An archive over 90 days old; it holds that build's dSYMs. |
| `older_app_copy` | REVIEW | Old toolchain versions | A copy of Xcode or Android Studio older than another one installed. |
| `app_running` | KEEP | Old toolchain versions | That older copy is running. |
| `studio_old_caches` | REMOVE | Old toolchain versions | Caches of an Android Studio version you upgraded from. |
| `studio_old_logs` | REMOVE | Old toolchain versions | Logs of an Android Studio version you upgraded from. |
| `studio_old_settings` | REVIEW | Old toolchain versions | Settings and plugins of an Android Studio version you upgraded from. |
| `image_unused` | REVIEW | Old toolchain versions | An Android system image no emulator uses, in `ANDROID_AVD_HOME`, `$ANDROID_USER_HOME/avd` or `~/.android/avd` (each emulator found through its `.ini`, wherever its folder is). None is listed when no emulator is found at all (`avds_not_found`). |
| `gradle_unused` | REMOVE | Old toolchain versions | A Gradle version no project uses. |
| `gradle_recent_run` | REVIEW | Old toolchain versions | No known project uses it, but it ran recently. |
| `gradle_running` | KEEP | Old toolchain versions | A Gradle process of that version is running. |
| `gradle_processes_unknown` | REVIEW | Old toolchain versions | No known project uses it, but running processes could not be listed. |
| `agent_recording` | REVIEW | Agent data | Antigravity's browser recordings. |
| `agent_backup` | REVIEW | Agent data | An old Antigravity backup. |
| `gradle_build_cache` | REVIEW | Build caches | Gradle's `caches/build-cache-1`. |
| `gradle_version_cache` | REVIEW | Build caches | `caches/<v>` of a Gradle version that is not listed as unused. |
| `gradle_dependencies` | REVIEW | Build caches | Gradle's `caches/modules-2`. |
| `gradle_jdks` | REVIEW | Build caches | The JDKs Gradle downloaded (`jdks`). |
| `konan_toolchain` | REVIEW | Build caches | One Kotlin/Native compiler in `~/.konan`. |
| `konan_dependencies` | REVIEW | Build caches | `~/.konan/dependencies` (LLVM and others). |
| `ide_cache` | REVIEW | Build caches | Caches of a JetBrains IDE, or of the Android Studio version in use; its `LocalHistory` is left. |
| `go_build_cache` | REVIEW | Build caches | Go's build cache. |
| `npm_cache` | REVIEW | Build caches | npm's `_cacache` or `_npx`. |
| `playwright_browser` | REVIEW | Build caches | A browser Playwright downloaded. |
| `swiftpm_cache` | REVIEW | Build caches | `~/Library/Caches/org.swift.swiftpm`. |
| `cache_in_use` | KEEP | Build caches, Xcode DerivedData, Xcode leftovers | The tool it belongs to is running, or a process uses it. |
| `cache_processes_unknown` | REVIEW | Build caches, Xcode DerivedData, Xcode leftovers | Running processes could not be listed. |

### Downgrades

A downgrade keeps an item that would be removed for review, because something mobclean needs to be
sure could not be read. The item keeps its `reason_code` (such as `task_pr_merged`); its verdict is
REVIEW and `downgrade` says why.

| `downgrade` | Category | Meaning |
| --- | --- | --- |
| `history_unreadable` | Android emulators, iOS simulators | The history can't be read, so it may be a device you recreated. |

### Categories

The values are fixed; the app may translate them.


| `category` | Items |
| --- | --- |
| `Git worktrees` | Linked git worktrees of the scanned repositories. |
| `Leftover worktree folders` | Folders in `.claude/worktrees`, `.worktrees` and `--worktree-dir` that git does not know. |
| `Git branches` | Local branches with no worktree of their own. See [branches](#branches). |
| `Android emulators` | AVDs. |
| `iOS simulators` | Simulators (`simctl`). |
| `Xcode DerivedData` | Folders of `~/Library/Developer/Xcode/DerivedData`. |
| `Xcode leftovers` | Unused simulator runtimes, old DeviceSupport, archives over 90 days old. |
| `Old toolchain versions` | Android Studio folders of versions you upgraded from, older Xcode and Android Studio apps, unused system images, Gradle versions no project uses. |
| `Build caches` | What developer tools rebuild or download again: Gradle, Kotlin/Native, JetBrains and Android Studio, Go, npm, Playwright and SwiftPM. |
| `Agent data` | Large agent leftovers, such as Antigravity's browser recordings. |

### Branches

Branches are about tidiness, not space: `bytes` is always `0`, they add nothing to any total, and no
`clean` deletes one unless `--id` names it (not `clean`, not `clean --include-review`).

What decides, in this order:

1. KEEP: checked out, the default branch, an `--always-keep` pattern, an open PR.
2. REMOVE: its PR merged and nothing was committed after it, at any age.
3. KEEP: it moved within `--min-idle`.
4. REVIEW: git could not read something about it (`git_unreadable`).
5. REMOVE: no commits beyond the default branch.
6. REVIEW: commits after the merge, a PR closed without merging, or no PRs to read
   (`merge_unknown`).
7. No PR: REVIEW once untouched for `--branch-idle`, else KEEP.

Being old never makes one REMOVE, and neither does anything git could not tell. Only the newest
`--pr-limit` PRs (500) are read: a branch whose PR is older than those shows as having none. The
branch on GitHub is never deleted.

Exit codes:

| Code | When | stdout |
| --- | --- | --- |
| 0 | The scan ran, whatever it found or could not read. | The object (`items: []` when nothing was found). |
| 2 | Usage error: unknown flag, bad value, `--id` without `clean`. | Empty; the message is on stderr. |

A scan that could not read something still exits 0, and lists it in `problems` (and as a `note:`
line on stderr).

## clean --yes --json

```bash
mobclean clean --yes --json [--id ID[@COMMIT][=VERDICT:REASON_CODE]]... [--agent NAME [--request ID (--asked N | --without-asking)]] [--include-review] [the scan's flags]
```

Removes what the scan would and prints one object. `--json` needs `--yes`: a program can't answer
the confirmation. With `--id` (repeatable, or comma-separated), exactly those items are removed,
REVIEW ones too; pass the same scan flags (`--repo`, `--scan-dir`, ...) as the scan that printed
the ids, or they may not be found. `--id` and `--match` can't be combined.

A [branch](#branches) goes only by `--id`. `clean` scans again, so pass the commit the user saw,
`--id ID@COMMIT` with the scan's `details.head` (or its first 7 characters or more): a branch at
another commit by then is skipped as `new_commit`. Without `@COMMIT`, whatever commit it is at goes.
Its commit and its worktrees are checked once more right before it is deleted, and git itself refuses
if it moved in between, so a commit made meanwhile is never lost. Its commit is saved first, at
`backup_ref`, for [restore](#restore-idname---json).

### Stating what was approved

Naming a REVIEW item by `--id` removes it, so an item the user approved as REMOVE that became REVIEW
since would go too. To prevent that, add the `verdict` and `reason_code` the user saw:

```bash
mobclean clean --yes --json --id 7f263ec25c13=REMOVE:pr_merged
mobclean clean --yes --json --id 76e3f6c8e293@b0edce0=REMOVE:pr_merged   # a branch, with its commit
```

`clean` scans again. An item whose verdict or `reason_code` is another one by then, in either
direction, is skipped as `changed`, with its decision now in `item_verdict`, `item_reason_code`,
`item_reason` and `item_downgrade`; show it and ask again. The English `reason` is not compared, as
it counts days and commits: an item with two uncommitted files that has three by then is still
`uncommitted_changes`, and goes. A new problem reading PRs (`gh` signed out, say) can change a
decision too, and so skips the item.

- The check is made by the scan `clean` starts with, once for all items, not again before each one
  (a branch's commit and worktrees are). Run `clean` right after the approval.
- A worktree is read again right before it goes, approved or not. One with a new commit since that
  scan, or locked since, is left as it is, and so are a REMOVE one that has uncommitted work by then
  and one whose changes git can't read (there is no telling what a backup would miss): each is in
  `failed`, with an `error` that says what to do. A REVIEW one is saved as it is at that moment.
- Each id can have it or not. A verdict or code this version doesn't know matches no item, so its item
  is skipped. A value not written as `VERDICT:REASON_CODE` (capitals, then snake_case, digits
  allowed), or the same id given twice with a different commit or approval, at least one of them with
  an approval, is a usage error.
- For a branch, `@COMMIT` comes first: at another commit it is `new_commit`, and checked out it is
  `checked_out`, whatever its decision is.
- Versions before 1.0.0 remove nothing for an id written this way.

`--agent NAME` records in the [history](#history---json) which AI agent asked: the name of its
connection in mobclean, such as `claude-code` (up to 100 bytes, with no control characters). It decides
nothing. With it, every `--id` must state what was approved, and there must be at least one;
otherwise it is a usage error.

#### Answering a request

With `--agent`, the Mac app also says which [request](mcp.md#asking-to-remove) of that agent this
answers, for the history: `--request req-...`, and one of

- `--asked N`: the user was asked about N items (200 at most), and approved the ones named by `--id`;
- `--without-asking`: nobody was asked, as the user had chosen in the app. Every `--id` must then state
  `REMOVE`.

Anything else is a usage error. These say what happened; they give no permission.

`restore` and `recreate` take `--agent NAME` and `--request ID` too, always together. Each brings back one
item the user approved, so the history says 1 of 1.

### What clean prints

```json
{
  "removed": [
    {
      "id": "56dfee93291d",
      "name": "MyApp_watch_page",
      "path": "/Users/me/.android/avd/MyApp_watch_page.avd",
      "bytes": 1932735283,
      "device": {
        "kind": "android-emulator",
        "config": {"image.sysdir.1": "system-images/android-36/google_apis_playstore/arm64-v8a/"},
        "recreate": "mobclean recreate 56dfee93291d",
        "manual": "sdkmanager 'system-images;android-36;google_apis_playstore;arm64-v8a' && avdmanager create avd -n 'MyApp_watch_page' -k '...'",
        "note": "mobclean recreate brings it back empty with every setting of config; it needs its system image installed."
      }
    }
  ],
  "failed": [{"id": "1cee96f1c153", "name": "bump-compose", "error": "git worktree remove ...: ..."}],
  "skipped": [{"id": "71290d3c29ca", "name": "iosApp-abc", "reason": "kept: xcodebuild is running", "reason_code": "kept", "item_reason_code": "cache_in_use"}],
  "stopped": false,
  "not_reached": [],
  "freed_bytes": 1932735283,
  "free_before": 271224008704,
  "free_after": 273156743987
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `removed` | array | Items removed, in the order they went. |
| `removed[].id`, `.name`, `.path`, `.bytes` | | As in the scan. |
| `removed[].backup_ref` | string | *omitempty.* A worktree's uncommitted work, and the files git ignores that are 1 MiB or less (`.env`, `local.properties`), up to 200 files and 8 MiB in all, saved as a commit under `refs/mobclean/` before it went. A whole ignored folder (`build/`, `node_modules/`) and larger ignored files are not saved. A REMOVE worktree has it when it had such files. These refs stay on this Mac unless you push them: `git push --mirror` and a push of `refs/*` send them, secrets included, and the objects stay in `.git` until git collects them after the ref is deleted. A branch's commit, always, under `refs/mobclean/branches/`. |
| `removed[].device` | object | *omitempty.* How to make a removed emulator or simulator again; see [device](#device). |
| `failed` | array | Items that could not be removed: `id`, `name`, `error` (English text). |
| `skipped` | array | Requested ids not removed: `id`, `name` (*omitempty*: missing when the id was not found), `reason` (English text), `reason_code`, and `item_verdict`, `item_reason_code`, `item_reason`, `item_downgrade`, `worktree`, `head`, `head_date` (*omitempty*). |
| `skipped[].reason_code` | string | `not_found` (gone, made again, or other scan flags), `kept` (its verdict is KEEP), `not_removable` (mobclean can't delete it, or `@COMMIT` on something that is not a branch), `changed` (its verdict or reason is not the [approved](#stating-what-was-approved) one), and for branches `new_commit` (it is at another commit than the one scanned or named) and `checked_out` (a worktree has it). The rest of the batch is still removed. |
| `skipped[].item_reason_code` | string | *omitempty.* For `kept`: the item's own `reason_code`, such as `pr_open`. Also set, as the three below, on every skipped item found by the scan whose `--id` stated an approval; missing when it was skipped only as it was being removed. |
| `skipped[].item_verdict` | string | *omitempty.* With an approval stated: the item's verdict now, `REMOVE`, `REVIEW` or `KEEP`. |
| `skipped[].item_reason` | string | *omitempty.* With an approval stated: the item's `reason` now, in English. |
| `skipped[].item_downgrade` | string | *omitempty.* With an approval stated: the item's [downgrade](#downgrades) now. With it, `item_reason_code` can be the approved one while the verdict is not. |
| `skipped[].worktree` | string | *omitempty.* For `checked_out`: the worktree's path. |
| `skipped[].head` | string | *omitempty.* For `new_commit`: the commit the branch is at now. |
| `skipped[].head_date` | string | *omitempty.* For `new_commit`: when that commit was made. |
| `problems` | array | What the scan before the removal could not read; see [problems](#problems). |
| `stopped` | bool | `true` when SIGINT or SIGTERM stopped the clean, even during the last item; see [stopping](#stopping-a-clean). |
| `not_reached` | array | Items a stopped clean did not try: `id`, `name`, `bytes`. `[]` when it was not stopped. |
| `freed_bytes` | int64 | What the removals free together; can be more than the sum of `bytes` (blocks shared between removed items count once). |
| `free_before`, `free_after` | int64 | Free space on the data volume before and after; `0` when unknown. `free_after` waits a few seconds for macOS to release the space, except after a stop, when it is read at once. |
| `error` | string | *omitempty.* Set only on a usage error (exit 2). |

Exit codes:

| Code | When |
| --- | --- |
| 0 | Everything asked for was removed (or there was nothing to remove). |
| 1 | An item failed or was skipped. The object still lists what was removed. |
| 2 | Usage error; `error` says why, the lists are empty and nothing was removed. |
| 130, 143 | Stopped by SIGINT (130) or SIGTERM (143) during removal: `stopped` is `true`, and the object lists what was removed and `not_reached`. |

### Stopping a clean

Once removal begins, SIGINT (Ctrl-C) or SIGTERM asks `clean` to stop: it finishes the item it is
removing (a worktree is never left half deleted, its uncommitted work saved or not), records it in
the history, skips the rest, and prints the result with `stopped: true` and the items in
`not_reached` (empty when the signal came during the last item). A second signal also stops the
command removing the item and exits at once, with no JSON: that item may be partly gone and is not in
the history. Once removal is over (while `clean` waits for the free space to settle), a signal has
its usual effect. Before removal begins (while scanning), a signal ends `clean` at once, with nothing
removed and nothing on stdout. To stop the app's clean, send SIGTERM to the mobclean process.

Every removed item is also recorded in the [history](#history---json), including an item that
failed after its folder was already gone.

## problems

What a scan could not read, in `scan --json` and `clean --json` (`problems`). The scan still ran;
the items of the categories a problem names may be missing, or decided with less to go on.

```json
{
  "code": "fetch_timeout",
  "message": "git fetch of /Users/me/StudioProjects/app took more than 1m0s and was skipped: worktrees and branches are decided from what was fetched before (--fetch-timeout)",
  "categories": ["Git worktrees", "Git branches"],
  "path": "/Users/me/StudioProjects/app"
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `code` | string | Stable code, below; translate by it. |
| `message` | string | English, for people: what happened, what it changes, and how to fix it when there is a fix. |
| `categories` | array of string | The [categories](#categories) it affects. |
| `path` | string | *omitempty.* The repository, for a per-repository problem. |

With `--no-branches`, or in a `clean` without `--id`, no problem names `Git branches`.

Problem codes:

| `code` | Categories | Meaning |
| --- | --- | --- |
| `fetch_timeout` | Git worktrees, Git branches | `git fetch` of `path` took longer than `--fetch-timeout` (default 60s) and was stopped (SIGTERM, so git removes its lock files, then SIGKILL); worktrees and branches are decided from the last fetch. |
| `fetch_failed` | Git worktrees, Git branches | `git fetch` of `path` failed (offline, no access); same consequence. A repository with no `origin` remote isn't fetched and reports no problem: it is decided from its local refs. |
| `branches_failed` | Git branches | git could not list the branches of `path`: none of them is listed. |
| `worktrees_failed` | Git worktrees, Android emulators, iOS simulators | git could not list the worktrees of `path`: none of them is listed, and a device named with `--device-prefix` whose task was not found waits for review (`task_unknown`). |
| `repo_not_found` | Git worktrees, Git branches, Android emulators, iOS simulators | The `--repo` folder `path` is in no git repository: it is not scanned. Same consequence for the devices. |
| `gh_missing` | Git worktrees, Git branches, Android emulators, iOS simulators | `gh` is not installed (listed once, with no `path`): no PR is read, so squash-merged worktrees and branches come out as REVIEW and task devices can't follow their PR. |
| `gh_unavailable` | Git worktrees, Git branches, Android emulators, iOS simulators | `gh` failed for `path`: signed out, offline, or no GitHub remote. Same consequence. |
| `simctl_failed` | iOS simulators, Xcode leftovers | Xcode is selected (`xcode-select -p`) but `xcrun simctl` failed, for example because the Xcode license is not accepted (`sudo xcodebuild -license`): no simulator and no simulator runtime is listed. |
| `spotlight_off` | Old toolchain versions | Spotlight found no Gradle project and indexing is off on the Data volume, so only the scanned repositories count as using a Gradle version. |
| `avds_not_found` | Old toolchain versions | The SDK has system images but no emulator was found (in `ANDROID_AVD_HOME`, `$ANDROID_USER_HOME/avd` or `~/.android/avd`): images are not checked, since every one would look unused. |
| `history_unreadable` | Android emulators, iOS simulators | The history can't be read: devices that would be removed are downgraded to REVIEW (`downgrade: history_unreadable`). |

## device

A removed emulator or simulator's record, in `clean --json` (`removed[].device`) and in
`history --json` (`device`).

| Field | Type | Meaning |
| --- | --- | --- |
| `kind` | string | `android-emulator` or `ios-simulator`. |
| `config` | object | *omitempty.* An emulator's whole `config.ini`, key to value. |
| `device_type`, `runtime` | string | *omitempty.* A simulator's `simctl` device type and runtime identifiers. |
| `recreate` | string | The mobclean command that makes it again, empty: `mobclean recreate <id>`. |
| `manual` | string | *omitempty.* The same without mobclean: `xcrun simctl create ...`, or `sdkmanager ... && avdmanager ...` (image and device profile only). |
| `note` | string | *omitempty.* What `recreate` does not bring back, or what it needs first. |

## history --json

```bash
mobclean history --json
```

Prints the records of the history file (`~/Library/Application Support/mobclean/history.jsonl`,
or `$MOBCLEAN_HOME/history.jsonl`), newest first. `[]` when nothing was removed yet. A line that
does not parse (cut off by a crash while it was written) is skipped without a note.

```json
[
  {
    "time": "2026-12-17T23:30:42Z",
    "event": "removed",
    "id": "56dfee93291d",
    "category": "Android emulators",
    "name": "MyApp_watch_page",
    "path": "/Users/me/.android/avd/MyApp_watch_page.avd",
    "bytes": 1932735283,
    "device": {"kind": "android-emulator", "recreate": "mobclean recreate 56dfee93291d"}
  }
]
```

| Field | Type | Meaning |
| --- | --- | --- |
| `time` | string | When it happened. |
| `event` | string | `removed` (by `clean`), `recreated` (by `recreate`) or `restored` (by `restore`); `denied` or `expired`, a [request of an agent](#requests-that-changed-nothing) that changed nothing. Expect others in later versions. |
| `id` | string | The item's id when it was removed; for `recreated` and `restored`, the id of the new device, worktree or branch. Every deletion of one branch has the same id; `backup_ref` tells them apart. |
| `category`, `name`, `path` | string | As in the scan, at that time. |
| `bytes` | int64 | What it freed; `0` for `recreated` and `restored`. |
| `backup_ref` | string | *omitempty.* A removed worktree's saved uncommitted work; on a `restored` record, the saved work that was put back. For a branch, its saved commit. |
| `device` | object | *omitempty.* A removed device's [device](#device) record. |
| `repo` | string | *omitempty.* A worktree's or branch's repository (records from 1.0 on). |
| `branch` | string | *omitempty.* The branch a worktree was on when removed, or was restored onto; or the deleted or restored branch (records from 1.0 on). |
| `head` | string | *omitempty.* The commit a worktree was on, so `restore` can make its branch again after `clean` deleted it (records from 1.0 on). A branch's commit. |
| `reason_code` | string | *omitempty.* A deleted branch's, as in the scan. |
| `details` | object | *omitempty.* A deleted branch's [details](#details) at that time: its `pr`, `only_local` and the rest. |
| `git_config` | array of string | *omitempty.* A deleted branch's own git settings (its upstream), as `key=value`. `clean` removes them with the branch, as `git branch -d` does, and `restore` puts them back. |
| `agent` | string | *omitempty.* The agent connection that asked for it, from `--agent` (records from 1.0 on). Missing when no agent did. |
| `approved` | object | *omitempty.* What the user approved, when `clean --id` [stated it](#stating-what-was-approved) (records from 1.0 on). |
| `approved.verdict`, `approved.reason_code` | string | The item's verdict and reason code then, which were still so when it went. |
| `request` | object | *omitempty.* The agent's request this was part of, when `clean`, `restore` or `recreate` [was told](#answering-a-request) (records from 1.0 on). |
| `request.id` | string | `req-` and letters and digits. |
| `request.asked`, `request.approved` | int | *omitempty.* How many items the user could approve in that request (not the ones mobclean keeps), and how many they did. An approved item that `clean` then skipped has no record, so fewer records than `approved` is normal. |
| `request.without_asking` | bool | *omitempty.* `true` when it went without asking, as the user had chosen in the app; `asked` and `approved` are then missing. |
| `action` | string | *omitempty.* What a denied or expired request asked for, when it wasn't a removal: `restore` or `recreate`. |
| `items` | array of object | *omitempty.* What a denied or expired request asked for, one item with `action`: `id` and, when the app's scan had ended, `category`, `name`, `path`, `bytes`, `verdict` and `reason_code`. |
| `restorable` | bool | *omitempty.* Set on every deleted branch's record: whether its saved commit is still there. `false` once `delete-copies` deleted it; missing while its repository can't be read (moved, or on a disk that is not mounted), which says nothing about the copy. Offer a restore only when `true`. Read from git each time, not stored. |

Exit codes: 0 when the history was read (missing file: `[]`); 1 when it can't be read, with the
message on stderr and nothing on stdout; 2 on a usage error (text on stderr).

### Requests that changed nothing

An agent's request the user denied, or did not answer in 10 minutes, is one record: `event`, the
`agent`, the request's `id` (`req-` and letters and digits, so never an item's) and its `items`.
`category`, `name` and `path` are empty and `bytes` is 0.

```json
{
  "time": "2026-12-19T09:02:11Z", "event": "denied", "id": "req-5f0c8e1d2f3a4b5c", "agent": "codex",
  "category": "", "name": "", "path": "", "bytes": 0,
  "items": [{"id": "56dfee93291d", "category": "iOS simulators", "name": "iPhone 17", "verdict": "REVIEW", "reason_code": "sim_idle"}]
}
```

The app writes it, through a command made for it alone:

```bash
mobclean record-request '{"event": "denied", "id": "req-5f0c8e1d2f3a4b5c", "agent": "codex", "items": [{"id": "56dfee93291d"}]}'
```

It adds the time. Exit codes: 0 when recorded, 1 when the history can't be written, 2 for a record
with a missing, wrong or unknown field.

## restore ID|NAME --json

```bash
mobclean restore --json [--path DIR] [--branch NEW] [--agent NAME --request ID] ID|NAME
```

For a worktree, or a [deleted branch](#restoring-a-branch).

Brings a worktree `clean` removed back, from its history record: by id, or by name when only one
folder had that name. It makes the worktree again on its branch (or `--branch NEW`), in the folder it
was in (or `--path DIR`), and puts back the uncommitted files `clean` saved under `backup_ref`, as
uncommitted changes (changed, deleted and untracked files as they were; what was staged comes back
unstaged). When the branch is gone (`clean` deletes the branch of a merged worktree) it is made
again at the commit the worktree was on; `--branch NEW` starts the new branch there too, or from the
old branch when nothing else is known. It records a `restored` event in the history, and later scans
keep the worktree (`restored`) until `clean --id` removes it. Ctrl-C during a restore is held until it
finishes or undoes itself.

```json
{
  "category": "Git worktrees",
  "name": "bump-compose",
  "id": "5b0c8e1d2f3a",
  "path": "/Users/me/StudioProjects/app/.claude/worktrees/bump-compose",
  "repo": "/Users/me/StudioProjects/app",
  "branch": "feature/bump-compose",
  "head": "3b18e512dba79e4c8300dd08aeb37f8e728b8dad",
  "backup_ref": "refs/mobclean/bump-compose-20261217-183012",
  "uncommitted": 3
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `category` | string | `Git worktrees` or `Git branches`. |
| `name` | string | The folder's name, or the branch's. |
| `id` | string | Its id, as a later scan lists it. |
| `path` | string | Where it is; for a branch, its repository. |
| `repo` | string | Its repository. |
| `branch` | string | The branch it is on, or the branch restored. |
| `head` | string | The commit it is at. |
| `backup_ref` | string | *omitempty.* The saved work put back; missing when it had none (then only the worktree comes back, on its branch). For a branch, its saved commit; the copy stays. |
| `uncommitted` | int | Files changed, deleted or untracked in it now; `0` for a branch. |
| `error` | string | *omitempty.* Why it failed. |
| `error_code` | string | *omitempty.* For a branch, a stable code of why it was refused: `branch_exists` or `saved_copy_gone`. |
| `existing` | object | *omitempty.* For `branch_exists`, the branch that has the name. |
| `existing.branch`, `existing.head`, `existing.head_date` | string | Its name, its commit, and when that was made. |

For a worktree, it refuses, and changes nothing, when:

- the branch is checked out in another worktree: restore it onto a new branch with `--branch NEW`;
- the folder exists: pick another with `--path DIR`;
- the saved work no longer applies, because the branch moved on and changed the same lines:
  `--branch NEW` makes a new branch at the commit the worktree was on, where it applies;
- the history has no branch for it (a detached HEAD, or removed before 1.0) and `--branch` is not
  given;
- the branch is gone, nothing was saved, and its commit is no longer in the repository (git prunes
  unreachable commits after about two weeks).

### Restoring a branch

A branch `clean` deleted comes back at the commit it was at, under its own name or `--branch NEW`. It
is not checked out, nothing is pushed, and an existing branch is never moved. Its upstream comes back
only under its own name. ID restores its newest
deletion whose saved copy is still there; for an older one, pass that record's `backup_ref` in its
place. Later scans keep the branch (`restored`) until it gets new commits or `clean --id` deletes it.
`--path` is refused.

When a branch has the name already, it exits 1 with that branch's commit, so a program can show it
and ask for another name:

```json
{
  "error": "a branch named feature/hero already exists, at 92e9194a7; restore it under another name with --branch NEW",
  "error_code": "branch_exists",
  "existing": {
    "branch": "feature/hero",
    "head": "92e9194a7bbf0d0224238a66a9f85621593864d7",
    "head_date": "2026-12-18T09:12:40Z"
  }
}
```

`saved_copy_gone` means its saved commit was deleted (`restorable` was `false`).

Exit codes:

| Code | When | Object |
| --- | --- | --- |
| 0 | Restored and recorded. | The fields above. |
| 1 | Not found in the history, ambiguous name (`error` lists the ids), refused (above), or restored but not recorded. | Only `error`; or, when restored but not recorded, the fields above and `error`. |
| 2 | Usage error (not exactly one ID or name, unknown flag). | Only `error`. |

## delete-copies --json

```bash
mobclean delete-copies --yes --json ID|REF...
mobclean delete-copies --yes --json --all
```

Deletes the saved commits of deleted branches, for good: such a branch can't be restored, and commits
that were nowhere else go when git next cleans up. An ID names every copy of that branch, a REF (a
record's `backup_ref`) just one, and `--all` the copies of every deleted branch in the history. It
never touches a branch that exists, nor the saved uncommitted work of worktrees. `--json` needs
`--yes`. The history keeps the records, with `restorable: false`.

```json
{
  "deleted": [
    {
      "id": "76e3f6c8e293",
      "repo": "/Users/me/StudioProjects/app",
      "branch": "feature/hero",
      "head": "b0edce0f2a6d0c1b7f4f5d6c7a8b9c0d1e2f3a4b",
      "backup_ref": "refs/mobclean/branches/feature-hero-76e3f6c8e293-20261219-111634"
    }
  ],
  "failed": [],
  "not_found": []
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `deleted` | array | The copies deleted: `id`, `repo`, `branch`, `head` and `backup_ref`, as in the history. |
| `failed` | array | The copies that could not be deleted: the same fields, and `error`. |
| `not_found` | array of string | The ids and refs that name no saved copy (already deleted, say). |
| `error` | string | *omitempty.* In a failed copy, why; in the object, a usage error or a history that can't be read. |

Exit codes: 0 when everything named was deleted (with `--all`, also when there was nothing; `--all` leaves out repositories that can't be read); 1 when
something is in `failed` or `not_found`, or the history can't be read; 2 on a usage error.

## recreate ID|NAME --json

```bash
mobclean recreate --json [--agent NAME --request ID] ID|NAME
```

Makes a removed emulator or simulator again, empty, from its history record: by id, or by name
when only one kind of device had that name.

```json
{
  "name": "MyApp_watch_page",
  "kind": "android-emulator",
  "id": "a1b2c3d4e5f6",
  "path": "/Users/me/.android/avd/MyApp_watch_page.avd"
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `name` | string | The device's name. |
| `kind` | string | `android-emulator` or `ios-simulator`. |
| `id` | string | The new device's id, as a later scan lists it. Scans keep it (`KEEP`) until `clean --id` removes it. |
| `path` | string | The new device's folder. |
| `error` | string | *omitempty.* Why it failed. |

Exit codes:

| Code | When | Object |
| --- | --- | --- |
| 0 | Recreated and recorded. | The fields above. |
| 1 | The history can't be read; no removed device has that id or name; the name belongs to more than one kind of device (an emulator and a simulator of one task: `error` lists their ids, so ask the user to pick one and pass its id); not recreated (image or runtime missing, name taken); or recreated but not recorded. | Only `error`; or, when recreated but not recorded, the fields above and `error`. |
| 2 | Usage error (not exactly one ID or name, unknown flag). | Only `error`. |

## privacy|terms --json

```bash
mobclean privacy --json [--lang en|pt-BR|es] [--offline]
mobclean terms --json [--lang en|pt-BR|es] [--offline]
```

Prints the privacy policy or the terms of use, already read from Markdown. It asks
`https://mobclean.app` for the current text, for 3 seconds at most, so call it only when a person
opens the text; `--offline` never uses the network. How the copies work is in [legal.md](legal.md).

```json
{
  "text": "terms",
  "language": "en",
  "source": "site",
  "title": "Terms of use",
  "updated": "2026-12-18",
  "blocks": [
    {"type": "section", "anchor": "license", "title": [{"text": "The license"}]},
    {"type": "paragraph", "content": [
      {"text": "See the "}, {"text": "Privacy policy", "link": "/privacy"}, {"text": "."}
    ]}
  ]
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `text` | string | `privacy` or `terms`: the one asked for. |
| `language` | string | `en`, `pt-BR` or `es`. Without `--lang`: the terminal's locale (`LC_ALL`, `LC_MESSAGES`, `LANG`), or macOS's languages when none is set; English when there is no text in it. |
| `source` | string | Where this copy came from. `site`: mobclean.app answered now, with this text or that it didn't change. `saved`: the last text it answered with. `release`: the copy inside mobclean. |
| `title` | string | The text's title, in its language. |
| `updated` | string | The day it last changed, `YYYY-MM-DD`. |
| `blocks` | array | The text, top to bottom. |
| `blocks[].type` | string | `section` (a heading), `paragraph`, `list` or `callout` (a highlighted note). |
| `blocks[].anchor` | string | *omitempty.* A section's name in links. |
| `blocks[].title` | array of spans | *omitempty.* A section's or a callout's title. |
| `blocks[].content` | array of spans | *omitempty.* A paragraph, or the one a callout holds. |
| `blocks[].items` | array of arrays of spans | *omitempty.* A list's items, or those of the list a callout holds. |
| `error` | string | *omitempty.* Why there is no text. |

A span is a run of text in one style:

| Field | Type | Meaning |
| --- | --- | --- |
| `text` | string | The characters. |
| `bold`, `code` | bool | *omitempty.* How to draw them. |
| `link` | string | *omitempty.* `https://...`, `mailto:...`, or a legal text: `/privacy` or `/terms`, with or without a section's `#anchor`. |

Exit codes: 0 with the fields above, whatever the `source`; 1 when no copy can be read; 2 on a usage
error (unknown flag or language). For 1 and 2 the object has only `error`.

## progress

```bash
mobclean scan --json --progress
mobclean clean --yes --json --progress --id ID
```

With `--progress`, `scan` and `clean` write what they are doing to **stderr**, one JSON object per
line (NDJSON), as it happens; stdout is unchanged. Stderr can also carry plain-text notes
(`note: ...`, `warning: ...`): parse only lines that start with `{`, and show or ignore the rest.
Read stderr while the command runs, not after stdout ends: a reader that leaves it unread can fill
the pipe and stall mobclean. A reader that closes stderr only ends the events; the command goes on.

```json
{"event":"phase_start","time":"2026-12-17T21:46:11Z","phase":"measure","total":5,"known_bytes":0}
{"event":"measuring","time":"2026-12-17T21:46:11Z","phase":"measure","done":0,"total":5,"counted_bytes":2048}
{"event":"measured","time":"2026-12-17T21:46:11Z","phase":"measure","done":1,"total":5,"counted_bytes":4096,"id":"bde035a4a6f8","name":"two","bytes":4096}
{"event":"phase_end","time":"2026-12-17T21:46:11Z","phase":"measure","items":5,"elapsed_ms":280}
{"event":"clean_start","time":"2026-12-17T21:46:11Z","phase":"clean","total":2,"bytes":3153920}
{"event":"item_started","time":"2026-12-17T21:46:11Z","phase":"clean","done":0,"total":2,"id":"da991d3c3924","name":"one","bytes":3149824}
{"event":"item_removed","time":"2026-12-17T21:46:11Z","phase":"clean","done":1,"total":2,"id":"da991d3c3924","name":"one","bytes":3149824}
{"event":"item_started","time":"2026-12-17T21:46:11Z","phase":"clean","done":1,"total":2,"id":"bde035a4a6f8","name":"two","bytes":4096}
{"event":"item_failed","time":"2026-12-17T21:46:11Z","phase":"clean","done":2,"total":2,"id":"bde035a4a6f8","name":"two","error":"..."}
{"event":"clean_end","time":"2026-12-17T21:46:11Z","phase":"clean","total":2,"freed_bytes":3149824,"removed":1,"failed":1}
```

Every event has `event`, `time` and `phase` (the step it belongs to); the other fields depend on the event, and are left out when
they don't apply (a count of `0` is printed).

| `event` | Fields | When |
| --- | --- | --- |
| `phase_start` | `phase`, `repo` (per-repository phases), `total` (`measure`: items to measure), `known_bytes` (`measure`) | A step begins. |
| `phase_end` | `phase`, `repo`, `items` (items the step found, before `--match` and `--id` narrow them; for `measure`, items measured; for `history`, all items), `elapsed_ms` | The step ended. |
| `measuring` | `phase` (`measure`), `done`, `total`, `counted_bytes` | Items are being measured and more was counted: at most four a second, and none while the count stands still. A big item takes long with no `measured` event, and this one shows that the command is at work. |
| `measured` | `phase` (`measure`), `id`, `name`, `bytes`, `done`, `total`, `counted_bytes` | One item's size is known (`done` counts up). |
| `clean_start` | `phase` (`clean`), `total` (items to remove), `bytes` (the sum of their `bytes`: add up `item_removed.bytes` against it for a progress bar) | Removal begins. Not written when `clean` (without `--json`) has nothing to remove or the confirmation is declined. |
| `item_started` | `phase` (`clean`), `id`, `name`, `bytes`, `done` (items finished before it), `total` | An item's removal begins. |
| `item_removed` | `id`, `name`, `bytes`, `done`, `total` | It is gone. |
| `item_failed` | `id`, `name`, `error`, `done`, `total` | It could not be removed. |
| `item_skipped` | `id`, `name`, `error`, `done`, `total` | A branch left alone: it got a commit, or was checked out, right before its deletion. `skipped` of the result says which. |
| `clean_end` | `phase` (`clean`), `total`, `removed`, `failed`, `skipped`, `freed_bytes` (what was freed, clones shared between removed items counted once, so it can differ from the sum); when stopped, `stopped` and `not_reached` | Removal ended. |

| Field | Type | Meaning |
| --- | --- | --- |
| `event` | string | The kind of event, above. |
| `time` | string | When it was written. |
| `phase` | string | The step; see the phases below. |
| `repo` | string | The repository of a per-repository phase. |
| `items` | int | What the phase found. |
| `elapsed_ms` | int | How long the phase took, in milliseconds. |
| `done`, `total` | int | Progress through a phase or a clean. |
| `id`, `name` | string | The item, as in the scan. |
| `bytes` | int64 | The item's size; for `clean_start`, the sum of the items' sizes. |
| `known_bytes` | int64 | Only in the `phase_start` of `measure`: what the items it does not measure hold, their size being known already (simulators and runtimes). An app that knows what the items held at the last scan expects `counted_bytes` to end near that sum less `known_bytes`. |
| `counted_bytes` | int64 | What the `measure` phase counted so far, over all its items; it never goes down, and ends at the sum of the `bytes` of the `measured` events. While an item is read, bytes it shares with a clone or a hard link are not in it yet. |
| `freed_bytes` | int64 | What the clean freed in all; only in `clean_end`. |
| `removed`, `failed`, `skipped` | int | How many items went, how many could not, and how many were left alone (`skipped` counts `item_skipped` events, not the ids skipped before removal began). |
| `stopped` | bool | *omitempty.* `true` when a signal stopped the clean. |
| `not_reached` | int | *omitempty.* How many items a stopped clean did not try. |
| `error` | string | Why an item failed or was skipped. |

Phases, in the order they run (`fetch`, `pull_requests`, `branches`, `worktrees` and `leftovers`
once per repository, with `repo`; `fetch` is skipped with `--no-fetch`):

| `phase` | Command | What it does |
| --- | --- | --- |
| `processes` | scan, clean | Lists running processes, to keep what is in use. |
| `fetch` | scan, clean | `git fetch --prune` of the repository. Runs for every repository first, up to four at once, so `fetch` events of several repositories interleave. |
| `pull_requests` | scan, clean | Reads its pull requests with `gh`. |
| `branches` | scan, clean | Decides its branches, and ties devices to tasks by them. |
| `worktrees` | scan, clean | Decides its worktrees. |
| `leftovers` | scan, clean | Looks for leftover folders. |
| `emulators` | scan, clean | Android emulators. |
| `simulators` | scan, clean | iOS simulators (`simctl`). |
| `deriveddata` | scan, clean | Xcode DerivedData. |
| `xcode` | scan, clean | Runtimes, DeviceSupport, archives, older Xcode copies. |
| `toolchain` | scan, clean | Android Studio, system images, Gradle (Spotlight). |
| `build_caches` | scan, clean | Developer caches. |
| `agent_data` | scan, clean | Agent leftovers. |
| `history` | scan, clean | Gives items their ids, keeps devices you recreated, links each task's items. |
| `measure` | scan, clean | Sizes the items whose size is not known yet (`clean --id`: only the named ones); branches have none. Simulators and runtimes are sized by `simctl` and get no `measured` event, so `total` can be less than the number of items. |
| `clean` | clean | Removes the items: the phase of `clean_start`, `item_*` and `clean_end`, which have no `phase_start`/`phase_end` of their own. |
| `settle` | clean | Waits for macOS to free the space, before reading `free_after`. |

