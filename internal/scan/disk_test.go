package scan

import (
	"testing"
	"time"
)

// readings returns the values one by one, then repeats the last.
func readings(values ...int64) func() int64 {
	i := 0
	return func() int64 {
		v := values[min(i, len(values)-1)]
		i++
		return v
	}
}

func TestSettledFreeBytes(t *testing.T) {
	o := SettleOptions{Interval: time.Second, Stable: 3, Tolerance: 1, MinWait: 5 * time.Second, Timeout: 20 * time.Second}
	cases := []struct {
		name   string
		freed  int64
		read   func() int64
		want   int64
		sleeps int
	}{
		{"waits while macOS frees the space in the background",
			100, readings(1000, 1000, 1050, 1080, 1100), 1100, 4},
		{"waits through a slow start instead of stopping on the first flat readings",
			100, readings(1000, 1000, 1000, 1000, 1000, 1060, 1095), 1095, 6},
		{"stops once the space grew and stopped changing, short of the target (a snapshot holds the rest)",
			100, readings(1000, 1040, 1041, 1040, 1041, 1100), 1041, 4},
		{"stops after MinWait when the space never grows",
			100, readings(1000, 999, 1000, 999, 1000, 999, 1000), 999, 5},
		{"does not wait when the space is already free",
			100, readings(1100), 1100, 0},
		{"does not wait when nothing was removed",
			0, readings(990, 1000), 990, 0},
		{"gives up at the timeout when the space keeps moving",
			100, func() func() int64 {
				v := int64(1000)
				return func() int64 { v += 3; return v }
			}(), 1063, 20},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			sleeps := 0
			got := SettledFreeBytes(1000, c.freed, c.read, func(time.Duration) { sleeps++ }, o)
			if got != c.want || sleeps != c.sleeps {
				t.Fatalf("got %d after %d sleeps, want %d after %d", got, sleeps, c.want, c.sleeps)
			}
		})
	}
}

func TestSettledFreeBytesWithNoIntervalReadsOnce(t *testing.T) {
	got := SettledFreeBytes(1000, 100, readings(1000, 1100), func(time.Duration) { t.Fatal("must not sleep") }, SettleOptions{})
	if got != 1000 {
		t.Fatalf("got %d", got)
	}
}
