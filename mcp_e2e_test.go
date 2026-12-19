package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/PierreVieira/mobclean/internal/report"
)

// connect starts the server with a client of the current protocol, and returns
// it with a function that calls a tool and decodes its result.
func connect(t *testing.T, e *e2e) (*mcp.ClientSession, func(tool string, args map[string]any, out any)) {
	t.Helper()
	cmd := exec.Command(e.bin, "mcp", "--agent", "claude-code")
	cmd.Dir, cmd.Env = e.repo, e.env
	cs, err := mcp.NewClient(&mcp.Implementation{Name: "codex", Version: "1"}, nil).Connect(t.Context(), &mcp.CommandTransport{Command: cmd}, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = cs.Close() })
	return cs, func(tool string, args map[string]any, out any) {
		t.Helper()
		res, err := cs.CallTool(t.Context(), &mcp.CallToolParams{Name: tool, Arguments: args})
		if err != nil {
			t.Fatal(err)
		}
		b, _ := json.Marshal(res)
		if res.IsError {
			t.Fatalf("%s: %s", tool, b)
		}
		b, _ = json.Marshal(res.StructuredContent)
		if err := json.Unmarshal(b, out); err != nil {
			t.Fatal(err)
		}
	}
}

// TestE2EMCP runs the built command as an agent does and compares its scan with
// scan --json --no-fetch, device prefixes in an order that matters included.
func TestE2EMCP(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	e.branch("done")
	worktree := filepath.Join(e.repo, ".claude", "worktrees", "run this; now")
	e.git("worktree", "add", "-q", "-b", "wip", worktree)
	e.git("worktree", "add", "-q", "-b", "login", filepath.Join(e.repo, ".claude", "worktrees", "login"))
	avds := filepath.Join(filepath.Dir(e.bin), "home", "avd")
	if err := os.MkdirAll(filepath.Join(avds, "App_ios_login.avd"), 0o755); err != nil {
		t.Fatal(err)
	}
	ini := "path=" + filepath.Join(avds, "App_ios_login.avd") + "\n"
	if err := os.WriteFile(filepath.Join(avds, "App_ios_login.ini"), []byte(ini), 0o644); err != nil {
		t.Fatal(err)
	}
	// A branch deleted on the remote: a git fetch --prune would drop its ref here.
	e.git("push", "-q", "origin", "done")
	e.gitIn(filepath.Join(filepath.Dir(e.bin), "remote.git"), "branch", "-D", "done")
	refs := e.git("for-each-ref")

	_, call := connect(t, e)
	type result struct {
		Repos    []string        `json:"repos"`
		Items    []scanned       `json:"items"`
		Problems json.RawMessage `json:"problems"`
	}
	var got struct {
		Status string
		Result result
	}
	call("scan", map[string]any{"repos": []string{e.repo}, "all": true, "device_prefixes": []string{"App_ios_", "App_"}}, &got)
	if now := e.git("for-each-ref"); now != refs {
		t.Errorf("a tool that only reads changed the repository's refs:\n%s\nwere\n%s", now, refs)
	}
	var want result
	// Why: the server adds these folders to its PATH; the command gets the same ones.
	e.env = append(e.env, e.env[0]+":/opt/homebrew/bin:/usr/local/bin")
	e.run(0, &want, "scan", "--json", "--all", "--no-fetch", "--device-prefix", "App_ios_", "--device-prefix", "App_")
	a, _ := json.Marshal(got.Result)
	b, _ := json.Marshal(want)
	if got.Status != "done" || !bytes.Equal(compact(t, a), compact(t, b)) {
		t.Errorf("the tool says\n%s\nthe command says\n%s", a, b)
	}
	device := ""
	for _, it := range got.Result.Items {
		if it.Name == "App_ios_login" {
			device = it.Verdict + " " + string(it.ReasonCode)
		}
	}
	if device != "KEEP task_open" {
		t.Errorf("the emulator of an open task: %q", device)
	}
	var explained struct{ Item report.ScanRow }
	call("explain_item", map[string]any{"id": want.Items[0].ID}, &explained)
	if explained.Item.Item == nil || explained.Item.ID != want.Items[0].ID {
		t.Errorf("explained: %+v", explained)
	}
}

// hangingGH makes gh say which process it is and hang, until the file it
// returns first is gone.
func hangingGH(t *testing.T, e *e2e) (hang string, pid func() int) {
	t.Helper()
	dir := t.TempDir()
	hang, pidFile := filepath.Join(dir, "hang"), filepath.Join(dir, "pid")
	if err := os.WriteFile(hang, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	// Why: it leaves SIGTERM to a child that holds its output, as a helper would.
	script := "#!/bin/sh\nif [ -e '" + hang + "' ]; then trap '' TERM; echo $$ > '" + pidFile + "'; /bin/sleep 60; fi\necho '[]'\n"
	if err := os.WriteFile(filepath.Join(filepath.Dir(e.bin), "bin", "gh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return hang, func() int {
		t.Helper()
		for end := time.Now().Add(10 * time.Second); time.Now().Before(end); time.Sleep(10 * time.Millisecond) {
			var pid int
			if b, err := os.ReadFile(pidFile); err == nil && json.Unmarshal(bytes.TrimSpace(b), &pid) == nil && pid > 0 {
				return pid
			}
		}
		t.Fatal("gh never ran")
		return 0
	}
}

func goes(t *testing.T, pid int) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); syscall.Kill(pid, 0) == nil; time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			_ = syscall.Kill(-pid, syscall.SIGKILL)
			t.Fatal("gh outlived its scan")
		}
	}
}

