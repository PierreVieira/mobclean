# Usage data and crash reports

The Mac app counts what people do with it, in Google Analytics, and reports its crashes, in Crashlytics (both
Firebase). One switch, on by default, turns off both: **Share usage data and crash reports**, on onboarding's
first screen and in Settings > General. The
`mobclean` command and `mobclean mcp` send nothing.

The privacy policy (`#usage`) describes exactly this. Change both together.

## When it sends

- Never before onboarding ends, so not before its first screen offered the switch.
- Never in debug builds, tests, previews or on fixtures, nor in a build without the Firebase project's
  `GoogleService-Info.plist`. Each of the two programs has its own, git-ignored; the release workflow writes them.
- Turning it off stops it at once, drops what was still to be sent and forgets the installation's ids. Turning it
  on again starts with new ones, for crash reports from the next launch on, since a running Crashlytics keeps its own
  in memory. A crash report already handed to Google's upload queue, while offline, can still go.
- A crash while it is off is erased at the next launch, so turning it on later doesn't send it.

## A program of its own

The app isn't sandboxed ([distribution.md](distribution.md)), and outside the sandbox Firebase
Analytics keeps its data in `~/Library/Application Support/Google/Measurement`, a folder it shares with
every other such app. Each app that opens it with another Firebase app id erases what was there, so
apps lose each other's events and one person counts as many
([firebase-ios-sdk#15599](https://github.com/firebase/firebase-ios-sdk/discussions/15599)).

So the Analytics SDK is only in `mobclean.app/Contents/Helpers/mobclean-usage.app` (`app/MobcleanUsage`), which is
sandboxed: its data is in `~/Library/Containers/io.github.pierrevieira.mobclean.usage`, and Google's code,
the one part of mobclean that isn't open source, can't read the user's files.

- `UsageHelper` starts it with the first event and writes it one line of JSON per event. It ends when
  the app does. The SDK sends in batches, so what was logged just before that is kept, and goes at the next
  launch, whose `app_launched` starts the helper again.
- Asked to forget, a running helper resets the SDK. One started only for that deletes the SDK's files without
  starting it, since the SDK would start collecting as it did the last time.
- It is an app, with no window and no Dock icon, and not an XPC service: in our tests the SDK never sent from one.
- The SDK logs `SecItemAdd (-34018)`: it wants a Keychain group to keep a Firebase installation id, which
  needs a provisioning profile. Analytics works without it.

## Crash reports

Crashlytics is in the app itself (`app/Mobclean/CrashReports.swift`), the only place that sees the app's crashes. It
can be: its code is open source, and it keeps its reports in a folder of this app,
`~/Library/Caches/com.crashlytics.data/io.github.pierrevieira.mobclean`. It goes without Google Analytics, so never add
`FirebaseAnalytics` to the `Mobclean` target: it would use the shared folder above.

- It has a Firebase app of its own in the same project, `io.github.pierrevieira.mobclean`.
- **It starts after the app finished launching** (`AppDelegate.whenLaunched`). Started in an `init`, before AppKit, the app
  never opens. So a crash before that isn't reported.
- The random id of the installation is in
  `~/Library/Application Support/io.github.pierrevieira.mobclean/com.crashlytics`.
- A report has the stack, the error's message, the Mac's model, memory and disk space, the versions, the language and the
  paths of the app's own binaries. So never put a name or a path in a `fatalError` or `precondition` message, and don't
  use `log`, `setCustomValue`, `setUserID` or `record(error:)`, which can carry them.
  The message of an error of macOS isn't ours, and could name a file: the policy says so.
- Sent reports pass through `~/Library/Caches/google-sdks-events`, a queue that apps with Google's SDKs share.
- `NSApplicationCrashOnExceptions` is on while it runs: AppKit hides Objective-C exceptions otherwise, and the app would
  go on in an unknown state, which isn't safe for one that removes files.
- The Keychain error above also happens here, so reports arrive and "crash-free users" doesn't.
- The release workflow uploads the symbols that turn addresses into functions and lines.

## Adding an event

Every event is a function of `UsageEvent` (`app/MobcleanKit/Usage/UsageEvent.swift`), with its row here; a
test checks both. Send kinds, counts and ranges. Never a name, a path, a branch, a repository, an error's
message, an exact size, or anything the user typed. A parameter shows in the reports only once it is
registered in Google Analytics as a custom dimension or metric (Admin › Custom definitions).

## Events

The SDK adds its own, such as `first_open` and `app_update`, and to each event the app's version, macOS's
version, the Mac's model and the language. Google works out the approximate place from the IP address.

| Event | When | Parameters |
| --- | --- | --- |
| `app_launched` | The app opens, onboarding done | `opened_for_agent`: `yes`, `no`; `scans`: `daily`, `weekly`, `manual` |
| `onboarding_finished` | The last step of onboarding, the first time | `github`: `cli`, `browser`, `none`; `folders`: how many |
| `scan_finished` | A scan ends, started by the user or in the background | `safe_items`, `problems`, `seconds`: numbers; `safe_size`: a range |
| `scan_failed` | A scan can't run | `reason`: `command_missing`, `other` |
| `clean_finished` | A clean ends | `by`: `user`, `agent`; `kind`: `items`, `branches`; `removed`, `failed`, `skipped`: numbers; `freed_size`: a range; `stopped`: `yes`, `no` |
| `item_brought_back` | A restore or a recreate ends | `how`: `restore`, `recreate`; `by`: `user`, `agent`; `worked`: `yes`, `no` |
| `agent_connected` | An agent gets access in Settings | `agent`: `claude-code`, `codex`, `antigravity`, `grok-build`, `claude-desktop`, `other` |
| `agent_disconnected` | It loses it | `agent`: the same |
| `agent_request_declined` | An agent's request is denied, or nobody answers it | `what`: `clean`, `restore`, `recreate`; `how`: `denied`, `expired` |

The ranges: `none`, `under_1_gb`, `1_to_5_gb`, `5_to_20_gb`, `20_to_100_gb`, `over_100_gb`.
