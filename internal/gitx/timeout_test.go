package gitx

import (
	"errors"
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
