# mobclean

- Mac app (`app/`): locally, run only the unit tests (scheme `MobcleanKit`, see `app/README.md`).
  Never run the `MobcleanE2E` scheme or `app/scripts/screenshots.sh` locally unless the user asks for
  it: they open the app and take over the mouse and the keyboard of a Mac in use. The `app` workflow
  runs the e2e tests on every pull request; still write or update them when behavior changes, check
  that they compile with `xcodebuild build-for-testing -scheme MobcleanE2E`, and read their result in CI.
