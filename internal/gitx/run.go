package gitx

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"syscall"
)

// shielded makes commands run in a process group of their own, so the SIGINT
// a terminal sends its whole foreground group on Ctrl-C does not kill a git or
// simctl that is halfway through removing something. Off by default: a command
// in another group can't prompt on the terminal (ssh asking for a passphrase
// during git fetch would stop).
var shielded atomic.Bool

// ShieldFromSignals turns that on (clean, once removal begins) or off.
func ShieldFromSignals(on bool) { shielded.Store(on) }

// Run executes a command in dir and returns its trimmed stdout.
func Run(dir string, env []string, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	if shielded.Load() {
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	}
	if len(env) > 0 {
		cmd.Env = append(os.Environ(), env...)
	}
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("%s %s: %v: %s", name, strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return strings.TrimSpace(stdout.String()), nil
}

func Git(dir string, args ...string) (string, error) {
	return Run(dir, nil, "git", args...)
}

func HasCommand(name string) bool {
	_, err := exec.LookPath(name)
	return err == nil
}
