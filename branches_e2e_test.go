package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

// e2e runs the built command in an environment of its own: every folder
// mobclean reads is in a temporary one, and the PATH holds only git and a gh
// that answers from a file, so it can reach nothing of the user's.
type e2e struct {
	t         *testing.T
	bin, repo string
	env       []string
	ghFile    string
}

func newE2E(t *testing.T) *e2e {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	e := &e2e{t: t, bin: filepath.Join(root, "mobclean"), repo: filepath.Join(root, "repo"), ghFile: filepath.Join(root, "prs.json")}
	if out, err := exec.Command("go", "build", "-o", e.bin, ".").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	path := filepath.Join(root, "bin")
	home := filepath.Join(root, "home")
	for _, d := range []string{path, home} {
		if err := os.Mkdir(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	git, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	write := func(name, text string, mode os.FileMode) {
		if err := os.WriteFile(name, []byte(text), mode); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(path, "git"), "#!/bin/sh\nexec '"+git+"' \"$@\"\n", 0o755)
	write(filepath.Join(path, "gh"), "#!/bin/sh\nwhile read -r line; do echo \"$line\"; done < '"+e.ghFile+"'\n", 0o755)
	write(e.ghFile, "[]\n", 0o644)
	e.env = []string{"PATH=" + path, "HOME=" + home, "MOBCLEAN_HOME=" + filepath.Join(home, "mobclean"),
		"ANDROID_HOME=" + filepath.Join(home, "sdk"), "ANDROID_SDK_ROOT=" + filepath.Join(home, "sdk"),
		"ANDROID_AVD_HOME=" + filepath.Join(home, "avd"), "ANDROID_USER_HOME=" + filepath.Join(home, "android"),
		"GRADLE_USER_HOME=" + filepath.Join(home, "gradle"), "GIT_CONFIG_NOSYSTEM=1",
		"GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@t", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@t"}
	remote := filepath.Join(root, "remote.git")
	e.gitIn(root, "init", "-q", "--bare", "-b", "main", remote)
	e.gitIn(root, "clone", "-q", remote, e.repo)
	e.git("commit", "-q", "--allow-empty", "-m", "init")
	e.git("push", "-q", "origin", "main")
	return e
}

func (e *e2e) gitIn(dir string, args ...string) string {
	e.t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir, cmd.Env = dir, append(e.env, "GIT_COMMITTER_DATE=2026-01-05T10:00:00Z", "GIT_AUTHOR_DATE=2026-01-05T10:00:00Z")
	out, err := cmd.CombinedOutput()
	if err != nil {
		e.t.Fatalf("git %s: %v\n%s", strings.Join(args, " "), err, out)
	}
	return strings.TrimSpace(string(out))
}

func (e *e2e) git(args ...string) string { e.t.Helper(); return e.gitIn(e.repo, args...) }

// branch makes a branch with one old commit on main and returns the commit.
func (e *e2e) branch(name string) string {
	e.t.Helper()
	commit := e.git("commit-tree", "main^{tree}", "-p", "main", "-m", name)
	e.git("branch", name, commit)
	return commit
}

// run runs mobclean, checks its exit code and decodes its JSON into out.
func (e *e2e) run(wantCode int, out any, args ...string) string {
	e.t.Helper()
	cmd := exec.Command(e.bin, args...)
	cmd.Dir, cmd.Env = e.repo, e.env
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		e.t.Fatal(err)
	}
	if code := cmd.ProcessState.ExitCode(); code != wantCode {
		e.t.Fatalf("mobclean %s: exit %d, want %d\n%s%s", strings.Join(args, " "), code, wantCode, stdout.String(), stderr.String())
	}
	if out != nil {
		if err := json.Unmarshal(stdout.Bytes(), out); err != nil {
			e.t.Fatalf("mobclean %s: %v\n%s", strings.Join(args, " "), err, stdout.String())
		}
	}
	return stdout.String() + stderr.String()
}

type scanned struct {
	ID         string          `json:"id"`
	Category   scan.Category   `json:"category"`
	Name       string          `json:"name"`
	Verdict    string          `json:"verdict"`
	ReasonCode scan.ReasonCode `json:"reason_code"`
	Details    scan.Details    `json:"details"`
}

func (e *e2e) scan(args ...string) map[string]scanned {
	e.t.Helper()
	var res struct{ Items []scanned }
	e.run(0, &res, append([]string{"scan", "--json"}, args...)...)
	out := map[string]scanned{}
	for _, it := range res.Items {
		if it.Category == scan.CatBranch {
			out[it.Name] = it
		}
	}
	return out
}

func TestE2EDeleteAndRestoreBranches(t *testing.T) {
	if testing.Short() {
		t.Skip("builds and runs the command")
	}
	e := newE2E(t)
	done, moved, held := e.branch("feature/done"), e.branch("moved"), e.branch("held")
	prs, _ := json.Marshal([]scan.PR{{Number: 12, State: "MERGED", HeadRefName: "feature/done", HeadRefOid: done}})
	if err := os.WriteFile(e.ghFile, append(prs, '\n'), 0o644); err != nil {
		t.Fatal(err)
	}

	items := e.scan()
	if it := items["feature/done"]; it.Verdict != "REMOVE" || it.ReasonCode != scan.CodePRMerged {
		t.Fatalf("feature/done: %+v", it)
	}
	if it := items["moved"]; it.Verdict != "REVIEW" || it.ReasonCode != scan.CodeNoPRIdle {
		t.Fatalf("moved: %+v", it)
	}
	if it := items["main"]; it.Verdict != "KEEP" {
		t.Fatalf("main: %+v", it)
	}
	if n := len(e.scan("--no-branches")); n != 0 {
		t.Fatalf("--no-branches lists %d", n)
	}
	if it := e.scan("--branch-idle", "0")["moved"]; it.ReasonCode != scan.CodeNoPRRecent {
		t.Fatalf("--branch-idle 0: %+v", it)
	}
	if it := e.scan("--always-keep", "mov*", "--always-keep", "x")["moved"]; it.ReasonCode != scan.CodeAlwaysKeep {
		t.Fatalf("--always-keep: %+v", it)
	}

	// Without ids, clean touches no branch.
	before := e.git("for-each-ref")
	var res report.CleanResult
	e.run(0, &res, "clean", "--yes", "--json", "--include-review")
	if after := e.git("for-each-ref"); after != before || len(res.Removed) != 0 {
		t.Fatalf("a clean without ids changed\n%s\nto\n%s\n%+v", before, after, res)
	}

	// Between the scan and the clean, one gets a commit and one a worktree.
	newer := e.git("commit-tree", "main^{tree}", "-p", moved, "-m", "newer")
	e.git("branch", "-f", "moved", newer)
	wt := filepath.Join(filepath.Dir(e.repo), "wt")
	e.git("worktree", "add", "-q", wt, "held")
	args := []string{"clean", "--yes", "--json"}
	for _, n := range []string{"moved", "held", "feature/done"} {
		args = append(args, "--id", items[n].ID+"@"+items[n].Details.Head)
	}
	res = report.CleanResult{}
	e.run(1, &res, args...)
	if len(res.Removed) != 1 || res.Removed[0].Name != "feature/done" || res.Removed[0].BackupRef == "" || res.FreedBytes != 0 {
		t.Fatalf("removed %+v", res.Removed)
	}
	if len(res.Skipped) != 2 || res.Skipped[0].ReasonCode != scan.CodeNewCommit || res.Skipped[0].Head != newer ||
		res.Skipped[1].ReasonCode != scan.CodeCheckedOut || res.Skipped[1].Worktree != wt {
		t.Fatalf("skipped %+v", res.Skipped)
	}
	if got := e.git("rev-parse", "held"); got != held {
		t.Fatal("held moved")
	}

	var recs []scan.HistoryRecord
	e.run(0, &recs, "history", "--json")
	if len(recs) != 1 || recs[0].Head != done || recs[0].Details.PR.Number != 12 || !*recs[0].Restorable {
		t.Fatalf("history %+v", recs)
	}

	// Its name is taken meanwhile: refused, then restored under another.
	id := recs[0].ID
	e.git("branch", "feature/done", "main")
	var refused report.RestoreResult
	e.run(1, &refused, "restore", "--json", id)
	if refused.ErrorCode != scan.RestoreBranchExists || refused.Existing.Head != e.git("rev-parse", "main") {
		t.Fatalf("refusal %+v", refused)
	}
	var back report.RestoreResult
	e.run(0, &back, "restore", "--json", id, "--branch", "feature/again")
	if back.Branch != "feature/again" || e.git("rev-parse", "feature/again") != done {
		t.Fatalf("restored %+v", back.Restored)
	}

	// The saved copies go only when asked for, and then nothing offers them.
	var copies report.CopiesResult
	e.run(2, &copies, "delete-copies", "--json", "--all")
	e.run(2, nil, "delete-copies")
	e.run(1, &copies, "delete-copies", "--json", "--yes", "nope")
	if len(copies.NotFound) != 1 {
		t.Fatalf("copies %+v", copies)
	}
	copies = report.CopiesResult{}
	e.run(0, &copies, "delete-copies", "--json", "--yes", id)
	if len(copies.Deleted) != 1 || copies.Deleted[0].Head != done || e.git("for-each-ref", "refs/mobclean") != "" {
		t.Fatalf("copies %+v", copies)
	}
	recs = nil
	e.run(0, &recs, "history", "--json")
	if last := recs[len(recs)-1]; *last.Restorable {
		t.Fatalf("history still offers %+v", last)
	}
	refused = report.RestoreResult{}
	e.run(1, &refused, "restore", "--json", id)
	if refused.ErrorCode != scan.RestoreSavedCopyGone {
		t.Fatalf("refusal %+v", refused)
	}
	e.run(2, nil, "clean", "--id", id+"@xyz", "--yes")
	t.Log("\n" + e.run(0, nil, "scan") + "\n" + e.run(0, nil, "history"))
}
