# Sandbox spike

A throwaway App Sandbox app that measured what mobclean could do from the Mac App Store.
The results and the decision are in [docs/distribution.md](../../docs/distribution.md). Nothing
here ships; delete the folder once the 1.0.0 route has landed.

```bash
./build.sh            # build/SandboxSpike.app, with the Go CLI as a sandboxed helper
./fixtures.sh         # throwaway things to delete (folders, a fake AVD, a worktree, a simulator)
open build/SandboxSpike.app --args grant      # press Grant in each of the four panels
build/SandboxSpike.app/Contents/MacOS/SandboxSpike probe > results/granted.json
build/SandboxSpike.app/Contents/MacOS/SandboxSpike probe nogrant > results/nogrant.json
build/SandboxSpike.app/Contents/MacOS/SandboxSpike exec mobclean scan --all --scan-dir ~/StudioProjects
./clean.sh            # remove whatever fixtures are left
```

`build.sh` signs ad-hoc; the sandbox is enforced the same way. Set `SIGN_ID` to sign with a
certificate instead. The app's data lives in `~/Library/Containers/dev.mobclean.spike.sandbox`.
