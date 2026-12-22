# mobclean for Mac

The native Mac app of mobclean: a SwiftUI app for macOS 26 (Swift 6) with a menu bar extra, a main
window and Settings. It runs the mobclean CLI and shows what it found; it never decides what to
remove on its own.

## Layout

| Folder | What it holds |
| --- | --- |
| `project.yml` | The [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec. The `.xcodeproj` is generated, not committed. |
| `MobcleanKit/` | Everything that is not a view: the `ScannerClient` protocol and its CLI and fixture implementations, decoding, formatting, view models. Covered by the coverage gate. |
| `MobcleanKit/Agents/` | What AI agents ask: the socket (`docs/agent-socket.md`), who may use it, and the requests with their approval. |
| `Mobclean/` | The app: SwiftUI views and assets. |
| `MobcleanUsage/` | The sandboxed program inside the app that has Google's Firebase SDK and sends usage data (`docs/analytics.md`). |
| `MobcleanKitTests/` | Unit tests, with Swift Testing. |
| `MobcleanUITests/` | End-to-end tests, with XCUITest, on fixtures. |
| `MobcleanViewTests/` | Tests hosted in the app: plural strings, the app delegate, the logos in the asset catalog, the About panel's credits, and off-screen renders of the screens to PNG files, to compare them with the design canvas. |
| `Fixtures/` | JSON shaped like the CLI's output (see `docs/cli-json.md`), one folder per scenario. A folder's `scan-2.json`, when it has one, is what every scan after the first finds. |
| `Mobclean/*.lproj/Credits.rtf` | What the About panel shows under the version, in each language: the credit for the Git and Android logos (CC BY 3.0), and whose trademarks the other logos are. A test fails until a new logo's name is in the three. AppKit picks the file by the language the app launched in, like the rest of the app menu. |
| `scripts/app-icon.sh` | Draws the app icon, the site's logo (`AppLogo`, simplified up to 32 px), into the asset catalog. Run it again when the logo changes. |
| `scripts/coverage-gate.sh` | Fails under 80% line coverage of `MobcleanKit`, measured with `xccov`. |

## Why XcodeGen

A plain YAML spec diffs and reviews well, there are no merge conflicts in a `project.pbxproj`, and
it needs nothing but `brew install xcodegen`. Tuist would bring its own toolchain and cache for a
project this small.

## Build and test

```bash
brew install xcodegen
cd app
xcodegen generate
xcodebuild build -project Mobclean.xcodeproj -scheme Mobclean -destination 'platform=macOS'
```

Unit tests and the coverage gate:

```bash
xcodebuild test -project Mobclean.xcodeproj -scheme MobcleanKit -destination 'platform=macOS' -resultBundlePath build/unit.xcresult
scripts/coverage-gate.sh build/unit.xcresult 80
```

The tests that open the app have a scheme of their own, `MobcleanE2E`, which CI runs on every pull
request: the end-to-end tests (`MobcleanUITests`, on `Fixtures/`), which take over the mouse and the
keyboard, and the ones hosted in the app (`MobcleanViewTests`: plural strings, the app delegate, the logos in the asset catalog and the About
panel's credits).
Testing the `Mobclean` scheme runs only `MobcleanKitTests`, so a broken plural or app delegate shows
up in CI, not there. To run some of them locally, name them:

```bash
xcodebuild test -project Mobclean.xcodeproj -scheme MobcleanE2E -only-testing:MobcleanUITests/SmokeTests -destination 'platform=macOS'
```

To look at the screens without a screen recording permission, render them off-screen into a folder:

```bash
TEST_RUNNER_SCREENSHOT_DIR=/tmp/mobclean-shots xcodebuild test -project Mobclean.xcodeproj -scheme MobcleanE2E -only-testing:MobcleanViewTests -destination 'platform=macOS'
```

The `app` workflow in `.github/workflows/app.yml` runs all of this on a macOS runner.

## Which mobclean it runs

`ScannerFactory` picks the scanner at launch:

- **Fixtures**, when `MOBCLEAN_FIXTURES=<folder>` is set or the app is launched with
  `-fixtures <folder>`. `MOBCLEAN_FIXTURE_DELAY_MS` slows every step down, to see the scanning and
  cleaning states. What each file of a fixture folder does is described in `FixtureScanner.swift`.
- **The CLI** otherwise: the binary named by `MOBCLEAN_CLI`, or `mobclean` on the `PATH`, in
  `/opt/homebrew/bin`, `/usr/local/bin` or `~/go/bin`. Bundling the CLI inside the app comes later.

`Fixtures/branches*` hold the finished branches: the whole flow (`branches`), two that changed since
the scan (`branches-skipped`), no GitHub (`branches-no-github`) and nothing to tidy (`branches-none`).

To run the app on fixtures from Xcode, add `-fixtures $(SRCROOT)/Fixtures/standard` to the scheme's
launch arguments.

## Requests of AI agents

`AgentService` listens for `mobclean mcp` from launch, except in tests and on fixtures. `AgentRequests`
holds each request: it scans again with a `git fetch`, waits for the user for 10 minutes from the
request's arrival, and runs the clean. Their scans and cleans and the user's wait for each other
(`WorkGate`), so one can start late. `AgentStore` keeps the connected agents, in `agents.json`.

`AgentReview` is what the screens go through: the menu bar panel (`AgentPanel`) and the sheet over the
main window with the full list (`AgentSheet`). It keeps two rules, so use it and not `AgentRequests`
to approve:

- A request that arrives never replaces what an open panel shows: it waits in a row at its end.
- Only what was on screen, as it was, can be approved, and only after a second there. No key approves.

With `Preferences.agentsRemoveWithoutAsking` on, `AgentRequests` removes a request's safe items on its own
right after the check (`AgentRequest.goesWithoutAsking`), and only then asks about the others. This never goes
through `AgentReview`. `mayStart` reads the setting again once nothing else runs; turning it off stops
what is going.

A request to restore or recreate (`AgentRequest.purpose`) is looked up in the history, not scanned, and
always waits: `AgentReview.approveBringingBack`, from the sheet only.

A notification says when a request is ready, and only opens it. When `mobclean mcp` finds the app closed
it opens it with `--opened-for-agent`: no window shows, and the notification says why it opened. Names
from the disk are shown with `Text(verbatim:)`, never as a localized key.

For previews and e2e, `MOBCLEAN_FIXTURE_REQUESTS=<file>` makes the requests of a JSON file arrive
(`Fixtures/agents/`). It only works on fixtures, whose scanner removes nothing real, and each request
still waits for the buttons: there is no switch that approves.

### Connecting an agent

`AgentConnector` is what Settings > Agents shows and does (`docs/mcp.md`, "Connecting an agent"). In
`MobcleanKit/Agents/Settings/`:

- `JSONSettings` and `TOMLSettings` read a whole settings file strictly, and give back the bytes to
  replace: ours only. Nothing is parsed and written again, so comments, order and unknown keys stay.
- `SettingsFile` writes over the very content that was read, or not at all.
- `AgentConnector` gives access in `AgentStore` before it writes the lines, and takes it back if they
  can't be written; disconnecting takes the access away first. `connect` takes the plan the screen
  showed, and does nothing when its lines are no longer those.

Its `home` has no default, so a test or a preview can't reach the user's files by accident. On fixtures,
`MOBCLEAN_FIXTURE_AGENTS_HOME=<folder>` (`Fixtures/agents-home`) gives Settings > Agents a **copy** of
that folder to edit, with the `agents.json` to start from.

## Privacy policy and terms

The window (`LegalView`, opened from Settings and the Help menu) draws the blocks
`mobclean privacy --json` and `mobclean terms --json` print; the CLI inside the app carries, downloads
and reads the texts (`docs/legal.md`). `LegalModel` asks for them only when the window opens or
changes text, and macOS never restores that window at launch: the privacy policy promises that the
app contacts mobclean.app only when a text is opened.

## Distribution

Developer ID, notarized, not sandboxed (but for `mobclean-usage.app` in it), updated with Sparkle: see `docs/distribution.md` and
`docs/release.md`. The `Embed the mobclean CLI` build phase (`scripts/embed-cli.sh`, needs Go)
compiles the CLI at the repository root as a universal binary into
`mobclean.app/Contents/Helpers/mobclean`; the Homebrew cask links it onto `PATH`.
`Mobclean/Info.plist` holds Sparkle's keys and `Mobclean/PrivacyInfo.xcprivacy` the privacy
manifest. `scripts/screenshots.sh` takes the release screenshots in every language.
