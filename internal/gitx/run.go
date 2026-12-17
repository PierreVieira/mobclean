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

// Run executes a command in dir and returns its trimmed stdout.
func Run(dir string, env []string, name string, args ...string) (string, error) {
	return run(false, dir, env, name, args...)
}

func Git(dir string, args ...string) (string, error) {
	return Run(dir, nil, "git", args...)
}

// RunShielded is Run for a command that removes something: it runs in a
// process group of its own, so the SIGINT a terminal sends its whole
// foreground group on Ctrl-C does not kill it halfway. Only for commands that
// never prompt: one outside the foreground group can't read the terminal.
func RunShielded(dir string, env []string, name string, args ...string) (string, error) {
	return run(true, dir, env, name, args...)
}

// GitShielded is RunShielded for git.
func GitShielded(dir string, args ...string) (string, error) {
	return RunShielded(dir, nil, "git", args...)
}

// shieldedGroup is the process group of the shielded command running now, 0
// when none: commands that remove run one at a time.
var shieldedGroup atomic.Int64

// SignalShielded sends sig to the shielded command running now, if any: a
// user who insists on stopping at once stops it too, rather than leaving it
// removing in the background.
func SignalShielded(sig syscall.Signal) {
	if pgid := shieldedGroup.Load(); pgid > 0 {
		_ = syscall.Kill(-int(pgid), sig)
	}
}

func run(shielded bool, dir string, env []string, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	if shielded {
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	}
	if len(env) > 0 {
		cmd.Env = append(os.Environ(), env...)
	}
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Start()
	if err == nil {
		if shielded {
			// With Setpgid, the group's id is the child's pid.
			shieldedGroup.Store(int64(cmd.Process.Pid))
		}
		err = cmd.Wait()
		if shielded {
			shieldedGroup.Store(0)
		}
	}
	if err != nil {
		return "", fmt.Errorf("%s %s: %v: %s", name, strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return strings.TrimSpace(stdout.String()), nil
}

func HasCommand(name string) bool {
	_, err := exec.LookPath(name)
	return err == nil
}
