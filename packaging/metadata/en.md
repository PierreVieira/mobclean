<!-- Release metadata, English. The release workflow reads "What's new" into the Sparkle
appcast; the rest is for the release page, the README and any store listing. -->

# Name

mobclean

# Subtitle

Free the disk AI coding agents fill on your Mac

# Keywords

disk cleaner, git worktree, Xcode, DerivedData, simulator, Android emulator, Gradle, AI agents

# Description

AI coding agents work in a git worktree per task. On a mobile project each task also leaves its
own build output, sometimes an Android emulator or an iOS simulator, and Xcode DerivedData
behind. A few dozen tasks later the disk is full.

mobclean removes what is provably safe to remove, and shows you the rest:

- It decides by the pull request: a worktree goes once its PR merged, squash merges included.
- It follows a task to its emulators and simulators.
- It cleans what mobile toolchains leave: DerivedData of projects that are gone, old simulator
  runtimes and DeviceSupport, older Android Studio versions, Gradle versions no project uses.
- It finds the branches finished tasks leave, and deletes only the ones you choose.
- It never removes what is in use, and saves uncommitted work before a worktree goes.

The app lives in the menu bar and comes with the mobclean command for Terminal.

# What's new in 1.0.0

- The mobclean app: scan and clean from the menu bar, and see every item and why in its window.
- The mobclean command comes with the app, always the same version.
- Finished branches: the local ones whose PR merged, or that nobody touched for months, listed apart from the sizes. You choose which to delete, never on GitHub, and each can be restored.
- A history of what was removed, with a way to bring back saved work and deleted branches, and to recreate removed emulators and simulators.
- Signed and notarized by Apple, and updated from inside the app.
