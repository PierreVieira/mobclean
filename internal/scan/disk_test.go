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
	o := SettleOptions{Interval: time.Second, Stable: 3, Timeout: 30 * time.Second}
	cases := []struct {
		name   string
		freed  int64
		read   func() int64
		want   int64
		sleeps int
	}{
		{"waits while macOS frees the space in the background",
			24, readings(100, 100, 105, 112, 124), 124, 4},
		{"stops once the space stops changing, even short of what was removed",
			24, readings(100, 110, 110, 110, 110, 200), 110, 4},
		{"does not wait when the space is already free",
			24, readings(124), 124, 0},
		{"gives up at the timeout",
			1000, readings(100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 120,
				121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132), 130, 30},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			sleeps := 0
			got := SettledFreeBytes(100, c.freed, c.read, func(time.Duration) { sleeps++ }, o)
			if got != c.want || sleeps != c.sleeps {
				t.Fatalf("got %d after %d sleeps, want %d after %d", got, sleeps, c.want, c.sleeps)
			}
		})
	}
}
