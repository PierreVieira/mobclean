# Releasing mobclean

mobclean ships as a Developer ID app, notarized by Apple, installed with Homebrew or from GitHub
Releases, and updated with Sparkle ([why](distribution.md)). One manual workflow releases
everything:

| What | Where it goes | Built by |
| --- | --- | --- |
| `mobclean-<version>.zip`: `mobclean.app`, universal, with the CLI in `Contents/Helpers/mobclean` | GitHub release | `release.yml`, job `app` |
| `appcast.xml`: Sparkle's feed, with the release notes in every language | GitHub release; the app reads `releases/latest/download/appcast.xml` | `release.yml`, job `app` |
| `mobclean_<version>_darwin_<arch>.tar.gz`: the CLI alone, signed and notarized | GitHub release | GoReleaser, job `release` |
| Cask `mobclean`: the app, and the `mobclean` command linked from inside it | `PierreVieira/homebrew-tap` | `packaging/homebrew/mobclean.rb.tmpl`, job `release` |
| Cask `mobclean-cli`: the command alone | `PierreVieira/homebrew-tap` | GoReleaser, job `release` |
| Screenshots in English, Brazilian Portuguese and Spanish | Workflow artifact | `app/scripts/screenshots.sh` |

Users of the old `mobclean` cask (the CLI only) get the app with the command on their next
`brew upgrade`; the two casks conflict, so a Mac has one or the other. The `mobclean` cask
leaves out `auto_updates` on purpose: with it, `brew upgrade` would skip those users.

## One-time setup

Everything here needs the Apple Developer account or the repository's settings, so the
maintainer does it; nothing in the repository holds a secret.

1. **Developer ID Application certificate.** Only the Account Holder can create one: in
   [Certificates](https://developer.apple.com/account/resources/certificates/list), add a
   *Developer ID Application* certificate (G2 Sub-CA), install it, then export it with its private
   key from Keychain Access as a `.p12` with a password.
2. **App ID.** Register `io.github.pierrevieira.mobclean` as an explicit App ID. Developer ID
   needs no provisioning profile while the app uses no restricted entitlement.
3. **App Store Connect API key** for `notarytool`: in
   [Users and Access → Integrations](https://appstoreconnect.apple.com/access/integrations/api), a
   Team key with the *Developer* role. Keep the `.p8`, its key ID and the issuer ID.
4. **Sparkle keys.** Run Sparkle's `generate_keys` once (it is in the Sparkle package Xcode
   downloads, under `artifacts/sparkle/Sparkle/bin`). It keeps the private key in the login
   keychain and prints the public key. `generate_keys -x sparkle.key` exports the private key.
   Lose it and installed apps can no longer update, so keep a copy somewhere safe.
5. **Repository secrets and variables** (Settings → Secrets and variables → Actions):

   | Name | Kind | Value |
   | --- | --- | --- |
   | `DEVELOPER_ID_P12_BASE64` | secret | `base64 -i developer-id.p12` |
   | `DEVELOPER_ID_P12_PASSWORD` | secret | the `.p12`'s password |
   | `NOTARY_KEY_P8_BASE64` | secret | `base64 -i AuthKey_XXXX.p8` |
   | `NOTARY_KEY_ID` | secret | the API key's ID |
   | `NOTARY_ISSUER_ID` | secret | the issuer ID |
   | `SPARKLE_ED_PRIVATE_KEY` | secret | the contents of `sparkle.key` |
   | `HOMEBREW_TAP_GITHUB_TOKEN` | secret | already set: Contents write on `homebrew-tap` |
   | `APPLE_TEAM_ID` | variable | the team ID shown on the certificate |
   | `FIREBASE_PLIST_BASE64` | variable | `base64 -i GoogleService-Info.plist`, of the Firebase app `io.github.pierrevieira.mobclean.usage` ([analytics.md](analytics.md)); its ids aren't secret |
   | `FIREBASE_CRASH_PLIST_BASE64` | variable | The same, of the Firebase app `io.github.pierrevieira.mobclean`, for crash reports |
   | `SPARKLE_PUBLIC_ED_KEY` | variable | the public key `generate_keys` printed |

## Release

Before the first one, the app has to start Sparkle's updater and run the CLI it carries; the
`app` job checks both and stops otherwise.

1. Write the release notes: the `# What's new in <version>` section of each file in
   `packaging/metadata/`. The workflow fails if one is missing. The appcast shows them in the
   user's language, English otherwise.
2. Refresh the copy of the privacy policy and the terms, if the site's changed
   ([legal.md](legal.md#refreshing-the-copy)).
   If `go.mod` changed, `THIRD_PARTY_LICENSES.md` goes with it, in the CLI's tarball and in the
   app's `Contents/Resources`: `go test -run TestThirdPartyLicenses -update ./cmd/mobclean` writes it, and
   the tests fail when it is out of date.
3. Actions → **release** → Run workflow, with the version and **publish off**. It tests, builds,
   signs, notarizes, staples and checks everything, then keeps the zip, appcast, CLI tarballs,
   casks and screenshots as workflow artifacts. Install the zip on a Mac and try it.
4. Run it again from `main` with **publish on** (it refuses any other branch). It tags
   `v<version>`, has GoReleaser publish the release with the CLI and push the `mobclean-cli`
   cask, puts the app's zip and appcast on the release, and pushes the `mobclean` cask. For the
   minute between the release and the app's zip, Sparkle finds no appcast and offers nothing.
   If a step fails, re-run the failed jobs: the tag, the uploads and the tap commit all accept a
   second run.

A version with a hyphen (`1.1.0-rc1`) is a pre-release: neither cask moves, and Sparkle's
`releases/latest` skips it.

## Locally

```bash
cd app && xcodegen generate
xcodebuild build -project Mobclean.xcodeproj -scheme Mobclean -destination 'platform=macOS'  # ad-hoc signed, CLI inside
scripts/screenshots.sh   # build/screenshots/<language>-<n>-<screen>.png
```

`scripts/screenshots.sh` opens the app and takes over the mouse and the keyboard: leave the Mac alone
while it runs. The screenshot tests need Screen Recording permission for the test runner (System Settings →
Privacy & Security); without it XCUITest can't create the images.

The README's opening image is the real app's window and the real command's table, on the app's example
data (part of it, for the table). After a change to how either looks, draw it again with `scripts/readme-hero/generate.sh` and
commit `docs/images`. It also brings the app to the front: keep the mouse and the keyboard still.
