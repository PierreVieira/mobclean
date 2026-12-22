# Sandbox spike

A throwaway App Sandbox app that measured what mobclean could do from the Mac App Store.
The results and the decision are in [docs/distribution.md](../../docs/distribution.md). Nothing
here ships; delete the folder once the 1.0.0 route has landed.

```bash
./build.sh            # build/SandboxSpike.app, with the Go CLI as a sandboxed helper
B=build/SandboxSpike.app/Contents/MacOS/SandboxSpike

./fixtures.sh         # throwaway things to delete (folders, a fake AVD, a worktree, a simulator)
$B probe nogrant > results/nogrant.json
open build/SandboxSpike.app --args grant    # press Grant in each of the four panels
./fixtures.sh         # again: a probe deletes what it can
$B probe > results/granted.json
./clean.sh            # remove whatever fixtures are left
./outside.sh > results/outside.txt          # the same checks outside the sandbox
$B exec mobclean scan --all --scan-dir ~/StudioProjects > results/helper-scan.txt 2>&1
(cd ../.. && go run ./cmd/mobclean scan --all --scan-dir ~/StudioProjects) > results/outside-scan.txt 2>&1
```

`build.sh` signs ad-hoc; the sandbox is enforced the same way. Set `SIGN_ID` to sign with a
certificate instead. The app's data lives in `~/Library/Containers/dev.mobclean.spike.sandbox`.

The files in `results/` are redacted: the home folder is `~` and the account name `<user>`.
