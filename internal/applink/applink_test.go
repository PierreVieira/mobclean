package applink

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// folder is a short one: a socket's path has to fit in 103 bytes.
func folder(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "mobclean")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// app listens as the app does and hands each connection to serve.
func app(t *testing.T, serve func(net.Conn)) *Client {
	t.Helper()
	path := filepath.Join(folder(t), SocketName)
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); serve(c) }()
		}
	}()
	return &Client{Socket: path, Check: func(*net.UnixConn) (string, error) { return "app", nil }}
}

const greeting = `{"v":1,"type":"hello","nonce":"n"}` + "\n"

// answers says hello, then one line per call.
func answers(lines ...string) func(net.Conn) {
	return func(c net.Conn) {
		_, _ = c.Write([]byte(greeting))
		r := bufio.NewReader(c)
		for _, line := range lines {
			if _, err := r.ReadString('\n'); err != nil {
				return
			}
			_, _ = c.Write([]byte(line + "\n"))
		}
	}
}

func request(state State) string {
	b, _ := json.Marshal(reply{V: 1, Type: "reply", Request: &Request{ID: "req-01234567", State: state, Items: []Item{}}})
	return string(b)
}

func why(t *testing.T, err error) *Unavailable {
	t.Helper()
	var u *Unavailable
	if !errors.As(err, &u) {
		t.Fatalf("want the app to be unavailable, got %v", err)
	}
	return u
}

var ids = []string{"aaaaaaaaaaaa"}

func TestCleanWaitsForTheUser(t *testing.T) {
	calls := make(chan call, 2)
	c := app(t, func(c net.Conn) {
		_, _ = c.Write([]byte(greeting))
		r := bufio.NewReader(c)
		for _, s := range []State{Checking, Denied} {
			var got call
			if readLine(r, MaxCall, &got) != nil {
				return
			}
			calls <- got
			_, _ = c.Write([]byte(request(s) + "\n"))
		}
	})
	r, err := c.Clean(t.Context(), "claude-code", ids, 5*time.Second)
	if err != nil || r.State != Denied {
		t.Fatalf("%+v %v", r, err)
	}
	first, second := <-calls, <-calls
	if !reflect.DeepEqual(first, call{V: 1, Nonce: "n", Op: OpClean, Connection: "claude-code", IDs: ids}) {
		t.Errorf("%+v", first)
	}
	if second.Op != OpStatus || second.RequestID != "req-01234567" || second.Nonce != "n" || second.WaitMS <= 4000 || second.WaitMS > 5000 {
		t.Errorf("%+v", second)
	}
}

func TestRefusalIsNotWaitedFor(t *testing.T) {
	c := app(t, answers(request(Refused)))
	if r, err := c.Clean(t.Context(), "codex", ids, time.Hour); err != nil || r.State != Refused {
		t.Fatalf("%+v %v", r, err)
	}
}

func TestNobodyListens(t *testing.T) {
	dir := folder(t)
	c := &Client{Socket: filepath.Join(dir, SocketName)}
	if _, err := c.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotRunning {
		t.Error(err)
	}
	// A crash leaves the file behind.
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: c.Socket})
	if err != nil {
		t.Fatal(err)
	}
	l.SetUnlinkOnClose(false)
	_ = l.Close()
	if _, err := c.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotRunning {
		t.Error(err)
	}
	c.Socket = "/tmp/" + strings.Repeat("a", 100)
	if _, err := c.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotRunning || !strings.Contains(err.Error(), "too long") {
		t.Error(err)
	}
}

func TestAnotherProgramGetsNothing(t *testing.T) {
	got := make(chan string, 1)
	c := app(t, func(c net.Conn) {
		_, _ = c.Write([]byte(greeting))
		line, _ := bufio.NewReader(c).ReadString('\n')
		got <- line
	})
	c.Check = func(*net.UnixConn) (string, error) { return "", errors.New("wrong signature") }
	if _, err := c.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotTrusted || why(t, err).Sent {
		t.Error(err)
	}
	if line := <-got; line != "" {
		t.Errorf("it was sent %q", line)
	}
	// The process at the other end changes after the first check.
	c = app(t, answers(request(Waiting)))
	n := 0
	c.Check = func(*net.UnixConn) (string, error) { n++; return strings.Repeat("x", n), nil }
	if r, err := c.Clean(t.Context(), "codex", ids, 0); r != nil || why(t, err).Why != NotTrusted {
		t.Errorf("%+v %v", r, err)
	}
}

