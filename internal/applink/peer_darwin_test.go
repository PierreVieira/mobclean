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

// signedAgain is a copy of a program with a signature of its own.
func signedAgain(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(t.TempDir(), "mobclean")
	if err := os.WriteFile(out, b, 0o755); err != nil {
		t.Fatal(err)
	}
	if msg, err := exec.Command("/usr/bin/codesign", "--force", "--sign", "-", "--identifier", appIdentifier, out).CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, msg)
	}
	return out
}

// TestRuns takes this test's own process for the app: Go's linker signed it ad
// hoc, so it has no team, as an ad-hoc build of mobclean.
func TestRuns(t *testing.T) {
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	if team, err := ownTeam(); err != nil || team != "" {
		t.Fatalf("this test binary should have no team: %q %v", team, err)
	}
	conn := toMyself(t)
	token, err := peerToken(conn)
	if err != nil {
		t.Fatal(err)
	}
	if err := runs(&token, self); err != nil {
		t.Errorf("the program itself: %v", err)
	}
	// Another program, and this one signed again: other code.
	for _, path := range []string{"/bin/ls", self} {
		if err := runs(&token, signedAgain(t, path)); err == nil || !strings.Contains(err.Error(), "failed to satisfy") {
			t.Errorf("a copy of %s: %v", path, err)
		}
	}
	other := token
	other[1]++
	if err := runs(&other, self); err == nil {
		t.Error("another user passed")
	}
	if mark, err := (&App{Path: t.TempDir()}).check(conn); err == nil || mark != "" {
		t.Errorf("an app with no program: %q", mark)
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
