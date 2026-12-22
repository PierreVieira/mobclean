package scan

import (
	"context"
	"io/fs"
	"path/filepath"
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

// measureUsage walks a folder (or file) without following links, until ctx is
// done. spare, when not "", is a folder of root left out of the count.
func measureUsage(ctx context.Context, root, spare string) *usage {
	u := newUsage()
	skip := ""
	if spare != "" {
		skip = filepath.Join(root, spare)
	}
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return fs.SkipAll
		}
		if err != nil {
			return nil
		}
		if d.IsDir() && path == skip {
			return fs.SkipDir
		}
		var st syscall.Stat_t
		if syscall.Lstat(path, &st) != nil {
			return nil
		}
		f := fileUsage{alloc: int64(st.Blocks) * 512, dev: uint64(st.Dev), ino: uint64(st.Ino)}
		if !d.IsDir() && st.Nlink > 1 {
			f.nlink = uint32(st.Nlink)
		}
		if d.Type().IsRegular() {
			readCloneInfo(path, &f)
		}
		u.add(f)
		return nil
	})
	return u
}