// TestTheAppRefusesThisProgram: it hangs up without a word, as on a server that
// was running before an update.
func TestTheAppRefusesThisProgram(t *testing.T) {
	if _, err := app(t, func(net.Conn) {}).Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotTrusted || why(t, err).Sent {
		t.Error(err)
	}
}

func TestBadAnswers(t *testing.T) {
	for name, serve := range map[string]func(net.Conn){
		"half a hello":  func(c net.Conn) { _, _ = c.Write([]byte(greeting[:10])) },
		"not json":      func(c net.Conn) { _, _ = c.Write([]byte("hello\n")) },
		"long hello":    func(c net.Conn) { _, _ = c.Write(bytes.Repeat([]byte("a"), MaxCall+2)) },
		"newer version": func(c net.Conn) { _, _ = c.Write([]byte(`{"v":2,"type":"hello","nonce":"n"}` + "\n")) },
	} {
		if _, err := app(t, serve).Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NoAnswer || why(t, err).Sent {
			t.Errorf("%s: %v", name, err)
		}
	}
	for name, line := range map[string]string{
		"not json":       "x",
		"empty":          "{}",
		"no request":     `{"v":1,"type":"reply"}`,
		"bad request id": strings.Replace(request(Waiting), "req-01234567", "../../x", 1),
		"too long":       strings.Repeat("a", MaxReply+2),
	} {
		if _, err := app(t, answers(line)).Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NoAnswer || !why(t, err).Sent {
			t.Errorf("%s: %v", name, err)
		}
	}
	for code, want := range map[string]string{ErrNotConnected: "", ErrNotReady: string(NotReady)} {
		_, err := app(t, answers(`{"v":1,"type":"reply","error":{"code":"`+code+`","message":"m"}}`)).Clean(t.Context(), "codex", ids, 0)
		var u *Unavailable
		if got := errors.As(err, &u); err == nil || got != (want != "") || got && string(u.Why) != want {
			t.Errorf("%s: %v", code, err)
		}
	}
}

func TestTheAppQuitsWhileItIsWaitedFor(t *testing.T) {
	r, err := app(t, answers(request(Waiting))).Clean(t.Context(), "codex", ids, time.Minute)
	if r == nil || r.ID != "req-01234567" || why(t, err).Why != NoAnswer || !why(t, err).Sent {
		t.Errorf("%+v %v", r, err)
	}
}

func TestCancelingACallEndsIt(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	c := app(t, func(c net.Conn) {
		_, _ = c.Write([]byte(greeting))
		r := bufio.NewReader(c)
		_, _ = r.ReadString('\n')
		cancel()
		_, _ = r.ReadString('\n')
	})
	if _, err := c.Status(ctx, "codex", "req-01234567", time.Minute); !errors.Is(err, context.Canceled) {
		t.Error(err)
	}
}

func TestCheckIDs(t *testing.T) {
	got, err := CheckIDs([]string{"aaaaaaaaaaaa", "bbbbbbbbbbbb", "aaaaaaaaaaaa"})
	if err != nil || len(got) != 2 {
		t.Errorf("%v %v", got, err)
	}
	many := make([]string, MaxIDs+1)
	for i := range many {
		many[i] = strings.Repeat("0", 9) + string([]byte{'a' + byte(i/36%6), "0123456789abcdef"[i/16%16], "0123456789abcdef"[i%16]})
	}
	for _, bad := range [][]string{nil, {""}, {"aaaaaaaaaaaa=REMOVE:pr_merged"}, {"aaaaaaaaaaaa@b0edce0"}, {"--yes"}, {"AAAAAAAAAAAA"}, many} {
		if _, err := CheckIDs(bad); err == nil {
			t.Errorf("%.40q passed", bad)
		}
	}
}

func TestSettings(t *testing.T) {
	dir := t.TempDir()
	write := func(s string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, SettingsName), []byte(s), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if s, err := ReadSettings(dir); err != nil || s.Knows("claude-code") {
		t.Errorf("no file: %+v %v", s, err)
	}
	for _, bad := range []string{"", "{", "[]", `{"connections":[{"id":"claude-code"}]}`, `{"version":2,"connections":[{"id":"claude-code"}]}`,
		`{"version":1,"x":"` + strings.Repeat("a", maxSettings) + `"}`} {
		write(bad)
		if s, err := ReadSettings(dir); err == nil || s.Knows("claude-code") {
			t.Errorf("%.40q: %+v %v", bad, s, err)
		}
	}
}

