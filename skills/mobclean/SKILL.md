---
name: mobclean
description: Free disk space on a mobile developer's Mac with the mobclean CLI - worktrees whose PR merged, task emulators and simulators, DerivedData, Xcode leftovers, old Gradle and Android Studio versions - and delete finished git branches. Use when the user asks to clean up disk space, worktrees, branches, emulators, simulators, DerivedData or Gradle caches, or says the disk is full.
---

# mobclean

mobclean finds what AI coding agents and mobile toolchains leave on a Mac and decides, item by item,
whether it can go: `REMOVE` (safe), `REVIEW` (may lose something) or `KEEP` (in use or needed).
It removes nothing without being asked.

## Steps

1. Scan, as JSON. Pass the repositories the user works in (ask if unknown):

   ```bash
   mobclean scan --json --scan-dir ~/StudioProjects
   ```

   The output is an object: `items`, and `problems` the scan could not read. Tell the user about
   each problem first (its `message` says what it changes and how to fix it).
   Add `--device-prefix MyApp_` when the user names task devices with a prefix. The JSON fields,
   verdicts and exit codes are described in `docs/cli-json.md` of the mobclean repository.

2. Show the user a short report: per category, the REMOVE items and their sizes, then the REVIEW
   items with their `reason`. Group similar items by `reason_code` (for example every
   `pr_merged` worktree together). Use `details` for the facts (`details.pr.url`, `details.unpushed`,
   `details.uncommitted`), and show items in `details.linked` together: they belong to one task. Say how much REMOVE frees. Don't list KEEP items unless asked.

   Report `Git branches` apart: they take no space, so they are tidiness, not disk. Give each
   one's `details.repo`, PR and `head_date`, and say when `details.only_local` is above 0: those
   commits exist only on this Mac.

3. Ask which items to remove. Never remove REVIEW items the user did not name: they may hold
   uncommitted work, unpushed commits, settings, or a download.

4. Remove exactly the approved items, by id, with the same scan flags as step 1:

   ```bash
   mobclean clean --json --yes --scan-dir ~/StudioProjects --id ID1 --id ID2
   ```

   A branch goes only by id; pass the commit of the scan too, `--id ID@HEAD` with its
   `details.head`, so one that got a new commit is skipped. Only the local branch goes.

   Exit 0: all removed. Exit 1: read `failed` and `skipped` and tell the user why. Exit 2: usage
   error in `error`.

5. Report what was freed (`freed_bytes`, `free_before` -> `free_after`). For each removed worktree
   with a `backup_ref`, say where its uncommitted work was saved. For each removed device, say it can
   be made again, empty, with its `device.recreate` command.

A scan of many repositories can take a minute; `--progress` writes each step to stderr as JSON
lines if you want to follow it.

## Undo

- `mobclean history --json` lists what was removed, newest first.
- `mobclean recreate --json ID` makes a removed emulator or simulator again, empty.
- `mobclean restore --json ID` brings a removed worktree back on its branch, with the
  uncommitted work it had. If its branch is checked out elsewhere, add `--branch NEW`.
- The same command brings a deleted branch back at its commit, without checking it out. On
  `error_code: branch_exists`, ask for another name and add `--branch NEW`.
- `mobclean delete-copies` deletes the saved commits that makes possible. It can't be undone: run it
  only when the user asks for it.

## Don't

- Don't run `mobclean clean` without `--id` or without the user's approval of the list.
- Don't delete these folders by hand: mobclean checks running processes, PR states and unpushed
  commits first.
