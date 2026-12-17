package scan

import (
	"syscall"
	"time"
)

// FreeBytes is the space available on the data volume. On macOS "/" is a sealed
// system snapshot; user files live on /System/Volumes/Data.
func FreeBytes() int64 {
	for _, path := range []string{"/System/Volumes/Data", "/"} {
		var st syscall.Statfs_t
		if syscall.Statfs(path, &st) == nil {
			return int64(st.Bavail) * int64(st.Bsize)
		}
	}
	return 0
}

// SettleOptions bound how long SettledFreeBytes waits.
type SettleOptions struct {
	Interval time.Duration // between two readings
	Stable   int           // readings in a row with no change that count as done
	Timeout  time.Duration
}

// DefaultSettle is what clean uses.
var DefaultSettle = SettleOptions{Interval: 500 * time.Millisecond, Stable: 6, Timeout: 30 * time.Second}

// SettledFreeBytes is the free space once the removals show in it. macOS frees
// deleted files in the background (APFS, and simctl deletes simulators after it
// returns), so a reading right after the removals misses most of them. It
// returns as soon as the free space grew by what was removed, or stopped
// changing, or after the timeout.
func SettledFreeBytes(before, freed int64, read func() int64, sleep func(time.Duration), o SettleOptions) int64 {
	target := before + freed*9/10
	last, same := read(), 0
	for waited := time.Duration(0); last < target && same < o.Stable && waited < o.Timeout; waited += o.Interval {
		sleep(o.Interval)
		cur := read()
		if cur == last {
			same++
		} else {
			same = 0
		}
		last = cur
	}
	return last
}
