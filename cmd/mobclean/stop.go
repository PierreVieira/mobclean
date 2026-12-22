package main

import (
	"fmt"
	"os"
	"os/signal"
	"sync"
	"sync/atomic"
	"syscall"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// stopper turns SIGINT and SIGTERM during removal into a request to stop
// after the item being removed, so nothing is left half deleted. A second
// signal exits at once.
type stopper struct {
	sig  atomic.Int32 // the first signal's number; 0 while none came
	ch   chan os.Signal
	done chan struct{}
	once sync.Once
}

// catchStop starts catching the signals. Call release once removal is over.
func catchStop() *stopper {
	s := &stopper{ch: make(chan os.Signal, 2), done: make(chan struct{})}
	signal.Notify(s.ch, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		for {
			select {
			case sig := <-s.ch:
				n := int32(sig.(syscall.Signal))
				if !s.sig.CompareAndSwap(0, n) {
					// Why: the git or simctl removing the item runs in a group of its
					// own (gitx.RunShielded), out of the terminal's reach; stop it too.
					gitx.SignalShielded(syscall.Signal(n))
					fmt.Fprintln(os.Stderr, "mobclean: stopped at once; the item being removed may be partly gone, and is not in the history")
					os.Exit(128 + int(n))
				}
				fmt.Fprintln(os.Stderr, "mobclean: stopping after the item being removed (again to stop at once)")
			case <-s.done:
				return
			}
		}
	}()
	return s
}

// stopped tells whether a signal asked to stop.
func (s *stopper) stopped() bool { return s.sig.Load() != 0 }

// exitCode is 128 + the signal's number, as a shell reports a process a
// signal ended: 130 for SIGINT, 143 for SIGTERM.
func (s *stopper) exitCode() int { return 128 + int(s.sig.Load()) }

// release stops catching the signals; a signal after it has its usual effect.
// Safe to call more than once.
func (s *stopper) release() {
	s.once.Do(func() {
		signal.Stop(s.ch)
		close(s.done)
	})
}
