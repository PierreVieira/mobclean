package scan

import (
	"crypto/sha256"
	"encoding/hex"
)

// itemID is stable across scans as long as the item stays where it is, so a
// scan's IDs can be passed to a later clean.
func itemID(c Category, path string) string {
	sum := sha256.Sum256([]byte(string(c) + "\x00" + path))
	return hex.EncodeToString(sum[:6])
}

// Skip is a requested item clean leaves alone, and why.
type Skip struct {
	ID     string `json:"id"`
	Name   string `json:"name,omitempty"`
	Reason string `json:"reason"`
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
			skipped = append(skipped, Skip{ID: id, Reason: "not found: the item is gone, or the scan options differ from the scan that listed it"})
		case it.Verdict == Keep:
			skipped = append(skipped, Skip{ID: id, Name: it.Name, Reason: "kept: " + it.Reason})
		case !it.CanRemove():
			skipped = append(skipped, Skip{ID: id, Name: it.Name, Reason: "mobclean cannot remove it"})
		default:
			targets = append(targets, it)
		}
		picked[id] = true
	}
	return targets, skipped
}