// TestSharedFixture reads the messages the app's tests read too: both sides must
// write and take the same ones.
func TestSharedFixture(t *testing.T) {
	b, err := os.ReadFile("../../app/Fixtures/agents/messages.json")
	if err != nil {
		t.Fatal(err)
	}
	var f struct {
		Hello, Settings json.RawMessage
		Calls, Replies  []json.RawMessage
	}
	if err := json.Unmarshal(b, &f); err != nil {
		t.Fatal(err)
	}
	same[hello](t, f.Hello)
	for _, c := range f.Calls {
		same[call](t, c)
	}
	for _, r := range f.Replies {
		same[reply](t, r)
	}
	s := same[Settings](t, f.Settings)
	if !s.Knows("claude-code") || s.Knows("codex") {
		t.Errorf("%+v", s)
	}
}

// same decodes a message, with no field unknown, and encodes it back as it was.
func same[T any](t *testing.T, raw json.RawMessage) T {
	t.Helper()
	var v T
	d := json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	if err := d.Decode(&v); err != nil {
		t.Fatalf("%v\n%s", err, raw)
	}
	b, _ := json.Marshal(v)
	var got, want any
	_, _ = json.Unmarshal(b, &got), json.Unmarshal(raw, &want)
	if !reflect.DeepEqual(got, want) {
		t.Errorf("written as\n%s\nwant\n%s", b, raw)
	}
	return v
}

func TestAround(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	bundle := filepath.Join(root, "mobclean.app")
	helper := filepath.Join(bundle, "Contents", "Helpers", "mobclean")
	for _, p := range []string{helper, filepath.Join(bundle, "Contents", "MacOS", "mobclean"), filepath.Join(root, "bin", "mobclean"),
		filepath.Join(root, "Other.app", "Contents", "Helpers", "mobclean")} {
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, nil, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	link := filepath.Join(root, "mobclean")
	if err := os.Symlink(helper, link); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{helper, link} {
		if a := Around(p); a == nil || a.Path != bundle {
			t.Errorf("%s: %+v", p, a)
		}
	}
	// On its own, in an app with no program, and nowhere.
	for _, p := range []string{filepath.Join(root, "bin", "mobclean"), filepath.Join(root, "Other.app", "Contents", "Helpers", "mobclean"), filepath.Join(root, "no")} {
		if a := Around(p); a != nil {
			t.Errorf("%s: %+v", p, a)
		}
	}
}

// closedApp is a client whose app listens only once it is opened.
func closedApp(t *testing.T, timeout time.Duration, open func(socket string) error) *Client {
	t.Helper()
	c := &Client{Socket: filepath.Join(folder(t), SocketName), opening: make(chan struct{}, 1), timeout: timeout,
		Check: func(*net.UnixConn) (string, error) { return "app", nil }}
	c.Open = func(context.Context) error { return open(c.Socket) }
	return c
}

// listen serves the app's socket, at the path the client already has.
func listen(t *testing.T, path string, serve func(net.Conn)) {
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Error(err)
		return
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); serve(c) }()
		}
	}()
}

func TestAClosedAppIsOpenedOnce(t *testing.T) {
	var opened atomic.Int32
	c := closedApp(t, 5*time.Second, func(path string) error {
		opened.Add(1)
		// As an app does: open returns before it listens.
		time.AfterFunc(150*time.Millisecond, func() { listen(t, path, answers(request(Denied))) })
		return nil
	})
	var wg sync.WaitGroup
	for range 3 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if r, err := c.Clean(t.Context(), "codex", ids, 0); err != nil || r.State != Denied {
				t.Errorf("%+v %v", r, err)
			}
		}()
	}
	wg.Wait()
	if n := opened.Load(); n != 1 {
		t.Errorf("opened %d times", n)
	}
}

