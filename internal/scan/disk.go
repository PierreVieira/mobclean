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
	// Stable is how many readings in a row within Tolerance of the previous
	// one count as "stopped changing".
	Stable    int
	Tolerance int64
	// MinWait is how long to wait for the space to start growing before a
	// flat reading may end the wait.
	MinWait time.Duration
	Timeout time.Duration
}

// DefaultSettle is what clean uses.
func DefaultSettle() SettleOptions {
	return SettleOptions{Interval: 500 * time.Millisecond, Stable: 4, Tolerance: 1 << 20, MinWait: 5 * time.Second, Timeout: 20 * time.Second}
}

// SettledFreeBytes is the free space once the removals show in it. macOS frees
// deleted files in the background (APFS, and simctl deletes simulators after it
// returns), so a reading right after the removals misses most of them. It
// stops when the space grew by 90% of what was removed; or when it stopped
// changing, once it started growing or MinWait passed (a local snapshot may
// keep the blocks, so the target is not always reached); or at the timeout.
func SettledFreeBytes(before, freed int64, read func() int64, sleep func(time.Duration), o SettleOptions) int64 {
	last := read()
	if freed <= 0 || o.Interval <= 0 {
		return last
	}
	target := before + freed*9/10
	same := 0
	for waited := time.Duration(0); last < target && waited < o.Timeout; {
		sleep(o.Interval)
		waited += o.Interval
		cur := read()
		if d := cur - last; d <= o.Tolerance && d >= -o.Tolerance {
			same++
		} else {
			same = 0
		}
		last = cur
		grew := last > before+o.Tolerance
		if same >= o.Stable && (grew || waited >= o.MinWait) {
			break
		}
	}
	return last
}