// TestE2EMCPCancelFreesTheNextScan cancels a scan whose gh hangs and ignores
// SIGTERM: gh must go, and the next scan must not wait for it.
func TestE2EMCPCancelFreesTheNextScan(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	hang, pid := hangingGH(t, e)
	cs, call := connect(t, e)
	ctx, cancel := context.WithCancel(t.Context())
	failed := make(chan error, 1)
	go func() {
		_, err := cs.CallTool(ctx, &mcp.CallToolParams{Name: "scan", Arguments: map[string]any{}})
		failed <- err
	}()
	gh := pid()
	if err := os.Remove(hang); err != nil {
		t.Fatal(err)
	}
	cancel()
	if err := <-failed; err == nil {
		t.Error("a canceled call succeeded")
	}
	start := time.Now()
	var out struct{ Status string }
	call("scan", map[string]any{}, &out)
	if took := time.Since(start); out.Status != "done" || took > 15*time.Second {
		t.Errorf("%q after %s", out.Status, took)
	}
	goes(t, gh)
}

func compact(t *testing.T, b []byte) []byte {
	t.Helper()
	var out bytes.Buffer
	if err := json.Compact(&out, b); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

// startMCP starts the server with pipes, for a client that speaks by hand.
func startMCP(t *testing.T, e *e2e) (cmd *exec.Cmd, send func(string), read func() string) {
	t.Helper()
	cmd = exec.Command(e.bin, "mcp")
	cmd.Dir, cmd.Env = e.repo, e.env
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = in.Close(); _ = cmd.Process.Kill() })
	lines := bufio.NewReader(out)
	send = func(s string) {
		t.Helper()
		if s == "" {
			_ = in.Close()
		} else if _, err := in.Write([]byte(s + "\n")); err != nil {
			t.Fatal(err)
		}
	}
	return cmd, send, func() string { line, _ := lines.ReadString('\n'); return line }
}

// exits waits for the server to exit, with code 0.
func exits(t *testing.T, cmd *exec.Cmd) {
	t.Helper()
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			t.Errorf("exit: %v", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the server did not exit")
	}
}

// TestE2EMCPOlderProtocol speaks the protocol from before 2026-07-28, with its
// handshake, and checks that every line on stdout is a protocol message, though
// gh prints nonsense.
func TestE2EMCPOlderProtocol(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	if err := os.WriteFile(e.ghFile, []byte("not json\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	cmd, send, read := startMCP(t, e)
	reply := func(id int) map[string]any {
		t.Helper()
		line := read()
		var msg map[string]any
		if err := json.Unmarshal([]byte(line), &msg); err != nil || msg["jsonrpc"] != "2.0" {
			t.Fatalf("not a protocol message on stdout: %q", line)
		}
		if msg["id"] != float64(id) || msg["result"] == nil {
			t.Fatalf("want the result of %d: %s", id, line)
		}
		return msg["result"].(map[string]any)
	}
	send(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}`)
	if v := reply(1)["protocolVersion"]; v != "2025-06-18" {
		t.Errorf("negotiated %v", v)
	}
	send(`{"jsonrpc":"2.0","method":"notifications/initialized"}`)
	send(`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"scan","arguments":{}}}`)
	res := reply(2)
	b, _ := json.Marshal(res["structuredContent"])
	if res["isError"] == true || !strings.Contains(string(b), `"gh_unavailable"`) {
		t.Errorf("scan: %s", b)
	}
	send(`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"history","arguments":{}}}`)
	reply(3)
	send("")
	if rest := read(); rest != "" {
		t.Errorf("more on stdout: %q", rest)
	}
	exits(t, cmd)
}

// TestE2EMCPStopsWithItsClient ends a session while gh hangs, by closing stdin
// and by SIGTERM: the server and gh must both end.
func TestE2EMCPStopsWithItsClient(t *testing.T) {
	t.Parallel()
	for _, how := range []string{"stdin", "SIGTERM"} {
		t.Run(how, func(t *testing.T) {
			t.Parallel()
			e := newE2E(t)
			_, pid := hangingGH(t, e)
			cmd, send, _ := startMCP(t, e)
			send(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}`)
			send(`{"jsonrpc":"2.0","method":"notifications/initialized"}`)
			send(`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"scan","arguments":{}}}`)
			gh := pid()
			if how == "stdin" {
				send("")
			} else if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
				t.Fatal(err)
			}
			exits(t, cmd)
			goes(t, gh)
		})
	}
}

func TestE2EMCPUsage(t *testing.T) {
	t.Parallel()
	e := newE2E(t)
	for _, args := range [][]string{{"mcp", "--agent", "Claude Code"}, {"mcp", "--agent="}, {"mcp", "now"}, {"mcp", "--yes"}} {
		cmd := exec.Command(e.bin, args...)
		cmd.Env = e.env
		var stdout, stderr bytes.Buffer
		cmd.Stdout, cmd.Stderr = &stdout, &stderr
		_ = cmd.Run()
		if cmd.ProcessState.ExitCode() != 2 || stdout.Len() != 0 || stderr.Len() == 0 {
			t.Errorf("%q: exit %d, stdout %q, stderr %q", args, cmd.ProcessState.ExitCode(), stdout.String(), stderr.String())
		}
	}
}
