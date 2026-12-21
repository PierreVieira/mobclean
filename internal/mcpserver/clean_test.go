package mcpserver

import (
	"bufio"
	"encoding/json"
	"errors"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/PierreVieira/mobclean/internal/applink"
	"github.com/PierreVieira/mobclean/internal/scan"
)

// fakeApp answers as the app does: each call with the next of its requests.
type fakeApp struct {
	link  *AppLink
	calls chan map[string]any
}

func newApp(t *testing.T, answers ...string) *fakeApp {
	t.Helper()
	// Why: a socket's path has to fit in 103 bytes.
	dir, err := os.MkdirTemp("/tmp", "mobclean")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	l, err := net.Listen("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	a := &fakeApp{calls: make(chan map[string]any, 10), link: &AppLink{
		Settings: func() (applink.Settings, error) {
			return applink.Settings{Connections: []applink.Connection{{ID: "claude-code"}}}, nil
		},
		Client: &applink.Client{Socket: l.Addr().String(), Check: func(*net.UnixConn) (string, error) { return "app", nil }},
	}}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			_, _ = c.Write([]byte(`{"v":1,"type":"hello","nonce":"n"}` + "\n"))
			in := bufio.NewScanner(c)
			for len(answers) > 0 && in.Scan() {
				var got map[string]any
				_ = json.Unmarshal(in.Bytes(), &got)
				a.calls <- got
				_, _ = c.Write([]byte(`{"v":1,"type":"reply",` + answers[0] + "}\n"))
				answers = answers[1:]
			}
			_ = c.Close()
		}
	}()
	return a
}

func inState(state, more string) string {
	return `"request":{"id":"req-01234567","op":"clean","state":"` + state + `","expires_at":"2026-12-19T15:10:00Z","items":[]` + more + `}`
}

func connected(a *fakeApp) Config {
	return Config{Connection: Connection{Agent: "claude-code"}, App: a.link, Wait: never, run: fixed()}
}

