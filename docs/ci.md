# Continuous integration

| Workflow | What it does | On pull requests |
| --- | --- | --- |
| `ci` | The command: format, vet, tests, and GoReleaser's settings | Always; `test` is required |
| `app` | The Mac app: build, unit tests, coverage, strings, end-to-end tests, and the Homebrew cask | Always; `app` is required |
| `ai-review` | Claude reviews the pull request when it opens, pushes the fixes it can make and comments the rest | `review` is required |
| `merge-when-green` | Merges a labeled pull request | With the label |
| `release` | Builds and publishes a release ([release.md](release.md)) | Never: started by hand |

`main` only takes squash merges of pull requests with those three checks green. It doesn't require resolved
conversations: `merge-when-green` is what waits for them, and a merge by hand doesn't. A new or renamed workflow that
runs on pull requests also goes in the `workflow_run` list of `merge-when-green.yml`: without it, its completion doesn't
start the merge.

## Merge when green

Adding the `merge-when-green` label to a pull request makes the `merge-when-green` workflow squash merge it once every
check on its head commit has passed and every review conversation is resolved, then remove the label. The `create-pr`
skill (`.claude/skills/create-pr`) adds it.

It runs when the label is added and each time a pull request workflow completes, so the last check to finish is the one
that merges. GitHub loses some of those events, so it also checks every labeled pull request on each push to `main`, on
a schedule, and by hand: **Actions**, `merge-when-green`, **Run workflow**, with a number to check only that one.

- **A failed check** leaves the pull request open with the label on: a fix, or a green re-run, merges it.
- **An unresolved conversation**, with everything green, removes the label with a comment. Fix it or reply with why the
  code stays as it is, resolve it, and add the label again: resolving starts no workflow.
- **A merge GitHub refuses** (a conflict with `main`) also removes the label, with GitHub's reason in the comment.
- **Drafts** wait until they are ready. Pull requests from forks are never merged this way.

### Setup

Only the maintainer can do this, once:

1. Create a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new) restricted to
   this repository, with **Contents**, **Pull requests** and **Workflows** set to Read and write. Without Workflows,
   GitHub refuses to merge a pull request that changes `.github/workflows/`.
2. Save it as the `MERGE_WHEN_GREEN_TOKEN` secret. This asks for the value:

   ```bash
   gh secret set MERGE_WHEN_GREEN_TOKEN -R PierreVieira/mobclean
   ```

3. Create the label:

   ```bash
   gh label create merge-when-green -R PierreVieira/mobclean --color 0e8a16 --description "Squash merge once every check passes and every conversation is resolved"
   ```

The merge doesn't use `GITHUB_TOKEN` because a merge made with it starts no other workflow, so `main` would run no checks.
Until the secret is set, or once the token expires, the workflow fails with an error that names it.
