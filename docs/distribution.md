# Distribution of mobclean 1.0.0

Can the mobclean Mac app ship on the Mac App Store, or should it ship as a notarized
Developer ID app? This page records what the App Sandbox allowed and refused on a real Mac,
and what we decided.

**Decision: Developer ID, notarized, installed with a Homebrew cask, updated with Sparkle.**
The Mac App Store would keep most of the cleaning, but it would take away the checks that make
mobclean safe: it could no longer see which processes work in a worktree, nor ask GitHub which
pull requests merged. The reasons are under [Recommendation](#recommendation).

## How it was measured

[`spikes/sandbox`](../spikes/sandbox) is a throwaway app, signed with only the entitlements a
Mac App Store build could ship without temporary exceptions:

| Target | Entitlements |
| --- | --- |
| App | `app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, `network.client` |
| Embedded helper (`Contents/Helpers/mobclean`, the Go CLI built from this repo) | `app-sandbox`, `inherit` |

It was run on macOS 27.3 with Xcode 27.3, on 2026-12-17:

1. `probe nogrant`: every probe with no folder granted.
2. `grant`: an open panel for each of `~/Library/Developer`, `~/.gradle`, `~/.android` and
   `~/StudioProjects`, each opened on that folder, so the user only presses **Grant**. The app keeps
   a security-scoped bookmark of each.
3. `probe`, in a new process: resolve the bookmarks, then every probe again.
4. `outside.sh` and the CLI's own `scan`, outside the sandbox, to compare with.

Before each probe, `fixtures.sh` makes throwaway things to delete (folders, a fake AVD, a git
repository with a worktree, a simulator), and `clean.sh` removes what is left. A probe passes only
when it did its job: a search with results, a deletion whose target is gone. The output, with the
home folder and account name redacted, is in [`spikes/sandbox/results`](../spikes/sandbox/results).

## Results

"Granted" is with the four folders granted and their bookmarks resolved in a later launch.

| What | No grant | Granted | Notes |
| --- | --- | --- | --- |
| Security-scoped bookmarks survive a relaunch | — | ✅ | All four resolved, none stale. |
| List `~/Library/Developer`, `~/.gradle`, `~/.android`, project folder | ❌ | ✅ | |
| List the home folder itself | ❌ | ❌ | Not granted, so not readable; only what was picked. |
| Read `~/.android/avd/*.ini` | ❌ | ✅ | |
| Delete folders and files inside a grant (`FileManager.removeItem`) | ❌ | ✅ | DerivedData-like folder, Gradle folder, AVD folder and `.ini`. |
| Move to Trash inside a grant | ❌ | ✅ | |
| A child process deleting inside a grant (`/bin/rm -rf`) | ❌ | ✅ | Grants are inherited by children. |
| `getattrlist` clone attributes (APFS sizing) | ✅ | ✅ | Metadata is readable even without a grant. |
| `du -sk` | ❌ | ✅ | |
| `/usr/bin/git`, `/usr/bin/xcrun` (the shims) | ❌ | ❌ | `xcrun: error: cannot be used within an App Sandbox.` |
| Xcode's git (`$(xcode-select -p)/usr/bin/git`) or the Command Line Tools' git | ✅ | ✅ | Must be called by full path. |
| `git worktree list`, `git status`, `git worktree remove` | ❌ | ✅ | |
| git with the real `HOME`, reading `~/.gitconfig` | ❌ | ❌ | `fatal: unable to access '~/.gitconfig'`. Running git with `GIT_CONFIG_GLOBAL=/dev/null` works, but drops the user's git config. |
| `git fetch` over HTTPS | ❌ | ✅ | Needs `network.client`. |
| `git fetch` over SSH | ❌ | ❌ | `~/.ssh` (keys, `known_hosts`) is unreadable. Most remotes on this Mac are SSH. |
| `simctl list` (Xcode's `simctl`, called directly) | ✅ | ✅ | Prints a spurious "not agreed to the Xcode license" warning, then works. |
| `simctl delete` | ✅ | ✅ | Deleted the throwaway simulator (checked gone with `simctl list`), even with no grant: CoreSimulator deletes it, not the app. |
| `mdfind` (Spotlight) | ❌ | ⚠️ | Returns only what is inside the grants: no results with no grant, 23 Gradle wrappers with the grants, 68 outside the sandbox. |
| `lsof` (cwd of every process) | ❌ | ❌ | `can't get PID byte count: Operation not permitted` |
| `ps` | ❌ | ❌ | Setuid, so the sandbox refuses to launch it. |
| `proc_listallpids` / `proc_pidinfo` in-process | ❌ | ❌ | Returns no processes. |
| `NSWorkspace.runningApplications` | ✅ | ✅ | Apps only, with no working folder: says nothing about a Gradle daemon or an agent. |
| `plutil`, `xcode-select -p` | ✅ | ✅ | |
| Homebrew's `gh` (`/opt/homebrew/bin/gh`) | ❌ | ❌ | Cannot even be found from inside the sandbox. |
| `gh` copied into the bundle as a helper | ✅ runs | ✅ runs | Signed out: `~/.config/gh` and gh's keychain item are out of reach. It would need its own sign-in. |
| Embedded Go helper, launched by the app | ✅ | ✅ | `mobclean version` works. |
| Embedded Go helper, launched from Terminal (`outside.sh`) | ❌ | ❌ | Exits with SIGTRAP (133): an `inherit` helper has no sandbox of its own to run in. |
| The CLI's `scan`, as it is today, as the helper | ❌ | ❌ | Finds nothing: `HOME` is the container, and git and xcrun come from the `/usr/bin` shims. |
| The CLI's `scan` with the real `HOME`, Xcode's git first on `PATH`, no global git config | ❌ | ⚠️ | Finds the repositories, emulators and DerivedData, but no simulators (it calls `xcrun`), no pull requests and no processes: see below. |

### What that last row means

The same `mobclean scan --all --scan-dir ~/StudioProjects`, outside and inside the sandbox, while
two other Claude Code sessions were working in their worktrees:

| Worktree | Outside the sandbox | Inside the sandbox |
| --- | --- | --- |
| `mac-app-5a588f` | KEEP, in use by a process (pid 9281) | **REVIEW**, 1 unpushed commit, no PR |
| `app-store-spike-cbf0b9` | KEEP, in use by a process (pid 9475) | **REVIEW**, pushed branch without a PR |
| `cli-1-0-4f1ed6` | KEEP, in use by a process (pid 9092) | **REVIEW**, 2 unpushed commits, no PR |

Inside the sandbox mobclean can't see who works in a worktree, nor the PR, so all three
worktrees in active use dropped from KEEP to REVIEW. "Clean the REVIEW ones too" would have deleted them while
the agents were working in them (uncommitted work is saved to `refs/mobclean/*` first, but the
agent's folder would be gone). Code changes could make these KEEP again, but that would mean
more REVIEW items and fewer REMOVE ones.

## What the Mac App Store route would mean

What users would do:

- Onboarding grants four folders, one open panel each (or the home folder once, which this spike
  did not measure). A project folder added later needs another panel. The grants show in
  Settings and can be taken back.
- The `mobclean` command can't come from the app: the helper crashes outside the app, so the CLI
  would still need the Homebrew cask, which is a separate install.
- Updates come from the App Store; no Sparkle.

What the app would lose or have to rebuild:

- **In-use detection.** No `lsof`, `ps` or process list at all. Worktrees where an agent, Gradle or
  an IDE is working could no longer be told apart, which breaks the promise "never removes what
  is in use". Running emulators could still be found from their lock files, and booted simulators
  from `simctl`.
- **Pull request state.** `gh` is unreachable. The app would need its own GitHub sign-in (OAuth
  device flow, token in the app's keychain) and the CLI would need to accept that token.
  Without it every squash-merged worktree is REVIEW, which is most of what mobclean frees.
- **SSH fetches and the user's git config.** `~/.ssh` and `~/.gitconfig` are out of reach: SSH
  remotes are not fetched (stale PR heads), and git runs without the user's `includeIf`,
  `safe.directory` or credential settings.
- **Spotlight across the Mac.** `mdfind` only sees inside the grants. "No project on this Mac uses
  Gradle 8.x" would no longer be true, so old Gradle versions would have to drop from REMOVE to
  REVIEW unless the whole home folder is granted.
- **CLI changes.** The CLI would have to call Xcode's git and `simctl` by full path instead of the
  `/usr/bin` shims, take the real home folder as a flag, and run git without the global config.
- **App Review risk.** The app would run tools from inside Xcode.app and delete simulators and
  other apps' data. Cleaners for Xcode data are on the store, but none that we know of runs
  `simctl delete` or `git worktree remove`; a rejection late in the 1.0.0 cycle is possible.

## Developer ID route

The app is signed with a Developer ID Application certificate, uses the Hardened Runtime, and is
notarized. It is not sandboxed, so the CLI runs exactly as it does in Terminal today and
nothing in the table above applies.

- **Install:** the `mobclean` cask in `PierreVieira/homebrew-tap` will need to change: today
  (`.goreleaser.yaml`) it installs only the CLI binary and strips its quarantine flag. For 1.0.0
  it will install `mobclean.app` and link `mobclean` from inside the bundle onto `PATH`, and a
  CLI-only package will serve people without the app. A download from GitHub Releases works too.
- **Updates:** Sparkle 2 with an EdDSA-signed appcast published with each GitHub release. The
  canvas's update screens (Settings, What's New) stay as designed. The new cask will need to
  declare `auto_updates true`, so that `brew upgrade` and Sparkle don't fight.
- **Permissions:** the app asks for Full Disk Access only if it ever needs a TCC-protected
  folder; for the folders above it needs nothing. The canvas's onboarding, which installs the
  Terminal command, stays as designed.
- **Gatekeeper:** a notarized app opens without the quarantine workaround the cask uses today,
  so that workaround goes.

What the user has to do in their Apple Developer account (no Developer ID certificate is on this
Mac today, only App Store distribution and development ones):

1. Create a **Developer ID Application** certificate (only the Account Holder can) and install it
   in the login keychain.
2. Create an **App Store Connect API key** with the Developer role for `notarytool`, or an
   app-specific password.
3. Register the app's bundle identifier (no provisioning profile is needed for Developer ID
   without restricted entitlements).

## Recommendation

Ship 1.0.0 as a **Developer ID app, notarized, distributed by Homebrew cask and GitHub Releases,
updated with Sparkle**:

1. Safety first: the sandbox removes the two signals mobclean decides by: who is using a
   worktree, and whether its PR merged. Rebuilding them (own GitHub sign-in) and working without
   the other (no process list at all) makes the app less safe, and less useful, than the CLI.
2. One install for app and command: the Mac App Store can't give users `mobclean` in Terminal,
   so Homebrew would still be needed alongside it.
3. Nothing to redesign: the canvas's onboarding (Terminal command install), Settings and
   What's New (Sparkle) already assume this route.
4. Less release risk: no App Review of a tool that runs git and simctl and deletes other apps'
   data.

A Mac App Store edition stays possible later as a smaller, sandboxed "Xcode and Gradle caches"
cleaner (DerivedData, simulators, AVDs, Gradle versions in granted folders), without worktrees.
Nothing in 1.0.0 blocks it.
