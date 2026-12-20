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
	csAdhoc = 0x2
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

// ownTeam is the Developer ID team this command is signed by, or empty when it
// is signed ad hoc.
func ownTeam() (string, error) {
	pid := uintptr(os.Getpid())
	var flags uint32
	if _, _, errno := syscall.Syscall6(sysCsops, pid, csOpsStatus, uintptr(unsafe.Pointer(&flags)), unsafe.Sizeof(flags), 0, 0); errno != 0 {
		return "", errno
	}
	if flags&csAdhoc != 0 {
		return "", nil
	}
	// An 8-byte header (a type and the length), then the text.
	var b [72]byte
	if _, _, errno := syscall.Syscall6(sysCsops, pid, csOpsTeamID, uintptr(unsafe.Pointer(&b[0])), unsafe.Sizeof(b), 0, 0); errno != 0 {
		return "", fmt.Errorf("this mobclean has no team in its signature: %w", errno)
	}
	team, _, _ := strings.Cut(string(b[8:]), "\x00")
	if !teamID.MatchString(team) {
		return "", errors.New("this mobclean's signature has no team")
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
	var err error
	// Why: the code hash differs per architecture, and the app can run as either
	// one (Rosetta).
	for _, arch := range []string{"arm64", "x86_64"} {
		var out []byte
		cmd := exec.CommandContext(ctx, "/usr/bin/codesign", "--verify", "--architecture", arch, "-R="+requirement, path)
		cmd.WaitDelay = time.Second
		if out, err = cmd.CombinedOutput(); err == nil {
			return nil
		}
		err = fmt.Errorf("%w: %s", err, strings.TrimSpace(string(out)))
	}
	return err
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
	if int(t.uid()) != os.Geteuid() {
		return "", errors.New("the socket belongs to another user")
	}
	hash, err := runningHash(&t)
	if err != nil {
		return "", fmt.Errorf("the signature of the program on the socket can't be read: %w", err)
	}
	team, err := ownTeam()
	if err != nil {
		return "", err
	}
	if err := satisfies(a.executable(), requirement(hash, team)); err != nil {
		return "", fmt.Errorf("the program on the socket is not %s: %w", a.Path, err)
	}
	a.checked = process
	return process, nil
}
