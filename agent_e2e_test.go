package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/PierreVieira/mobclean/internal/scan"
)

// TestE2EMCPInsideTheApp runs the built command as the helper of an app that is
// not open: clean is listed for a connection the app knows, says the app is not
// open, and nothing goes.
func TestE2EMCPInsideTheApp(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	e.branch("done")
	contents := filepath.Join(filepath.Dir(e.bin), "mobclean.app", "Contents")
	helper := filepath.Join(contents, "Helpers", "mobclean")
	for _, dir := range []string{filepath.Dir(helper), filepath.Join(contents, "MacOS"), filepath.Join(filepath.Dir(e.bin), "home", "mobclean")} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(contents, "MacOS", "mobclean"), nil, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(e.bin, helper); err != nil {
		t.Fatal(err)
	}
	// As Homebrew's cask does.
	if err := os.Symlink(helper, e.bin); err != nil {
		t.Fatal(err)
	}
	call := func(cs *mcp.ClientSession, tool string, args map[string]any) *mcp.CallToolResult {
		t.Helper()
		res, err := cs.CallTool(t.Context(), &mcp.CallToolParams{Name: tool, Arguments: args})
		if err != nil {
			return nil
		}
		return res
	}
	cs, _ := connect(t, e)
	if res := call(cs, "history", nil); res != nil && !res.IsError {
		t.Error("an agent the app doesn't know can read")
	}
	settings := `{"version":1,"connections":[{"id":"claude-code","name":"Claude Code"}],"scan":{"folders":[],"device_prefixes":[]}}`
	if err := os.WriteFile(filepath.Join(filepath.Dir(e.bin), "home", "mobclean", "agents.json"), []byte(settings), 0o600); err != nil {
		t.Fatal(err)
	}
	var got struct{ Result struct{ Items []scanned } }
	_, read := connect(t, e)
	read("scan", map[string]any{"all": true}, &got)
	if len(got.Result.Items) == 0 {
		t.Fatal("the scan found nothing")
	}
	res := call(cs, "clean", map[string]any{"ids": []string{got.Result.Items[0].ID}})
	if res == nil || res.IsError {
		t.Fatalf("%+v", res)
	}
	if out, ok := res.StructuredContent.(map[string]any); !ok || out["status"] != "app_unavailable" || out["reason"] != "not_running" {
		t.Errorf("%v", res.StructuredContent)
	}
	if e.git("branch", "--list", "done") == "" {
		t.Error("the branch is gone")
	}
}

// TestE2ERestoreForAnAgent restores a branch for an agent, as the app does once the
// user approves, and then with work in the way: the branch there stays as it is.
func TestE2ERestoreForAnAgent(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	commit := e.branch("done")
	var res struct{ Items []scanned }
	e.run(0, &res, "scan", "--json", "--no-fetch")
	id := ""
	for _, it := range res.Items {
		if it.Name == "done" {
			id = it.ID
		}
	}
	e.run(0, nil, "clean", "--yes", "--json", "--no-fetch", "--id", id)
	// Another branch took the name.
	other := e.git("commit-tree", "main^{tree}", "-p", "main", "-m", "other")
	e.git("branch", "done", other)
	asked := []string{"restore", "--json", "--agent", "codex", "--request", "req-01234567", id}
	e.run(1, nil, asked...)
	if got := e.git("rev-parse", "done"); got != other {
		t.Fatalf("the branch there moved to %s", got)
	}
	e.git("branch", "-D", "done")
	e.run(0, nil, asked...)
	if got := e.git("rev-parse", "done"); got != commit {
		t.Fatalf("restored at %s", got)
	}
	var recs []scan.HistoryRecord
	e.run(0, &recs, "history", "--json")
	if r := recs[0]; r.Event != scan.EventRestored || r.Agent != "codex" || r.Request == nil || *r.Request != (scan.AgentRequest{ID: "req-01234567", Asked: 1, Approved: 1}) {
		t.Errorf("%+v", r)
	}
	if out := e.run(0, nil, "history"); !strings.Contains(out, ", asked by codex)") {
		t.Errorf("%s", out)
	}
	// A record of another version, with no items, is still printed.
	f, err := os.OpenFile(filepath.Join(filepath.Dir(e.bin), "home", "mobclean", "history.jsonl"), os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteString(`{"time":"2026-01-02T10:00:00Z","event":"denied","action":"restore","id":"req-01234569","agent":"codex"}` + "\n")
	if err := errors.Join(err, f.Close()); err != nil {
		t.Fatal(err)
	}
	e.run(0, nil, "history")
	for _, cmd := range []string{"restore", "recreate"} {
		e.run(2, nil, cmd, "--json", "--agent", "codex", id)
		e.run(2, nil, cmd, id, "--json", "--request", "req-01234567")
	}
}

// TestE2ERecordRequest records what the app records when an agent's request is
// denied, and reads the history back in both formats.
func TestE2ERecordRequest(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	e.run(0, nil, "record-request", `{"event":"denied","id":"req-01234567","agent":"codex","items":[{"id":"aaaaaaaaaaaa","name":"x"},{"id":"bbbbbbbbbbbb"}]}`)
	var recs []scan.HistoryRecord
	e.run(0, &recs, "history", "--json")
	if len(recs) != 1 || recs[0].Event != scan.EventDenied || len(recs[0].Items) != 2 {
		t.Errorf("%+v", recs)
	}
	cmd := exec.Command(e.bin, "history")
	cmd.Env = e.env
	if out, err := cmd.CombinedOutput(); err != nil || !strings.Contains(string(out), "codex asked to remove items (2): you did not allow it, and nothing was removed") {
		t.Errorf("%v %s", err, out)
	}
	e.run(0, nil, "record-request", `{"event":"expired","action":"restore","id":"req-01234568","agent":"codex","items":[{"id":"aaaaaaaaaaaa","name":"hymn"}]}`)
	if out := e.run(0, nil, "history"); !strings.Contains(out, "codex asked to restore hymn: it expired, and nothing was changed") {
		t.Errorf("%s", out)
	}
	for _, args := range [][]string{{"record-request"}, {"record-request", "{}"}, {"record-request", "{}", "{}"}} {
		e.run(2, nil, args...)
	}
}
