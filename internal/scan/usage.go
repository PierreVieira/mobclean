package scan

import (
	"context"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"syscall"
)

// fileUsage is what one file holds on the disk. On APFS a file may share its
// blocks with clones (cp -c, Finder duplicates, apps that copy their settings
// forward), and du counts those blocks once per copy.
type fileUsage struct {
	alloc int64 // blocks allocated, as du counts them
	dev   uint64
	// ino and nlink group hard links: their blocks go with the last link.
	ino   uint64
	nlink uint32
	// Set when the clone attributes could be read (APFS on macOS).
	cloneInfo bool
	priv      int64  // bytes freed by deleting this file alone
	cloneID   uint64 // the same for pure clones of one another
	refcnt    uint32 // how many files share this clone ID
	mayShare  bool   // the file may share blocks with another one
}

type cloneGroup struct {
	refcnt uint32
	alloc  int64 // of one member: what the group frees when all its members go
	priv   int64 // summed: what the members found free on their own
	n      uint32
}

// groupKey names files whose blocks go only when all of them go: pure
// clones (one clone ID) or hard links (one inode). IDs are per volume.
type groupKey struct {
	dev, id uint64
	link    bool
}

// usage is what removing a set of files frees.
type usage struct {
	plain  int64 // files that share nothing, and the bytes no clone holds
	groups map[groupKey]*cloneGroup
	own    int64 // what the files are sure to free, each alone: what a walk counted so far
}

func newUsage() *usage { return &usage{groups: map[groupKey]*cloneGroup{}} }

func (u *usage) join(k groupKey, refcnt uint32, alloc, priv int64) {
	g := u.groups[k]
	if g == nil {
		g = &cloneGroup{refcnt: refcnt, alloc: alloc}
		u.groups[k] = g
	}
	g.n++
	g.priv += priv
}

// add counts a file once per path: the walk calls it for each hard link.
func (u *usage) add(f fileUsage) {
	u.own += f.own()
	switch {
	case f.nlink > 1:
		u.join(groupKey{dev: f.dev, id: f.ino, link: true}, f.nlink, f.alloc, 0)
	case !f.cloneInfo || !f.mayShare:
		u.plain += f.alloc
	case f.refcnt > 1:
		u.join(groupKey{dev: f.dev, id: f.cloneID}, f.refcnt, f.alloc, f.priv)
	default:
		// Why: a modified clone shares part of its blocks with files APFS does
		// not name; only its own bytes are sure to be freed, so a source and its
		// modified copy removed together count low.
		u.plain += f.priv
	}
}

// freedTogether is what removing every set at once frees: a group of pure
// clones frees its blocks, once, only when all of its members go.
func freedTogether(sets ...*usage) int64 {
	var total int64
	merged := map[groupKey]*cloneGroup{}
	for _, u := range sets {
		if u == nil {
			continue
		}
		total += u.plain
		for id, g := range u.groups {
			m := merged[id]
			if m == nil {
				m = &cloneGroup{refcnt: g.refcnt, alloc: g.alloc}
				merged[id] = m
			}
			m.n += g.n
			m.priv += g.priv
		}
	}
	for _, g := range merged {
		if g.n >= g.refcnt {
			total += g.alloc
		} else {
			total += g.priv
		}
	}
	return total
}

// own is what removing the file alone is sure to free: nothing of a hard link,
// and of a clone only the bytes no other file holds.
func (f fileUsage) own() int64 {
	switch {
	case f.nlink > 1:
		return 0
	case !f.cloneInfo || !f.mayShare:
		return f.alloc
	}
	return f.priv
}

// walkSlots bounds the folders read at once beyond one per item, over every
// item being measured: a folder not read lately costs a disk read, and an SSD
// answers several at once.
var walkSlots = make(chan struct{}, 16)

// walker measures one item, several of its folders at once.
type walker struct {
	ctx  context.Context
	skip string
	// counted, when not nil, grows by own() of each file as it is read.
	counted *atomic.Int64
	wg      sync.WaitGroup
	mu      sync.Mutex
	u       *usage
}

// measureUsage walks a folder (or file) without following links, until ctx is
// done. spare, when not "", is a folder of root left out of the count. counted,
// when not nil, grows as files are read, by what each is sure to free.
func measureUsage(ctx context.Context, root, spare string, counted *atomic.Int64) *usage {
	w := &walker{ctx: ctx, counted: counted, u: newUsage()}
	if spare != "" {
		w.skip = filepath.Join(root, spare)
	}
	if ctx.Err() != nil {
		return w.u
	}
	f, isDir, ok := readUsage(root)
	if !ok {
		return w.u
	}
	w.add([]fileUsage{f})
	if isDir {
		w.dir(root)
		w.wg.Wait()
	}
	return w.u
}

// readUsage reads what one file or folder holds, and whether it is a folder.
func readUsage(path string) (f fileUsage, isDir, ok bool) {
	var st syscall.Stat_t
	if syscall.Lstat(path, &st) != nil {
		return fileUsage{}, false, false
	}
	f = fileUsage{alloc: int64(st.Blocks) * 512, dev: uint64(st.Dev), ino: uint64(st.Ino)}
	kind := st.Mode & syscall.S_IFMT
	isDir = kind == syscall.S_IFDIR
	if !isDir && st.Nlink > 1 {
		f.nlink = uint32(st.Nlink)
	}
	if kind == syscall.S_IFREG {
		readCloneInfo(path, &f)
	}
	return f, isDir, true
}

func (w *walker) add(files []fileUsage) {
	w.mu.Lock()
	before := w.u.own
	for _, f := range files {
		w.u.add(f)
	}
	own := w.u.own - before
	w.mu.Unlock()
	if w.counted != nil {
		w.counted.Add(own)
	}
}

// walkBatch is how many files of one folder are read before they are counted:
// a folder of half a million files says how far it is as it goes.
const walkBatch = 1024

// dir counts what is in a folder. A folder that can't be read whole counts
// for what could be read of it.
func (w *walker) dir(path string) {
	entries := readDir(path)
	files := make([]fileUsage, 0, min(len(entries), walkBatch))
	var sub []string
	for _, d := range entries {
		if w.ctx.Err() != nil {
			return
		}
		p := filepath.Join(path, d.Name())
		if d.IsDir() && p == w.skip {
			continue
		}
		if f, _, ok := readUsage(p); ok {
			files = append(files, f)
		}
		if d.IsDir() {
			sub = append(sub, p)
		}
		if len(files) == walkBatch {
			w.add(files)
			files = files[:0]
		}
	}
	w.add(files)
	for _, p := range sub {
		select {
		case walkSlots <- struct{}{}:
			w.wg.Add(1)
			go func() {
				defer w.wg.Done()
				defer func() { <-walkSlots }()
				w.dir(p)
			}()
		default:
			// Why: no slot is free, so this goroutine goes on with it itself.
			w.dir(p)
		}
	}
}

// readDir lists a folder, in the order the disk gives: os.ReadDir would sort
// the names, and the count needs no order. What could be read is returned.
func readDir(path string) []os.DirEntry {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	entries, _ := f.ReadDir(-1)
	return entries
}
