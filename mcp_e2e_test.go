package main

import (
	"bufio"
	"bytes"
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

// TestE2EMCP runs the built command as an agent does, with a client of the
// current protocol, and compares its scan with scan --json.
func TestE2EMCP(t *testing.T) {
	e := newE2E(t)
	e.branch("done")
	e.git("worktree", "add", "-q", "-b", "wip", filepath.Join(e.repo, ".claude", "worktrees", "run this; now"))

	cmd := exec.Command(e.bin, "mcp", "--agent", "claude-code")
	cmd.Dir, cmd.Env = e.repo, e.env
	cs, err := mcp.NewClient(&mcp.Implementation{Name: "codex", Version: "1"}, nil).Connect(t.Context(), &mcp.CommandTransport{Command: cmd}, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer cs.Close()
	call := func(tool string, args map[string]any, out any) {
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
	type result struct {
		Repos    []string        `json:"repos"`
		Items    []scanned       `json:"items"`
		Problems json.RawMessage `json:"problems"`
	}
	var got struct {
		Status string
		Result result
	}
	call("scan", map[string]any{"repos": []string{e.repo}, "all": true}, &got)
	var want result
	e.run(0, &want, "scan", "--json", "--all")
	// Why: both are the same code; what could differ is the defaults, which
	// the command keeps in its flags and the server takes from scan.DefaultOptions.
	a, _ := json.Marshal(got.Result)
	b, _ := json.Marshal(want)
	if got.Status != "done" || len(want.Items) < 3 || !bytes.Equal(compact(t, a), compact(t, b)) {
		t.Errorf("the tool says\n%s\nthe command says\n%s", a, b)
	}
	var explained struct{ Item report.ScanRow }
	call("explain_item", map[string]any{"id": want.Items[0].ID}, &explained)
	if explained.Item.Item == nil || explained.Item.ID != want.Items[0].ID {
		t.Errorf("explained: %+v", explained)
	}
	if _, err := os.Stat(filepath.Join(e.repo, ".claude", "worktrees", "run this; now")); err != nil {
		t.Error(err)
	}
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
// the scan meets a git fetch that fails and gh prints nonsense.
func TestE2EMCPOlderProtocol(t *testing.T) {
	e := newE2E(t)
	e.git("remote", "set-url", "origin", filepath.Join(e.repo, "gone.git"))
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
	if res["isError"] == true || !strings.Contains(string(b), `"fetch_failed"`) {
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

// TestE2EMCPStopsWithItsClient ends a session in the middle of a git fetch, by
// closing stdin and by SIGTERM: the server and the fetch must both end.
func TestE2EMCPStopsWithItsClient(t *testing.T) {
	for _, how := range []string{"stdin", "SIGTERM"} {
		t.Run(how, func(t *testing.T) {
			e := newE2E(t)
			// A git whose fetch hangs, and says which process it is.
			pidFile := filepath.Join(t.TempDir(), "pid")
			git := filepath.Join(filepath.Dir(e.bin), "bin", "git")
			real, err := os.ReadFile(git)
			if err != nil {
				t.Fatal(err)
			}
			hang := strings.Replace(string(real), "\n", "\nif [ \"$1\" = fetch ]; then echo $$ > '"+pidFile+"'; exec /bin/sleep 60; fi\n", 1)
			if err := os.WriteFile(git, []byte(hang), 0o755); err != nil {
				t.Fatal(err)
			}
			cmd, send, _ := startMCP(t, e)
			send(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}`)
			send(`{"jsonrpc":"2.0","method":"notifications/initialized"}`)
			send(`{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"scan","arguments":{}}}`)
			var pid int
			for end := time.Now().Add(10 * time.Second); pid == 0; time.Sleep(10 * time.Millisecond) {
				if b, err := os.ReadFile(pidFile); err == nil {
					_ = json.Unmarshal(bytes.TrimSpace(b), &pid)
				}
				if time.Now().After(end) {
					t.Fatal("git fetch never ran")
				}
			}
			start := time.Now()
			if how == "stdin" {
				send("")
			} else if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
				t.Fatal(err)
			}
			exits(t, cmd)
			if d := time.Since(start); d > 3*time.Second {
				t.Errorf("it took %s", d)
			}
			for end := time.Now().Add(5 * time.Second); syscall.Kill(pid, 0) == nil; time.Sleep(10 * time.Millisecond) {
				if time.Now().After(end) {
					t.Fatal("git fetch outlived the server")
				}
			}
		})
	}
}

func TestE2EMCPUsage(t *testing.T) {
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
