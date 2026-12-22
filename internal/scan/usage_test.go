package scan

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
)

const mib = 1 << 20

func usageOf(files ...fileUsage) *usage {
	u := newUsage()
	for _, f := range files {
		u.add(f)
	}
	return u
}

func clone(id uint64, refcnt uint32, alloc int64) fileUsage {
	return fileUsage{alloc: alloc, cloneInfo: true, cloneID: id, refcnt: refcnt, mayShare: true}
}

func onDev(f fileUsage, dev uint64) fileUsage { f.dev = dev; return f }

func link(ino uint64, nlink uint32, alloc int64) fileUsage {
	return fileUsage{alloc: alloc, ino: ino, nlink: nlink}
}

func TestFreedTogether(t *testing.T) {
	plain := fileUsage{alloc: 10 * mib, cloneInfo: true, priv: 10 * mib}
	noInfo := fileUsage{alloc: 7 * mib} // not APFS: counted as du does
	modified := fileUsage{alloc: 10 * mib, cloneInfo: true, priv: mib, mayShare: true, refcnt: 1}
	cases := []struct {
		name string
		sets []*usage
		want int64
	}{
		{"files that share nothing count whole", []*usage{usageOf(plain, noInfo)}, 17 * mib},
		{"a modified clone frees only its own bytes", []*usage{usageOf(modified)}, mib},
		{"a clone whose twin stays frees nothing", []*usage{usageOf(clone(1, 2, 10*mib))}, 0},
		{"two clones in one folder free the blocks once", []*usage{usageOf(clone(1, 2, 10*mib), clone(1, 2, 10*mib))}, 10 * mib},
		{"clones split over two items free the blocks once, together", []*usage{usageOf(clone(1, 2, 10*mib)), usageOf(clone(1, 2, 10*mib))}, 10 * mib},
		{"a third clone left behind keeps the blocks", []*usage{usageOf(clone(1, 3, 10*mib)), usageOf(clone(1, 3, 10*mib))}, 0},
		{"nil sets (sizes from simctl) are skipped", []*usage{nil, usageOf(plain)}, 10 * mib},
		{"the same clone ID on two volumes is two groups",
			[]*usage{usageOf(onDev(clone(1, 2, 10*mib), 1)), usageOf(onDev(clone(1, 2, 10*mib), 2))}, 0},
		{"a hard link whose other link stays frees nothing", []*usage{usageOf(link(9, 2, 10*mib))}, 0},
		{"both hard links removed free the blocks once", []*usage{usageOf(link(9, 2, 10*mib)), usageOf(link(9, 2, 10*mib))}, 10 * mib},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := freedTogether(c.sets...); got != c.want {
				t.Fatalf("got %d MiB, want %d MiB", got/mib, c.want/mib)
			}
		})
	}
}

func TestTotalBytesAddsKnownSizesAndSharedClones(t *testing.T) {
	a := &Item{usage: usageOf(clone(1, 2, 10*mib))}
	b := &Item{usage: usageOf(clone(1, 2, 10*mib), fileUsage{alloc: 4 * mib})}
	sim := &Item{Bytes: 3 * mib}
	if got := TotalBytes([]*Item{a, b, sim}); got != 17*mib {
		t.Fatalf("got %d MiB, want 17", got/mib)
	}
}

// TestMeasureUsageOfRealClones runs on APFS: cp -c makes a clone.
func TestMeasureUsageOfRealClones(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("APFS clones are macOS only")
	}
	dir := t.TempDir()
	a, b := filepath.Join(dir, "a"), filepath.Join(dir, "b")
	if err := os.MkdirAll(a, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(b, 0o755); err != nil {
		t.Fatal(err)
	}
	data := make([]byte, 4*mib)
	for i := range data {
		data[i] = byte(i * 7)
	}
	writeFile(t, filepath.Join(a, "big"), string(data))
	if out, err := exec.Command("cp", "-c", filepath.Join(a, "big"), filepath.Join(b, "big")).CombinedOutput(); err != nil {
		t.Skipf("no clone support here: %s", out)
	}
	ua, ub := measureUsage(t.Context(), a, ""), measureUsage(t.Context(), b, "")
	if len(ua.groups) == 0 {
		t.Fatal("cp -c made a clone but measureUsage read no clone attributes")
	}
	if alone := freedTogether(ua); alone >= mib {
		t.Fatalf("removing a alone frees %d bytes; its blocks stay in b's clone", alone)
	}
	if both := freedTogether(ua, ub); both < 4*mib || both > 5*mib {
		t.Fatalf("removing both frees %d bytes, want about 4 MiB once", both)
	}
}
