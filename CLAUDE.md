# mobclean

- Mac app (`app/`): locally, run only the unit tests (scheme `MobcleanKit`, see `app/README.md`).
  Never run the `MobcleanE2E` scheme, `app/scripts/screenshots.sh` or `scripts/readme-hero/generate.sh`
  locally unless the user asks for it: they open the app on a Mac in use, and most take over its mouse
  and keyboard. The `app` workflow runs the `MobcleanE2E` tests on every pull request: still write or
  update them when behavior changes, check that they compile, and read their result in CI.

  ```bash
  cd app && xcodegen generate && xcodebuild build-for-testing -project Mobclean.xcodeproj -scheme MobcleanE2E -destination 'platform=macOS'
  ```
