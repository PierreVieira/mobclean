# mobclean

<a href="docs/images/readme-hero-light.webp#gh-light-mode-only"><img alt="The mobclean Mac app, with what is safe to remove and what to review on the disk, and an example scan in Terminal" src="docs/images/readme-hero-light.webp#gh-light-mode-only"></a>
<a href="docs/images/readme-hero-dark.webp#gh-dark-mode-only"><img alt="The mobclean Mac app, with what is safe to remove and what to review on the disk, and an example scan in Terminal" src="docs/images/readme-hero-dark.webp#gh-dark-mode-only"></a>

Free the disk that AI coding agents fill on a mobile developer's Mac, with a Mac app or from Terminal.
See it work at **[mobclean.app](https://mobclean.app)**, in English, Brazilian Portuguese and Spanish.

Agents such as Claude Code, Codex, Grok Build and Antigravity can work in a git worktree per task. On a
mobile project each of those tasks also leaves its own build output, sometimes an Android
emulator or an iOS simulator, and Xcode DerivedData behind. Repeat that a few dozen times and the
disk is full. mobclean removes what is **provably** safe to remove, and shows you the rest.

```text
$ mobclean scan --scan-dir ~/StudioProjects --device-prefix MyApp_

Git worktrees
  REMOVE    9.3G  bp-hero                         PR #806 merged
  REMOVE    1.3G  watch-page-android-wide         PR #998 merged
  REVIEW    2.3G  bump-compose                    2 unpushed commit(s), no PR
  KEEP      5.8G  episode-vote                    PR #1020 open
  KEEP      4.1G  first-sync-indicator            in use by java (pid 4242)

Android emulators
  REMOVE    1.8G  MyApp_watch_page_android_wide   its task's PR #998 merged
  KEEP      2.2G  MyApp_episode_vote              its task's PR #1020 is open

Old toolchain versions
  REMOVE   21.3G  .gradle/caches/9.8.2            Gradle 9.8.2 caches; no project on this Mac uses that version
  REVIEW    2.5G  Library/Application Support/Google/AndroidStudio2026.1.1  settings and plugins of an Android Studio version you upgraded from

REMOVE frees 33.7G. REVIEW holds 4.8G more (--include-review).
```

## What makes it different

- **Decides by the pull request, not by git ancestry.** Squash and rebase merges never look merged
  to git, so most tools either miss them or ask you about every one. mobclean asks `gh` for the
  PR state, and still flags commits made after the PR merged that never reached a remote.
- **Follows the task to its devices.** An emulator or simulator named after a task
  (`MyApp_<task>`) is removed when that task's PR merged or its worktree goes, and kept while the
  task is alive. With `--device-prefix`, a device whose task left no worktree, branch or PR at all
  goes too.
- **Mobile toolchains.** DerivedData of projects that no longer exist, simulators nobody booted
  for a month, simulator runtimes no simulator uses, DeviceSupport of iOS versions your devices
  moved past (and, for review, the newest one), old Xcode archives, older copies of Xcode and Android Studio, Android Studio versions
  you upgraded from, system images no emulator uses, and Gradle versions no project on the Mac uses.
- **The big caches, only when you say so.** Gradle, Kotlin/Native, DerivedData of your live
  projects, JetBrains and Android Studio, Go, npm, Playwright and SwiftPM caches are listed with
  what removing each costs. They are never REMOVE, and are kept while their tool runs.
- **Never removes what is in use**: a worktree with a process working in it, or an app still
  running from its build, a locked worktree, a running emulator, a booted simulator.
- **Nothing is lost by accident.** Uncommitted work in a worktree is saved as a commit under
  `refs/mobclean/*` before the folder goes; branches of unmerged work are kept.
- **Finished branches, one by one.** Local branches with no worktree whose PR merged, or that hold
  nothing new, are listed too. Being old is never enough. They take no space, so a plain `clean`
  leaves them alone: you delete one by its id, or tick it in the app, never on GitHub, and
  `restore` brings it back.

## Install

mobclean runs on macOS and needs git and [`gh`](https://cli.github.com) signed in
(`gh auth login`). Without `gh` signed in, or for a repository with no GitHub remote,
squash-merged worktrees and branches show as REVIEW.

With [Homebrew](https://brew.sh):

```bash
brew install pierrevieira/tap/mobclean
```

From 1.0.0 this installs the mobclean app, which lives in the menu bar, and the `mobclean`
command from inside it. The app updates itself. For the command alone:

```bash
brew install pierrevieira/tap/mobclean-cli
```

### From source

If you'd rather build it, you need [Go](https://go.dev) 1.26.4 or newer
(`brew install go`, or the installer on [go.dev/dl](https://go.dev/dl/)):

```bash
go install github.com/PierreVieira/mobclean/cmd/mobclean@latest
```

That path starts with the release after 0.7.0. To build 0.7.0 itself, use
`go install github.com/PierreVieira/mobclean@v0.7.0`.

`go install` puts the binary in `~/go/bin`. If `mobclean` is not found, add that folder to your
`PATH` in `~/.zshrc`, then open a new terminal (or run `source ~/.zshrc`):

```bash
export PATH="$PATH:$HOME/go/bin"
```

## Use

```bash
mobclean                                   # scan the repository you are in (changes nothing)
mobclean scan --scan-dir ~/StudioProjects  # every repository in a folder
mobclean clean                             # remove the REMOVE items, after a confirmation
mobclean clean --include-review            # also the REVIEW items, but the caches in use day to day
mobclean clean --match watch-page --yes    # only matching items, no prompt
mobclean scan --json                       # for scripts and agents: each item has an id
mobclean clean --id 56dfee93291d           # exactly this item, REVIEW ones too
mobclean clean --id 56dfee93291d --yes --json  # and print what was removed as JSON
mobclean clean --id 76e3f6c8e293@b0edce0  # a branch, only if it is still at that commit
```

| Flag | Meaning |
| --- | --- |
| `--repo DIR` | Repository to scan (repeatable). Default: the one you are in. |
| `--scan-dir DIR` | Scan every repository under DIR, at any depth (repeatable). Not searched inside: repositories and linked worktrees, hidden folders (a hidden folder that is itself a repository is still scanned), `node_modules`, app and photo library bundles and the home folder's `Library`. A DIR that is a repository is only searched one level deep. |
| `--device-prefix P` | Devices named `P<task>` are task devices, e.g. `MyApp_`. Without it, mobclean matches device names to task names on its own and leaves unmatched devices alone, except simulators idle for `--sim-idle`. |
| `--worktree-dir DIR` | Extra folder, relative to a repo, where agents put worktrees. `.claude/worktrees` and `.worktrees` are always checked. |
| `--min-idle 24h` | Keep a worktree with no commits yet if it was active this recently. |
| `--sim-idle 720h` | List a simulator not tied to a task for review once it has not been booted for this long; `0` turns it off. |
| `--keep-branches` | Keep the local branch of a removed merged worktree. |
| `--no-branches` | Leave out the branches with no worktree. |
| `--branch-idle 2160h` | List a branch with no PR for review once untouched this long (90 days); `0`: never. |
| `--always-keep P` | Branches never to suggest (repeatable; `*` is any text). Replaces the default: `main`, `develop`, `release/*`. |
| `--all` | Also list devices that are kept, and branches checked out in a worktree. |
| `--id ID` | `clean`: remove exactly this item, by the `id` a scan printed (repeatable, or comma-separated). The only way to delete a branch; `ID@COMMIT` skips it if it has a new commit. `ID=VERDICT:REASON_CODE` skips the item if its verdict or reason changed since you saw it. See [Scripts and apps](#scripts-and-apps). |
| `--agent NAME` | `clean`: record in the history which AI agent asked. Every `--id` must then say what was approved, as `ID=VERDICT:REASON_CODE`. |
| `--fetch-timeout 60s` | Stop a repository's `git fetch` when it takes longer than this, and go on with the last fetch. Repositories are fetched four at a time. With a limit, the fetch can't ask for a password on the terminal: use an ssh agent or a credential helper. `0`: no limit. |
| `--no-discover` | Count only the scanned repositories as Gradle users, not every project Spotlight finds. |

A Gradle version counts as used when the wrapper of any project on the Mac names it, or of one of
its repository's worktrees: mobclean finds the projects with Spotlight, wherever they are, so you
don't have to scan them all. A version no project uses but that ran in the last three days is left
for review, since Spotlight does not see an unplugged disk. Where Spotlight can't answer (indexing
off), or with `--no-discover`, only the scanned repositories count, and that window is two weeks. A
version a running Gradle process uses is kept.

### Scripts and apps

The full JSON contract (every field, every exit code) is in [`docs/cli-json.md`](docs/cli-json.md).

`scan --json` prints an object: `repos` (what was scanned), `items`, and `problems`, what the scan
could not read (a `git fetch` that timed out, `gh` missing or signed out, `simctl` failing, Spotlight
off), each with a stable `code`, a message and the categories it affects. Each item has an `id` that stays the same while the item stays
where it is. Each item also has a `reason_code`, a stable snake_case code for its `reason`
(`pr_merged`, `unpushed_commits`, `device_running`, ...), for programs to translate and group by.
Its `details` carry the facts behind the verdict: the PR (number, url, state, merge time), branch
and commit counts of a worktree, when a device was last used, the version of a toolchain item, and
`linked`, the ids of the other items of the same task (a worktree with its emulator, simulator and
DerivedData). `clean --id <id>` (repeatable) removes exactly those items: a REVIEW item named by id is
removed without `--include-review`, since naming it is the decision, and a KEEP item never is (except
a device `recreate` made, which only `--id` removes). Pass
the same scan options as the scan that listed the ids (`--scan-dir`, `--all`, ...), or the items it
listed may not be found.

`clean --json` needs `--yes` and prints one object:

```json
{
  "removed": [{"id": "56dfee93291d", "name": "MobIdA-x", "path": "...", "bytes": 67112960}],
  "failed": [],
  "skipped": [{"id": "71290d3c29ca", "name": "iosApp-...", "reason": "kept: project still exists"}],
  "freed_bytes": 67112960,
  "free_before": 271224008704,
  "free_after": 271291109376
}
```

It exits 0 when everything asked for was removed, 1 when an item failed or was skipped, and 2 on a
usage error (then `error` says why).

Ctrl-C (or SIGTERM) during removal stops `clean` after the item it is removing, so nothing is left
half deleted; `clean --json` then reports `stopped: true` and the items `not_reached`, and exits 130
(143 for SIGTERM). A second Ctrl-C stops at once.

`--progress` makes `scan` and `clean` write what they are doing to stderr as it happens, one JSON
object per line: each phase of the scan, each item measured (and, while a big one is read, how much
was counted so far), and each item removal started, removed or failed, with its size. An app reads it
to show a live progress bar.

### Sizes

Sizes are what removing an item frees, not what `du` counts. On APFS a file can share its blocks
with clones (Xcode build products, Finder duplicates, Android Studio carrying its plugins over to a
new version), and `du` counts those blocks once per copy. mobclean reads the clone attributes of
each file, so an item's size leaves out blocks a clone or a hard link elsewhere keeps. The totals add
up the items together: blocks of pure clones (or hard links) split between two items are freed when
both go, so a total can be more than the sum of its rows. A clone that was modified afterwards only
counts the bytes it changed, so a total can also come out a little low. Simulator sizes come from
`simctl`.

### Privacy and terms

```bash
mobclean privacy              # the privacy policy, in your language
mobclean terms --lang pt-BR   # the terms of use; also en and es
```

Both are in the app too, in Settings and in the Help menu. The command sends no usage data. The app
shares some, such as how many scans and cleans you run, and reports its crashes; turn both off in onboarding or in
Settings > General ([`docs/analytics.md`](docs/analytics.md)). mobclean comes with
a copy of the texts and asks mobclean.app for the current one only when you open a text, never at
launch, during a scan or during a clean; `--offline` skips that too. See [`docs/legal.md`](docs/legal.md).

### Verdicts

| Verdict | Meaning | `clean` |
| --- | --- | --- |
| REMOVE | The work is merged, pushed or rebuilt on demand. | Removed |
| REVIEW | Removing may lose something: uncommitted changes, unpushed commits, settings, a download. | With `--include-review`; a build cache only by `--id` |
| KEEP | In use, running, locked, or its task is still open. | Never |

### What it looks at

| Category | REMOVE when | REVIEW when |
| --- | --- | --- |
| Git worktrees | PR merged; or no commits beyond the default branch and idle for `--min-idle` | PR closed; unpushed commits; uncommitted changes; commits after the PR merged |
| Git branches with no worktree (only by `--id`) | PR merged and nothing committed after it; or no commits beyond the default branch and idle for `--min-idle` | commits after the PR merged; PR closed; no PR and untouched for `--branch-idle`; unmerged, when GitHub can't be read |
| Leftover folders in `.claude/worktrees`, `.worktrees` | empty shells git no longer tracks | folders with files that are not worktrees |
| Android emulators (AVDs) | the task's PR merged or closed, or its worktree is being removed | the task left nothing but its name |
| iOS simulators | same as emulators | the simulator's runtime is unavailable; any other simulator not booted for `--sim-idle` |
| Xcode DerivedData | its project folder no longer exists | of a project that still exists, and the caches projects share (kept while Xcode runs) |
| Simulator runtimes | | no simulator is built on them (Xcode downloads them again when needed) |
| Xcode DeviceSupport | | every version; the newest of each device model is kept while Xcode runs |
| Xcode archives | | older than 90 days: they hold the only copy of that build's dSYMs |
| Xcode and Android Studio apps | | a copy older than another one installed (never the one `xcode-select` points to, nor a running one) |
| Android Studio | caches and logs of versions you upgraded from | settings and plugins of those versions |
| Android SDK system images | | no AVD uses them (AVDs are looked for in `ANDROID_AVD_HOME`, `$ANDROID_USER_HOME/avd` and `~/.android/avd`; when none is found, no image is listed) |
| Gradle | `caches/<v>`, `daemon/<v>`, `wrapper/dists/gradle-<v>` of versions no project on the Mac uses | those versions ran in the last three days (two weeks without Spotlight) |
| Build caches | | Gradle (`build-cache-1`, `modules-2`, `jdks`, `caches/<v>` of versions in use), Kotlin/Native (`~/.konan`), JetBrains and Android Studio caches (their local history stays), Go build cache, npm (`_cacache`, `_npx`), Playwright browsers, SwiftPM; kept while their tool runs |
| Agent data | | Antigravity browser recordings and backups |

Restoring a worktree mobclean removed, with the uncommitted work it saved (and the small files git
ignores, such as `.env`; whole ignored folders like `build/` are not kept). The copies are commits under
`refs/mobclean/` in the repository: they stay on this Mac unless you push every ref (`git push --mirror`),
which would send them, secrets included:

```bash
mobclean history                      # find its id
mobclean restore ID                   # on its branch, where it was
mobclean restore ID --branch NEW      # when its branch is checked out elsewhere
mobclean restore ID --path ../other   # somewhere else
```

The work is also a plain git ref, without mobclean: `git for-each-ref refs/mobclean/`, then
`git worktree add ../restored refs/mobclean/<name>-<time>`.

A deleted branch comes back at its commit, without being checked out. Its commit is kept under
`refs/mobclean/branches/` until you delete that copy:

```bash
mobclean restore ID                   # under its name
mobclean restore ID --branch NEW      # when the name is in use
mobclean delete-copies ID             # it can't be restored afterwards; --all for every branch
```

The app does the same from History, for worktrees and branches.

### History

`clean` records every item it removes in `~/Library/Application Support/mobclean/history.jsonl`
(`MOBCLEAN_HOME` moves it). `mobclean history` lists them, newest first, with `--json` for scripts. `mobclean restore ID` brings a removed
worktree back on its branch, with its uncommitted work; `history` lists that as `restored`.

Emulators and simulators are not backed up: their disks are large and rebuilt from a system image.
Before one goes, mobclean records its configuration: an emulator's whole `config.ini`, a simulator's
device type and runtime. `mobclean recreate ID` makes it again from that record, empty (`mobclean
history` prints the id; a name works too when only one kind of device had it):

- an emulator comes back with every setting it had (memory, storage, device), written from its
  saved `config.ini`; it needs neither `avdmanager` nor `sdkmanager`, only its system image, and
  the emulator makes a fresh data disk on first boot;
- a simulator is made with `simctl create`, with the same device type and runtime.

Its task may be done, but you asked for it back: later scans keep a recreated device, and only
`clean --id` removes it again. If the history can't be read, devices that would be removed wait for
review instead. `clean --json` returns each removed device's `device`: `recreate` (the mobclean
command) and `manual` (the same without mobclean: `simctl create`, or `sdkmanager` and `avdmanager`
for the image and profile only). `history --json` records carry `event`: `removed` or `recreated`.

## MCP server

`mobclean mcp` lets an AI agent see what mobclean would remove and, with the Mac app, ask you to remove
it, over [MCP](https://modelcontextprotocol.io). It opens no network port, needs no account, and removes
nothing by itself.

In the app, Settings > Agents finds Claude Code, Codex, Antigravity, Grok Build and Claude Desktop, shows the lines it
will add to their settings, and adds them when you say so. For any other agent, "Another agent" gives you
the command to add yourself. Or add it by hand:

```bash
claude mcp add --scope user mobclean -- mobclean mcp --agent claude-code
```

With the app's command, which is the one Homebrew's `mobclean` links, connect the agent in Settings > Agents
too, or every tool refuses it. Leave `--agent` out to only read. The command alone only reads either way.

| Tools | What they do | Who decides |
| --- | --- | --- |
| `scan`, `scan_status`, `explain_item`, `history` | Only read | mobclean doesn't ask |
| `clean` (with the app) | Asks to remove items a scan listed | You, in the app |
| `restore`, `recreate` (with the app) | Asks to bring back something from the history | Always you, in the app |
| `request_status` (with the app) | Says how a request is going | mobclean doesn't ask |

The app checks the items again before it shows them. "Remove without asking", in Settings > Agents, lets
the ones that are safe to remove go without asking; it is off by default, and items to review always wait
for you. The history shows which went how. The setting is no limit for an agent that can run commands:
that one can run `mobclean clean --yes` itself.

What the tools return, names and paths of your projects included, goes to the agent, and so can go to the
company that runs its model. See [`docs/mcp.md`](docs/mcp.md).

## Agent skill

[`skills/mobclean/SKILL.md`](skills/mobclean/SKILL.md) teaches Claude Code (or any agent that reads
skills) to scan, show you the report and remove only what you approve, with the MCP tools when it has them
and the command when it doesn't. Copy it into `~/.claude/skills/mobclean/`.

## License

MIT. The modules built into the command keep their own licenses, in
[`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).