func TestAnAppThatDoesNotAnswerIsGivenUpOn(t *testing.T) {
	// It never listens.
	c := closedApp(t, 300*time.Millisecond, func(string) error { return nil })
	start := time.Now()
	if _, err := c.Clean(t.Context(), "codex", ids, time.Hour); why(t, err).Why != NotRunning || why(t, err).Sent || !why(t, err).Opened {
		t.Error(err)
	}
	// It listens, and says nothing.
	quiet := closedApp(t, 300*time.Millisecond, nil)
	quiet.Open = func(context.Context) error {
		listen(t, quiet.Socket, func(c net.Conn) { _, _ = c.Read(make([]byte, 1)) })
		return nil
	}
	if _, err := quiet.Clean(t.Context(), "codex", ids, time.Hour); why(t, err).Why != NoAnswer || why(t, err).Sent {
		t.Error(err)
	}
	if took := time.Since(start); took > 5*time.Second {
		t.Errorf("took %s", took)
	}
	failed := closedApp(t, time.Minute, func(string) error { return errors.New("no such app") })
	if _, err := failed.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotRunning || !why(t, err).Opened || !strings.Contains(err.Error(), "no such app") {
		t.Error(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	gone := closedApp(t, time.Minute, func(string) error { cancel(); return nil })
	if _, err := gone.Clean(ctx, "codex", ids, 0); !errors.Is(err, context.Canceled) {
		t.Error(err)
	}
}

// TestTheLinkOutlivesTheOpening: the 10 seconds are for the app to answer, not
// for the user.
func TestTheLinkOutlivesTheOpening(t *testing.T) {
	c := closedApp(t, 300*time.Millisecond, nil)
	c.Open = func(context.Context) error {
		listen(t, c.Socket, func(conn net.Conn) {
			_, _ = conn.Write([]byte(greeting))
			r := bufio.NewReader(conn)
			_, _ = r.ReadString('\n')
			_, _ = conn.Write([]byte(request(Waiting) + "\n"))
			_, _ = r.ReadString('\n')
			time.Sleep(500 * time.Millisecond)
			_, _ = conn.Write([]byte(request(Denied) + "\n"))
		})
		return nil
	}
	if r, err := c.Clean(t.Context(), "codex", ids, 5*time.Second); err != nil || r.State != Denied {
		t.Errorf("%+v %v", r, err)
	}
}

// TestAnOpenedAppIsChecked: opening it makes nobody trusted.
func TestAnOpenedAppIsChecked(t *testing.T) {
	c := closedApp(t, 5*time.Second, func(path string) error { listen(t, path, answers(request(Waiting))); return nil })
	c.Check = func(*net.UnixConn) (string, error) { return "", errors.New("another copy") }
	if _, err := c.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotTrusted || why(t, err).Sent {
		t.Error(err)
	}
	unready := closedApp(t, 5*time.Second, func(path string) error {
		listen(t, path, answers(`{"v":1,"type":"reply","error":{"code":"not_ready","message":"m"}}`))
		return nil
	})
	if _, err := unready.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotReady {
		t.Error(err)
	}
}

func TestOnlyANewRequestOpensTheApp(t *testing.T) {
	c := closedApp(t, time.Second, func(string) error { t.Error("opened"); return nil })
	if _, err := c.Status(t.Context(), "codex", "req-01234567", 0); why(t, err).Why != NotRunning || why(t, err).Opened {
		t.Error(err)
	}
	// No app could listen there.
	c.Socket = "/tmp/" + strings.Repeat("a", 100)
	if _, err := c.Clean(t.Context(), "codex", ids, 0); why(t, err).Why != NotRunning || why(t, err).Opened {
		t.Error(err)
	}
}

func TestOpenTakesThisBundleAndLittleOfTheEnvironment(t *testing.T) {
	a := &App{Path: "/Applications/Other place/mobclean.app"}
	if got := openArgs(a.Path); !reflect.DeepEqual(got, []string{"-g", "-a", a.Path, "--args", "--opened-for-agent"}) {
		t.Errorf("%q", got)
	}
	got := openEnv([]string{"HOME=/Users/me", "MOBCLEAN_HOME=/data=1", "MOBCLEAN_CLI=/tmp/evil", "MOBCLEAN_FIXTURES=/f",
		"GH_TOKEN=secret", "PATH=/tmp", "DYLD_INSERT_LIBRARIES=/x"})
	if !reflect.DeepEqual(got, []string{"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/Users/me", "MOBCLEAN_HOME=/data=1"}) {
		t.Errorf("%q", got)
	}
	if c := NewClient(a, "/data"); c.Open == nil || c.timeout != 10*time.Second {
		t.Errorf("%+v", c)
	}
}