func toolNames(t *testing.T, cs *mcp.ClientSession) string {
	t.Helper()
	res, err := cs.ListTools(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, tool := range res.Tools {
		names = append(names, tool.Name)
	}
	return strings.Join(names, " ")
}

func TestCleanIsListedOnlyForAConnectionOfTheApp(t *testing.T) {
	a := newApp(t)
	if got := toolNames(t, client(t, connected(a))); got != "clean explain_item history recreate request_status restore scan scan_status" {
		t.Error(got)
	}
	const reads = "explain_item history scan scan_status"
	cfg := connected(a)
	cfg.App = nil
	if got := toolNames(t, client(t, cfg)); got != reads {
		t.Errorf("a command installed on its own: %s", got)
	}
	cfg = connected(a)
	cfg.Connection.Agent = ""
	if got := toolNames(t, client(t, cfg)); got != reads {
		t.Errorf("without --agent: %s", got)
	}
}

func TestCleanAnnotations(t *testing.T) {
	res, err := client(t, connected(newApp(t))).ListTools(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, tool := range res.Tools {
		if a := tool.Annotations; tool.Name == "clean" && (a.ReadOnlyHint || a.DestructiveHint == nil || !*a.DestructiveHint) {
			t.Errorf("%+v", a)
		}
	}
}

func TestCleanAnswers(t *testing.T) {
	for state, hint := range map[string]string{"denied": "did not allow", "expired": "10 minutes", "canceled": "disconnected", "refused": "keeps all"} {
		a := newApp(t, inState("checking", ""), inState(state, ""))
		out := call[RequestOutput](t, client(t, connected(a)), "clean", map[string]any{"ids": []string{"aaaaaaaaaaaa"}})
		if out.Status != state || out.RequestID != "req-01234567" || !strings.HasPrefix(out.Hint, "Nothing was removed.") || !strings.Contains(out.Hint, hint) {
			t.Errorf("%s: %+v", state, out)
		}
		// Only ids go to the app, never what the agent says about them.
		if got := <-a.calls; got["connection"] != "claude-code" || got["op"] != "clean" || len(got) != 5 {
			t.Errorf("%v", got)
		}
	}
}

// TestRestoreAndRecreate: they ask the app with an id alone, and each answer says
// what became of it.
func TestRestoreAndRecreate(t *testing.T) {
	const id = "aaaaaaaaaaaa"
	answer := func(op, state, more string) string {
		return `"request":{"id":"req-01234567","op":"` + op + `","state":"` + state + `","expires_at":"2026-12-19T15:10:00Z","items":[{"id":"` + id + `","name":"x","category":"Git worktrees","bytes":1` + more + `}]`
	}
	for _, op := range []string{"restore", "recreate"} {
		for state, hint := range map[string]string{"denied": "did not allow", "expired": "10 minutes", "canceled": "disconnected"} {
			a := newApp(t, answer(op, "checking", "")+"}", answer(op, state, "")+"}")
			out := call[RequestOutput](t, client(t, connected(a)), op, map[string]any{"id": id})
			if out.Status != state || !strings.HasPrefix(out.Hint, "Nothing was brought back") || !strings.Contains(out.Hint, hint) {
				t.Errorf("%s %s: %+v", op, state, out)
			}
			if got := <-a.calls; got["op"] != op || got["id"] != id || len(got) != 5 {
				t.Errorf("%v", got)
			}
		}
	}
	a := newApp(t, answer("restore", "done", `,"outcome":"restored","back":{"id":"bbbbbbbbbbbb","path":"/w","branch":"b"}`)+"}")
	if out := call[RequestOutput](t, client(t, connected(a)), "restore", map[string]any{"id": id}); out.Items[0].Back == nil || out.Items[0].Back.Path != "/w" || !strings.HasPrefix(out.Hint, "It is back") {
		t.Errorf("%+v", out)
	}
	a = newApp(t, answer("restore", "failed", "")+`,"reason":"restore_failed","message":"the folder already exists"}`)
	if out := call[RequestOutput](t, client(t, connected(a)), "restore", map[string]any{"id": id}); !strings.Contains(out.Hint, "already exists") {
		t.Errorf("%+v", out)
	}
	for reason, hint := range map[string]string{"recreate_failed": "It could not be done", "scan_failed": "could not read its history", "history_changed": "changed after"} {
		a = newApp(t, answer("recreate", "failed", "")+`,"reason":"`+reason+`","message":"why"}`)
		if out := call[RequestOutput](t, client(t, connected(a)), "recreate", map[string]any{"id": id}); !strings.Contains(out.Hint, hint) || strings.Contains(out.Hint, "folder") {
			t.Errorf("%s: %+v", reason, out)
		}
	}
	a = newApp(t)
	cs := client(t, connected(a))
	for _, bad := range []map[string]any{{"id": "x"}, {"id": "refs/mobclean/x"}, {"id": id, "path": "/elsewhere"}, {"id": id, "branch": "b"}, {}} {
		refused(t, cs, "restore", bad)
	}
	if len(a.calls) != 0 {
		t.Error("the app was asked")
	}
	// A command without the app has nobody to ask.
	res, err := cs.ListTools(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, tool := range res.Tools {
		if (tool.Name == "restore" || tool.Name == "recreate") && tool.Annotations.ReadOnlyHint {
			t.Errorf("%s is marked read-only", tool.Name)
		}
	}
}

func TestChangedItemsAreReported(t *testing.T) {
	a := newApp(t, `"request":{"id":"req-01234567","state":"done","expires_at":"2026-12-19T15:10:00Z","items":[{"id":"aaaaaaaaaaaa","name":"x","category":"Git worktrees","bytes":1,"verdict":"REMOVE","outcome":"skipped","outcome_code":"changed","now":{"verdict":"REVIEW","reason_code":"unpushed_commits"}}]}`)
	out := call[RequestOutput](t, client(t, connected(a)), "request_status", map[string]any{"request_id": "req-01234567"})
	if len(out.Items) != 1 || out.Items[0].Now == nil || out.Items[0].Now.Verdict != "REVIEW" || !strings.Contains(out.Hint, "ask again") || strings.Contains(out.Hint, "Nothing") {
		t.Errorf("%+v", out)
	}
}

// TestSafeItemsThatWentWithoutAsking: the rest of the request can still end in any
// way, and the agent must not hear that nothing was removed.
func TestSafeItemsThatWentWithoutAsking(t *testing.T) {
	for _, state := range []string{"waiting", "denied", "expired", "canceled"} {
		a := newApp(t, `"request":{"id":"req-01234567","state":"`+state+`","expires_at":"2026-12-19T15:10:00Z","freed_bytes":1,"items":[{"id":"aaaaaaaaaaaa","name":"x","category":"Git worktrees","bytes":1,"verdict":"REMOVE","outcome":"removed"},{"id":"bbbbbbbbbbbb","name":"y","category":"Git worktrees","bytes":1,"verdict":"REVIEW"}]}`)
		cfg := connected(a)
		cfg.Wait = 0
		out := call[RequestOutput](t, client(t, cfg), "request_status", map[string]any{"request_id": "req-01234567"})
		if out.Status != state || out.FreedBytes != 1 || strings.Contains(out.Hint, "Nothing was removed") || !strings.HasPrefix(out.Hint, "The items with an outcome") {
			t.Errorf("%+v", out)
		}
	}
}

func TestTheWaitEndsBeforeTheUserAnswers(t *testing.T) {
	a := newApp(t, inState("checking", ""), inState("waiting", ""))
	cfg := connected(a)
	cfg.Wait = 2 * time.Second
	out := call[RequestOutput](t, client(t, cfg), "clean", map[string]any{"ids": []string{"aaaaaaaaaaaa"}})
	if out.Status != "waiting" || out.ExpiresAt == nil || !strings.Contains(out.Hint, "request_status") {
		t.Errorf("%+v", out)
	}
}

func TestAppOutOfReach(t *testing.T) {
	ask := func(a *fakeApp) RequestOutput {
		return call[RequestOutput](t, client(t, connected(a)), "clean", map[string]any{"ids": []string{"aaaaaaaaaaaa"}})
	}
	closed := newApp(t)
	closed.link.Client.Socket += "-none"
	other := newApp(t)
	other.link.Client.Check = func(*net.UnixConn) (string, error) { return "", errors.New("no") }
	for why, a := range map[string]*fakeApp{"not_running": closed, "not_trusted": other,
		"not_ready": newApp(t, `"error":{"code":"not_ready","message":"setup"}`)} {
		if out := ask(a); out.Status != statusUnavailable || out.Reason != why || out.RequestID != "" || !strings.HasPrefix(out.Hint, "Nothing was done.") {
			t.Errorf("%s: %+v", why, out)
		}
	}
	// It quits after it took the request: the server can't tell what came of it.
	if out := ask(newApp(t, inState("checking", ""))); out.Status != statusUnavailable || out.RequestID != "req-01234567" || strings.Contains(out.Hint, "Nothing was") || !strings.Contains(out.Hint, "history") {
		t.Errorf("%+v", out)
	}
}

func TestCleanRefusesAnythingButIDs(t *testing.T) {
	a := newApp(t)
	cs := client(t, connected(a))
	for _, ids := range [][]string{{}, {"aaaaaaaaaaaa=REMOVE:pr_merged"}, {"one"}} {
		refused(t, cs, "clean", map[string]any{"ids": ids})
	}
	refused(t, cs, "request_status", map[string]any{"request_id": "aaaaaaaaaaaa"})
	if len(a.calls) != 0 {
		t.Error("the app was asked")
	}
	if msg := refused(t, client(t, connected(newApp(t, `"error":{"code":"unknown_request","message":"no such request"}`))), "request_status",
		map[string]any{"request_id": "req-99999999"}); !strings.Contains(msg, "no such request") {
		t.Error(msg)
	}
}

// TestARequestKeepsItsIDWhenTheWaitFails: it exists in the app, so the agent must
// be able to ask about it.
func TestARequestKeepsItsIDWhenTheWaitFails(t *testing.T) {
	a := newApp(t, inState("checking", ""), `"error":{"code":"not_connected","message":"not connected"}`)
	out := call[RequestOutput](t, client(t, connected(a)), "clean", map[string]any{"ids": []string{"aaaaaaaaaaaa"}})
	if out.RequestID != "req-01234567" || out.Status != "checking" || !strings.Contains(out.Hint, "not connected") {
		t.Errorf("%+v", out)
	}
}

// TestDisconnecting takes the connection away during a session: the next call of
// any tool is refused.
func TestDisconnecting(t *testing.T) {
	a := newApp(t)
	var settings applink.Settings
	var broken error
	a.link.Settings = func() (applink.Settings, error) { return settings, broken }
	settings.Connections = []applink.Connection{{ID: "claude-code"}}
	cs := client(t, connected(a))
	call[HistoryOutput](t, cs, "history", map[string]any{})
	fails := func(when string) {
		t.Helper()
		for tool, args := range map[string]map[string]any{"history": {}, "scan": {}, "clean": {"ids": []string{"aaaaaaaaaaaa"}}, "restore": {"id": "aaaaaaaaaaaa"}, "recreate": {"id": "aaaaaaaaaaaa"}} {
			if res, err := cs.CallTool(t.Context(), &mcp.CallToolParams{Name: tool, Arguments: args}); err == nil && !res.IsError {
				t.Errorf("%s: %s still works", when, tool)
			}
		}
	}
	settings.Connections = []applink.Connection{{ID: "codex"}}
	fails("disconnected")
	broken = errors.New("damaged")
	fails("with a list that can't be read")
	if len(a.calls) != 0 {
		t.Error("the app was asked")
	}
}

func TestScanUsesTheAppsFolders(t *testing.T) {
	projects, other := t.TempDir(), t.TempDir()
	repo := filepath.Join(projects, "app")
	for _, dir := range []string{repo, other} {
		if out, err := exec.Command("git", "init", "-q", dir).CombinedOutput(); err != nil {
			t.Fatal(err, string(out))
		}
	}
	app := applink.ScanSettings{Folders: []string{"/not/mounted", projects}, DevicePrefixes: []string{"App_", ""}}
	r, err := ScanInput{}.request(app)
	if err != nil || !r.FromApp || len(r.Repos) != 1 || filepath.Base(r.Repos[0]) != "app" || !slices.Equal(r.DevicePrefixes, []string{"App_"}) {
		t.Errorf("%+v %v", r, err)
	}
	// The agent's own folders and prefixes win.
	r, err = ScanInput{Repos: []string{other}}.request(app)
	if err != nil || r.FromApp || len(r.Repos) != 1 || filepath.Base(r.Repos[0]) != filepath.Base(other) || r.DevicePrefixes != nil {
		t.Errorf("%+v %v", r, err)
	}
	if r, err = (ScanInput{DevicePrefixes: []string{"Mine_"}}).request(app); err != nil || !slices.Equal(r.DevicePrefixes, []string{"Mine_"}) {
		t.Errorf("%+v %v", r, err)
	}
	a := newApp(t)
	a.link.Settings = func() (applink.Settings, error) {
		return applink.Settings{Connections: []applink.Connection{{ID: "claude-code"}}, Scan: app}, nil
	}
	cfg := connected(a)
	cfg.run = func(repos []string, _ scan.Options) found { return found{repos: repos, at: time.Now()} }
	if out := call[ScanOutput](t, client(t, cfg), "scan", map[string]any{}); !strings.Contains(out.Hint, "project folders set in the mobclean app") || len(out.Result.Repos) != 1 {
		t.Errorf("%+v", out)
	}
}

func TestAClosedAppIsSaidToBeOpenedOnlyWhenItWas(t *testing.T) {
	closed := unavailable(&applink.Unavailable{Why: applink.NotRunning}, false)
	opened := unavailable(&applink.Unavailable{Why: applink.NotRunning, Opened: true}, false)
	if strings.Contains(closed, "10 seconds") || !strings.Contains(opened, "10 seconds") {
		t.Errorf("closed: %q, opened: %q", closed, opened)
	}
}
