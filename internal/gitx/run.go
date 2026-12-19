package gitx

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

// ErrTimeout is returned by RunTimeout when the command ran out of time.
var ErrTimeout = errors.New("timed out")

// Run executes a command in dir and returns its trimmed stdout.
func Run(dir string, env []string, name string, args ...string) (string, error) {
	return run(runOpts{}, dir, env, name, args...)
}

func Git(dir string, args ...string) (string, error) {
	return Run(dir, nil, "git", args...)
}

// RunShielded is Run for a command that removes something: it runs in a
// process group of its own, so the SIGINT a terminal sends its whole
// foreground group on Ctrl-C does not kill it halfway. Only for commands that
// never prompt: one outside the foreground group can't read the terminal.
func RunShielded(dir string, env []string, name string, args ...string) (string, error) {
	return run(runOpts{shielded: true}, dir, env, name, args...)
}

// GitShielded is RunShielded for git.
func GitShielded(dir string, args ...string) (string, error) {
	return RunShielded(dir, nil, "git", args...)
}

// RunTimeout is Run with a time limit; 0 means none. On time, the command and
// what it started (git's ssh or https helper) get SIGTERM, so git can remove
// its lock files, then SIGKILL two seconds later; ErrTimeout is returned
// (wrapped). It runs in a group of its own, so it can't prompt on the terminal.
func RunTimeout(dir string, timeout time.Duration, name string, args ...string) (string, error) {
	if timeout <= 0 {
		return Run(dir, nil, name, args...)
	}
	return run(runOpts{timeout: timeout}, dir, nil, name, args...)
}

// RunContext is RunTimeout that also stops the command, and what it started,
// once ctx is done. A nil ctx is never done: it is then RunTimeout as it is, and
// with no timeout the command stays in the terminal's group, where Ctrl-C
// reaches it.
func RunContext(ctx context.Context, dir string, timeout time.Duration, name string, args ...string) (string, error) {
	if ctx == nil {
		return RunTimeout(dir, timeout, name, args...)
	}
	return run(runOpts{ctx: ctx, timeout: timeout}, dir, nil, name, args...)
}

type runOpts struct {
	shielded bool
	timeout  time.Duration
	ctx      context.Context // nil: nothing but the timeout stops it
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

func run(o runOpts, dir string, env []string, name string, args ...string) (string, error) {
	ctx := context.Background()
	if o.ctx != nil {
		ctx = o.ctx
	}
	stoppable := o.timeout > 0 || o.ctx != nil
	if o.timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, o.timeout)
		defer cancel()
	}
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Dir = dir
	ownGroup := o.shielded || stoppable
	if ownGroup {
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	}
	if stoppable {
		// With Setpgid, the group's id is the child's pid.
		cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
		cmd.WaitDelay = 2 * time.Second
	}
	if len(env) > 0 {
		cmd.Env = append(os.Environ(), env...)
	}
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Start()
	if err == nil {
		if o.shielded {
			shieldedGroup.Store(int64(cmd.Process.Pid))
		}
		err = cmd.Wait()
		if o.shielded {
			shieldedGroup.Store(0)
		}
		if stoppable && ctx.Err() != nil {
			// Why: whatever ignored SIGTERM, or outlived git, goes now.
			_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		}
	}
	// Why: a helper git left running (an ssh ControlPersist master) can hold
	// the pipes after git itself succeeded; that is no failure.
	if errors.Is(err, exec.ErrWaitDelay) && cmd.ProcessState != nil && cmd.ProcessState.Success() {
		err = nil
	}
	if err != nil && ctx.Err() == context.DeadlineExceeded {
		return "", fmt.Errorf("%s %s: %w after %s", name, strings.Join(args, " "), ErrTimeout, o.timeout)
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
