package gitx

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"time"
)

// ErrTimeout is returned by RunTimeout when the command ran out of time.
var ErrTimeout = errors.New("timed out")

// RunTimeout is Run with a time limit; 0 means none. A command that runs out
// of time is killed and ErrTimeout returned (wrapped).
func RunTimeout(dir string, timeout time.Duration, name string, args ...string) (string, error) {
	if timeout <= 0 {
		return Run(dir, nil, name, args...)
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Dir = dir
	// Why: git fetch hands the network to a child (ssh, git-remote-https) that
	// keeps the output pipes open after git is killed; don't wait for it.
	cmd.WaitDelay = 2 * time.Second
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Run()
	if ctx.Err() == context.DeadlineExceeded {
		return "", fmt.Errorf("%s %s: %w after %s", name, strings.Join(args, " "), ErrTimeout, timeout)
	}
	if err != nil {
		return "", fmt.Errorf("%s %s: %v: %s", name, strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return strings.TrimSpace(stdout.String()), nil
}
