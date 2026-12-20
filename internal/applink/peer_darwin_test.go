package applink

import (
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// toMyself is a socket whose other end is this test's own process.
func toMyself(t *testing.T) *net.UnixConn {
	t.Helper()
	l, err := net.Listen("unix", filepath.Join(folder(t), SocketName))
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c, err := net.Dial("unix", l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = c.Close() })
	other, err := l.Accept()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = other.Close() })
	return c.(*net.UnixConn)
}

// bundle makes an app whose program is a copy of the one at path.
func bundle(t *testing.T, path string) *App {
	t.Helper()
	a := &App{Path: filepath.Join(t.TempDir(), "mobclean.app")}
	if err := os.MkdirAll(filepath.Dir(a.executable()), 0o755); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(a.executable(), b, 0o755); err != nil {
		t.Fatal(err)
	}
	return a
}

// TestCheck runs as the app would: this test is signed ad hoc, by Go's linker.
func TestCheck(t *testing.T) {
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	if team, err := ownTeam(); err != nil || team != "" {
		t.Skipf("this test binary is not signed ad hoc: %q %v", team, err)
	}
	conn := toMyself(t)
	mark, err := bundle(t, self).check(conn)
	if err != nil || mark == "" {
		t.Errorf("the app itself: %v", err)
	}
	// Another program, validly signed, and the same one signed again: other code.
	for _, path := range []string{"/bin/ls", self} {
		other := bundle(t, path)
		if out, err := exec.Command("/usr/bin/codesign", "--force", "--sign", "-", "--identifier", appIdentifier, other.executable()).CombinedOutput(); err != nil {
			t.Fatalf("%v: %s", err, out)
		}
		if _, err := other.check(conn); err == nil || !strings.Contains(err.Error(), "failed to satisfy") {
			t.Errorf("the app has another program (%s), and the peer got %v", path, err)
		}
	}
}

// TestAPidUsedAgainIsAnotherProcess asks the kernel about this process with the
// token of an earlier run of its pid.
func TestAPidUsedAgainIsAnotherProcess(t *testing.T) {
	token, err := peerToken(toMyself(t))
	if err != nil {
		t.Fatal(err)
	}
	if int(token.pid()) != os.Getpid() || int(token.uid()) != os.Geteuid() {
		t.Fatalf("%v", token)
	}
	if _, err := runningHash(&token); err != nil {
		t.Fatal(err)
	}
	token[7]--
	if h, err := runningHash(&token); err == nil {
		t.Errorf("an old token gave %s", h)
	}
}

// TestDeveloperIDRequirement only checks what can be without a certificate: that
// codesign reads the requirement, and that code signed by others doesn't pass.
func TestDeveloperIDRequirement(t *testing.T) {
	err := satisfies("/bin/ls", requirement(strings.Repeat("0", 40), "ABCDE12345"))
	if err == nil || !strings.Contains(err.Error(), "failed to satisfy") {
		t.Error(err)
	}
}
