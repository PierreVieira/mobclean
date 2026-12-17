package scan

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"syscall"
)

// categoryKeys are fixed, so rewording a category's heading keeps its IDs.
var categoryKeys = map[Category]string{
	CatWorktree: "worktree", CatLeftover: "leftover", CatAVD: "avd", CatSimulator: "simulator",
	CatDerivedData: "deriveddata", CatXcode: "xcode", CatToolchain: "toolchain", CatAgentData: "agentdata",
}

// itemID is stable across scans as long as the item stays where it is, so a
// scan's IDs can be passed to a later clean. The inode is part of it: a folder
// removed and made again at the same path is a new item a stale ID must not
// reach.
func itemID(c Category, path string, inode uint64) string {
	key := categoryKeys[c]
	if key == "" {
		key = string(c)
	}
	sum := sha256.Sum256([]byte(key + "\x00" + path + "\x00" + strconv.FormatUint(inode, 10)))
	return hex.EncodeToString(sum[:6])
}

func inodeOf(path string) uint64 {
	var st syscall.Stat_t
	if syscall.Lstat(path, &st) != nil {
		return 0
	}
	return uint64(st.Ino)
}

// Skip is a requested item clean leaves alone, and why.
type Skip struct {
	ID     string `json:"id"`
	Name   string `json:"name,omitempty"`
	Reason string `json:"reason"`
	// ReasonCode is Reason as a stable code: not_found, kept or not_removable.
	ReasonCode ReasonCode `json:"reason_code"`
	// ItemReasonCode is, for a kept item, the reason_code of its verdict.
	ItemReasonCode ReasonCode `json:"item_reason_code,omitempty"`
}

// Select picks what clean removes. With no IDs: the REMOVE items, and the
// REVIEW ones when includeReview. With IDs: exactly those items, REVIEW ones
// included, since naming an item is the decision; KEEP items never go.
func Select(items []*Item, ids []string, includeReview bool) (targets []*Item, skipped []Skip) {
	if len(ids) == 0 {
		for _, it := range items {
			if it.CanRemove() && (it.Verdict == Remove || (includeReview && it.Verdict == Review)) {
				targets = append(targets, it)
			}
		}
		return targets, nil
	}
	byID := map[string]*Item{}
	for _, it := range items {
		byID[it.ID] = it
	}
	picked := map[string]bool{}
	for _, id := range ids {
		it := byID[id]
		switch {
		case picked[id]:
			continue
		case it == nil:
			skipped = append(skipped, Skip{ID: id, ReasonCode: CodeNotFound, Reason: "not found: the item is gone or was made again, or the scan options (--repo, --scan-dir) differ from the scan that listed it"})
		case it.Verdict == Keep && !it.recreated:
			skipped = append(skipped, Skip{ID: id, Name: it.Name, ReasonCode: CodeKept, ItemReasonCode: it.ReasonCode, Reason: "kept: " + it.Reason})
		case !it.CanRemove():
			skipped = append(skipped, Skip{ID: id, Name: it.Name, ReasonCode: CodeNotRemovable, Reason: "mobclean cannot remove it"})
		default:
			targets = append(targets, it)
		}
		picked[id] = true
	}
	return targets, skipped
}
