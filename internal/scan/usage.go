package scan

import (
	"io/fs"
	"path/filepath"
	"syscall"
)

// fileUsage is what one file holds on the disk. On APFS a file may share its
// blocks with clones (cp -c, Finder duplicates, apps that copy their settings
// forward), and du counts those blocks once per copy.
type fileUsage struct {
	alloc int64 // blocks allocated, as du counts them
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

// usage is what removing a set of files frees.
type usage struct {
	plain  int64 // files that share nothing, and the bytes no clone holds
	groups map[uint64]*cloneGroup
}

func newUsage() *usage { return &usage{groups: map[uint64]*cloneGroup{}} }

func (u *usage) add(f fileUsage) {
	switch {
	case !f.cloneInfo || !f.mayShare:
		u.plain += f.alloc
	case f.refcnt > 1:
		g := u.groups[f.cloneID]
		if g == nil {
			g = &cloneGroup{refcnt: f.refcnt, alloc: f.alloc}
			u.groups[f.cloneID] = g
		}
		g.n++
		g.priv += f.priv
	default:
		// Why: a modified clone shares part of its blocks; only its own bytes
		// are sure to be freed.
		u.plain += f.priv
	}
}

// freedTogether is what removing every set at once frees: a group of pure
// clones frees its blocks, once, only when all of its members go.
func freedTogether(sets ...*usage) int64 {
	var total int64
	merged := map[uint64]*cloneGroup{}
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

// measureUsage walks a folder (or file) without following links.
func measureUsage(root string) *usage {
	u := newUsage()
	seen := map[uint64]bool{} // inodes, so hard links count once
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		var st syscall.Stat_t
		if syscall.Lstat(path, &st) != nil {
			return nil
		}
		ino := uint64(st.Ino)
		if st.Nlink > 1 && !d.IsDir() {
			if seen[ino] {
				return nil
			}
			seen[ino] = true
		}
		f := fileUsage{alloc: int64(st.Blocks) * 512}
		if d.Type().IsRegular() {
			readCloneInfo(path, &f)
		}
		u.add(f)
		return nil
	})
	return u
}
