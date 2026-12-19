package gitx

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// TestRunContextStopsWhatTheCommandStarted cancels a command that ignores
// SIGTERM and has a child holding its output: both must go, and soon.
func TestRunContextStopsWhatTheCommandStarted(t *testing.T) {
	child := filepath.Join(t.TempDir(), "child")
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() {
		_, err := RunContext(ctx, "", 0, "sh", "-c", "trap '' TERM; sleep 30 & echo $! > "+child+".tmp; mv "+child+".tmp "+child+"; wait")
		done <- err
	}()
	var pid int
	for end := time.Now().Add(5 * time.Second); pid == 0; time.Sleep(10 * time.Millisecond) {
		if b, err := os.ReadFile(child); err == nil {
			pid, _ = strconv.Atoi(strings.TrimSpace(string(b)))
		}
		if time.Now().After(end) {
			t.Fatal("the command never started")
		}
	}
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Error("a stopped command must fail")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the command went on")
	}
	for end := time.Now().Add(2 * time.Second); syscall.Kill(pid, 0) == nil; time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			_ = syscall.Kill(pid, syscall.SIGKILL)
			t.Fatal("the child outlived the command")
		}
	}
	if _, err := RunContext(ctx, "", 0, "true"); err == nil {
		t.Error("a command started on a context that is done")
	}
}

// TestNoContextStaysInTheTerminalsGroup: the command line passes none, and its
// commands must get the terminal's Ctrl-C as before.
func TestNoContextStaysInTheTerminalsGroup(t *testing.T) {
	group := func(ctx context.Context) int {
		t.Helper()
		out, err := RunContext(ctx, "", 0, "sh", "-c", "ps -o pgid= -p $$")
		if err != nil {
			t.Fatal(err)
		}
		n, _ := strconv.Atoi(strings.TrimSpace(out))
		return n
	}
	if group(nil) != syscall.Getpgrp() {
		t.Error("without a context, the command left the group")
	}
	if group(t.Context()) == syscall.Getpgrp() {
		t.Error("with a context, stopping the command would stop this process too")
	}
}
