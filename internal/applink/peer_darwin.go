package applink

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

// From <sys/un.h>, <bsm/audit.h> and <sys/codesign.h>. The command is built
// without cgo, so it can't call Security.framework.
const (
	solLocal       = 0
	localPeerToken = 6

	sysCsops           = 169
	sysCsopsAuditToken = 170
	csOpsStatus        = 0
	csOpsCDHash        = 5
	csOpsTeamID        = 14

	csValid = 0x1
)

// appIdentifier is the app's bundle id, which its signature carries.
const appIdentifier = "io.github.pierrevieira.mobclean"

// auditToken names one run of one program: unlike a pid, it is not reused.
type auditToken [8]uint32

func (t *auditToken) uid() uint32 { return t[1] }
func (t *auditToken) pid() uint32 { return t[5] }

// peerToken is the audit token of the process at the other end.
func peerToken(conn *net.UnixConn) (auditToken, error) {
	var t auditToken
	raw, err := conn.SyscallConn()
	if err != nil {
		return t, err
	}
	var errno syscall.Errno
	err = raw.Control(func(fd uintptr) {
		size := uint32(unsafe.Sizeof(t))
		_, _, errno = syscall.Syscall6(syscall.SYS_GETSOCKOPT, fd, solLocal, localPeerToken,
			uintptr(unsafe.Pointer(&t)), uintptr(unsafe.Pointer(&size)), 0)
	})
	if err == nil && errno != 0 {
		err = errno
	}
	return t, err
}

// csops asks the kernel about the signature of the code t runs. It fails when
// that process is gone, its pid in use by another one or not.
func csops(t *auditToken, op uintptr, out unsafe.Pointer, size uintptr) error {
	if _, _, errno := syscall.Syscall6(sysCsopsAuditToken, uintptr(t.pid()), op, uintptr(out), size, uintptr(unsafe.Pointer(t)), 0); errno != 0 {
		return errno
	}
	return nil
}

// runningHash is the hash of the code a process runs (its cdhash, in hex), as
// the kernel checked it.
func runningHash(t *auditToken) (string, error) {
	var flags uint32
	if err := csops(t, csOpsStatus, unsafe.Pointer(&flags), unsafe.Sizeof(flags)); err != nil {
		return "", err
	}
	if flags&csValid == 0 {
		return "", errors.New("its signature is not valid")
	}
	var h [20]byte
	if err := csops(t, csOpsCDHash, unsafe.Pointer(&h[0]), unsafe.Sizeof(h)); err != nil {
		return "", err
	}
	return hex.EncodeToString(h[:]), nil
}

var teamID = regexp.MustCompile(`^[A-Z0-9]{10}$`)

// ownTeam is the Developer ID team this command is signed by, or empty when its
// signature names none, as in an ad-hoc build. The kernel leaves the ad-hoc mark
// out of a running program's flags, so the team is what tells.
func ownTeam() (string, error) {
	// An 8-byte header (a type and the length), then the text.
	var b [72]byte
	_, _, errno := syscall.Syscall6(sysCsops, uintptr(os.Getpid()), csOpsTeamID, uintptr(unsafe.Pointer(&b[0])), unsafe.Sizeof(b), 0, 0)
	if errno == syscall.ENOENT {
		return "", nil
	}
	if errno != 0 {
		return "", fmt.Errorf("this mobclean's signature can't be read: %w", errno)
	}
	team, _, _ := strings.Cut(string(b[8:]), "\x00")
	if !teamID.MatchString(team) {
		return "", fmt.Errorf("this mobclean's signature has a strange team: %q", team)
	}
	return team, nil
}

// requirement is what the app's code on disk must satisfy: to be the code that
// runs at the other end and, when this command is signed with a Developer ID, to
// be signed with the same team's, as mobclean.
func requirement(hash, team string) string {
	r := fmt.Sprintf(`cdhash H"%s"`, hash)
	if team != "" {
		r += fmt.Sprintf(` and identifier "%s" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists`+
			` and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "%s"`, appIdentifier, team)
	}
	return r
}

// satisfies checks the signature of the program at path against a requirement.
func satisfies(path, requirement string) error {
	ctx, cancel := context.WithTimeout(context.Background(), answerTimeout)
	defer cancel()
	var failed error
	// Why: the code hash differs per architecture, and the app can run as either
	// one (Rosetta).
	for _, arch := range []string{"arm64", "x86_64"} {
		cmd := exec.CommandContext(ctx, "/usr/bin/codesign", "--verify", "--architecture", arch, "-R="+requirement, path)
		cmd.WaitDelay = time.Second
		out, err := cmd.CombinedOutput()
		if err == nil {
			return nil
		}
		failed = errors.Join(failed, fmt.Errorf("%s: %w: %s", arch, err, strings.TrimSpace(string(out))))
	}
	return failed
}

// check fails unless the other end runs the app around this command.
func (a *App) check(conn *net.UnixConn) (string, error) {
	t, err := peerToken(conn)
	if err != nil {
		return "", fmt.Errorf("who is on the socket can't be read: %w", err)
	}
	process := fmt.Sprint(t)
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.checked == process {
		return process, nil
	}
	if err := runs(&t, a.executable()); err != nil {
		return "", fmt.Errorf("the program on the socket is not %s: %w", a.Path, err)
	}
	a.checked = process
	return process, nil
}

// runs fails unless the process t runs the program at path, as this user, signed
// as requirement says.
func runs(t *auditToken, path string) error {
	if int(t.uid()) != os.Geteuid() {
		return errors.New("it is another user's")
	}
	hash, err := runningHash(t)
	if err != nil {
		return fmt.Errorf("its signature can't be read: %w", err)
	}
	team, err := ownTeam()
	if err != nil {
		return err
	}
	return satisfies(path, requirement(hash, team))
}
