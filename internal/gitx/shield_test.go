package gitx

import (
	"syscall"
	"testing"
	"time"
)

func TestSignalShieldedStopsTheRunningCommand(t *testing.T) {
	done := make(chan error)
	go func() {
		_, err := RunShielded("", nil, "sleep", "30")
		done <- err
	}()
	deadline := time.Now().Add(5 * time.Second)
	for shieldedGroup.Load() == 0 {
		if time.Now().After(deadline) {
			t.Fatal("the command never started")
		}
		time.Sleep(10 * time.Millisecond)
	}
	SignalShielded(syscall.SIGTERM)
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("a killed command must fail")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the signal did not reach the shielded command")
	}
	if shieldedGroup.Load() != 0 {
		t.Fatal("no shielded command runs now")
	}
	SignalShielded(syscall.SIGTERM) // none running: nothing happens
}
