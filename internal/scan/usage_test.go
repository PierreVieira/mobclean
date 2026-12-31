package scan

import (
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"testing"
	"time"

	"github.com/PierreVieira/mobclean/internal/progress"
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
	ua, ub := measureUsage(t.Context(), a, "", nil), measureUsage(t.Context(), b, "", nil)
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

// tree makes folders within folders under dir, each with files of 5000 bytes,
// and returns how many files it wrote.
func tree(t *testing.T, dir string, folders, filesEach int) int {
	t.Helper()
	data := string(make([]byte, 5000))
	at := dir
	for i := range folders {
		// Why: every third folder goes deeper, the others sit side by side.
		if i%3 == 0 {
			at = filepath.Join(at, fmt.Sprintf("deep%d", i))
		}
		sub := filepath.Join(at, fmt.Sprintf("d%d", i))
		if err := os.MkdirAll(sub, 0o755); err != nil {
			t.Fatal(err)
		}
		for j := range filesEach {
			writeFile(t, filepath.Join(sub, fmt.Sprintf("f%d", j)), data)
		}
	}
	return folders * filesEach
}

// TestMeasureUsageReadsEveryFolder: folders are read several at once, and the
// count is the one of a walk that reads them one by one.
func TestMeasureUsageReadsEveryFolder(t *testing.T) {
	dir := t.TempDir()
	tree(t, dir, 60, 20)
	if err := os.Link(filepath.Join(dir, "deep0", "d0", "f0"), filepath.Join(dir, "deep0", "d1", "linked")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(dir, filepath.Join(dir, "deep0", "loop")); err != nil {
		t.Fatal(err)
	}
	want := newUsage()
	_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if f, isDir, ok := readUsage(path); err == nil && ok {
			if isDir != d.IsDir() {
				t.Fatalf("%s: read as a folder: %v", path, isDir)
			}
			want.add(f)
		}
		return nil
	})
	var counted atomic.Int64
	got := measureUsage(t.Context(), dir, "", &counted)
	if freedTogether(got) != freedTogether(want) || freedTogether(got) < 60*20*5000 {
		t.Fatalf("got %d bytes, a walk one by one counts %d", freedTogether(got), freedTogether(want))
	}
	if got.plain != want.plain || len(got.groups) != len(want.groups) {
		t.Fatalf("got %d plain bytes and %d groups, want %d and %d", got.plain, len(got.groups), want.plain, len(want.groups))
	}
	if counted.Load() != got.own || got.own != want.own {
		t.Fatalf("counted %d as it went, the files hold %d (%d one by one)", counted.Load(), got.own, want.own)
	}

	spared := measureUsage(t.Context(), dir, "deep0", nil)
	if n := freedTogether(spared); n >= 5000 {
		t.Fatalf("with its only folder spared it holds %d bytes", n)
	}
	if n := freedTogether(measureUsage(t.Context(), filepath.Join(dir, "deep0", "d2", "f3"), "", nil)); n < 5000 {
		t.Fatalf("a file alone holds %d bytes", n)
	}
	if n := freedTogether(measureUsage(t.Context(), filepath.Join(dir, "gone"), "", nil)); n != 0 {
		t.Fatalf("a path that is gone holds %d bytes", n)
	}
}

// TestMeasureSaysWhatItCounted: while a big item is read no item is done, so
// measuring events say how much was counted so far.
func TestMeasureSaysWhatItCounted(t *testing.T) {
	dir := t.TempDir()
	big, small := filepath.Join(dir, "big"), filepath.Join(dir, "small")
	tree(t, big, 40, 100)
	tree(t, small, 1, 1)
	items := []*Item{{ID: "big", Path: big, Verdict: Remove}, {ID: "small", Path: small, Verdict: Remove},
		{ID: "sim", Bytes: 7}, {ID: "branch", Category: CatBranch, Path: dir}}
	var events []progress.Event
	measure(t.Context(), items, progress.NewFunc(func(e progress.Event) { events = append(events, e) }), 20*time.Microsecond)

	if len(events) < 4 || events[0].Event != progress.PhaseStart || events[len(events)-1].Event != progress.PhaseEnd {
		t.Fatalf("got %d events, want the phase's start, its items and its end", len(events))
	}
	// The simulator's size is known: it is not measured, and the start says what it holds.
	if s := events[0]; s.Total == nil || *s.Total != 2 || s.KnownBytes == nil || *s.KnownBytes != 7 {
		t.Fatalf("the phase starts with %+v, want 2 items to measure and 7 bytes known", s)
	}
	measuring, done, counted := 0, 0, int64(0)
	for _, e := range events[1 : len(events)-1] {
		if e.Phase != PhaseMeasure || e.Done == nil || e.Total == nil || *e.Total != 2 || e.CountedBytes == nil {
			t.Fatalf("%s lacks its phase, done, total of 2 or counted_bytes: %+v", e.Event, e)
		}
		if *e.Done < done || *e.CountedBytes < counted {
			t.Fatalf("%s goes back: done %d after %d, counted %d after %d", e.Event, *e.Done, done, *e.CountedBytes, counted)
		}
		switch e.Event {
		case progress.Measuring:
			measuring++
			if e.ID != "" || e.Bytes != nil {
				t.Fatalf("a measuring event names an item: %+v", e)
			}
			if *e.CountedBytes == counted {
				t.Fatalf("a measuring event says nothing new: %d bytes counted, as the event before", counted)
			}
		case progress.Measured:
		default:
			t.Fatalf("unexpected %s in the measure phase", e.Event)
		}
		done, counted = *e.Done, *e.CountedBytes
	}
	if measuring == 0 {
		t.Fatal("no measuring event while 4000 files were read")
	}
	if want := items[0].Bytes + items[1].Bytes; done != 2 || counted != want || want < 4001*5000 {
		t.Fatalf("ended at %d of 2 and %d bytes counted, the items hold %d", done, counted, want)
	}

	// Without a reporter nothing is said, and the sizes are the same.
	again := []*Item{{ID: "big", Path: big, Verdict: Remove}}
	Measure(again, nil)
	if again[0].Bytes != items[0].Bytes {
		t.Fatalf("measured %d bytes without a reporter, %d with one", again[0].Bytes, items[0].Bytes)
	}
}

// TestMeasureUsageCountsAFlatFolderAsItGoes: a folder of very many files is
// counted in batches, not once all of it was read.
func TestMeasureUsageCountsAFlatFolderAsItGoes(t *testing.T) {
	dir := t.TempDir()
	n := 2*walkBatch + 10
	for i := range n {
		writeFile(t, filepath.Join(dir, fmt.Sprintf("f%d", i)), "x")
	}
	w := &walker{ctx: t.Context(), u: newUsage()}
	seen := 0
	for _, d := range readDir(dir) {
		if d.IsDir() {
			t.Fatalf("%s is no file", d.Name())
		}
		seen++
	}
	if seen != n {
		t.Fatalf("listed %d files, wrote %d", seen, n)
	}
	var counted atomic.Int64
	w.counted = &counted
	w.dir(dir)
	w.wg.Wait()
	if int(counted.Load()) != int(w.u.own) || w.u.own == 0 {
		t.Fatalf("counted %d, the files hold %d", counted.Load(), w.u.own)
	}
	if got := freedTogether(measureUsage(t.Context(), dir, "", nil)); got < w.u.own {
		t.Fatalf("the folder holds %d bytes, its files alone %d", got, w.u.own)
	}
	if readDir(filepath.Join(dir, "gone")) != nil {
		t.Fatal("a folder that is gone lists entries")
	}
}
