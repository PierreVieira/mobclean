package gitx

import (
	"errors"
	"os"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestRunTimeoutKillsASlowCommand(t *testing.T) {
	start := time.Now()
	_, err := RunTimeout("", 200*time.Millisecond, "sleep", "10")
	if !errors.Is(err, ErrTimeout) {
		t.Fatalf("err %v, want a timeout", err)
	}
	if took := time.Since(start); took > 5*time.Second {
		t.Fatalf("took %s", took)
	}
}

func TestRunTimeoutKeepsTheOutput(t *testing.T) {
	out, err := RunTimeout("", 5*time.Second, "echo", "hi")
	if err != nil || out != "hi" {
		t.Fatalf("%q %v", out, err)
	}
	if _, err := RunTimeout("", 5*time.Second, "false"); err == nil || errors.Is(err, ErrTimeout) {
		t.Fatalf("a failing command is not a timeout: %v", err)
	}
}

func TestRunTimeoutStopsWhatTheCommandStarted(t *testing.T) {
	dir := t.TempDir()
	// The shell starts a child that would outlive it, like git's ssh.
	script := "sleep 30 & echo $! > " + dir + "/child; wait"
	if _, err := RunTimeout("", 300*time.Millisecond, "sh", "-c", script); !errors.Is(err, ErrTimeout) {
		t.Fatalf("err %v", err)
	}
	pid, err := os.ReadFile(dir + "/child")
	if err != nil {
		t.Fatal(err)
	}
	n, _ := strconv.Atoi(strings.TrimSpace(string(pid)))
	time.Sleep(100 * time.Millisecond)
	if syscall.Kill(n, 0) == nil {
		_ = syscall.Kill(n, syscall.SIGKILL)
		t.Fatal("the child outlived the timeout")
	}
}
