package scan

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// categoryKeys are fixed, so rewording a category's heading keeps its IDs.
var categoryKeys = map[Category]string{
	CatWorktree: "worktree", CatLeftover: "leftover", CatBranch: "branch", CatAVD: "avd", CatSimulator: "simulator",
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
	// ReasonCode is Reason as a stable code: not_found, kept,
	// not_removable, changed, new_commit or checked_out.
	ReasonCode ReasonCode `json:"reason_code"`
	// ItemReasonCode is the reason_code of the item's verdict: for a kept
	// item, and for any the caller stated an approval of.
	ItemReasonCode ReasonCode `json:"item_reason_code,omitempty"`
	// ItemVerdict, ItemReason and ItemDowngrade are the rest of the item's
	// decision now, when the caller stated an approval.
	ItemVerdict   string     `json:"item_verdict,omitempty"`
	ItemReason    string     `json:"item_reason,omitempty"`
	ItemDowngrade ReasonCode `json:"item_downgrade,omitempty"`
	// Worktree is, for checked_out, the worktree that has the branch.
	Worktree string `json:"worktree,omitempty"`
	// Head is, for new_commit, the commit the branch is at now.
	Head string `json:"head,omitempty"`
	// HeadDate is when that commit was made.
	HeadDate *time.Time `json:"head_date,omitempty"`
}

// Select picks what clean removes. With no IDs: the REMOVE items, and the
// REVIEW ones when includeReview. With IDs: exactly those items, REVIEW ones
// included, since naming an item is the decision; KEEP items never go.
// Branches go only by id. ID@COMMIT names a branch as it was when the caller
// saw it: at another commit, it is skipped. ID=VERDICT:REASON_CODE states the
// decision that was approved: an item decided otherwise by now is skipped.
func Select(items []*Item, ids []string, includeReview bool) (targets []*Item, skipped []Skip) {
	if len(ids) == 0 {
		for _, it := range items {
			if it.Category != CatBranch && it.CanRemove() && (it.Verdict == Remove || (includeReview && it.Verdict == Review)) {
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
	for _, arg := range ids {
		// A malformed value is a usage error, refused by CheckTargets before this.
		t, err := ParseTarget(arg)
		id, commit := t.ID, t.Commit
		it := byID[id]
		before := len(skipped)
		switch {
		case picked[id]:
			continue
		case err != nil:
			skipped = append(skipped, Skip{ID: id, ReasonCode: CodeNotFound, Reason: err.Error()})
		case it == nil:
			skipped = append(skipped, Skip{ID: id, ReasonCode: CodeNotFound, Reason: "not found: the item is gone or was made again, or the scan options (--repo, --scan-dir) differ from the scan that listed it"})
		case commit != "" && it.Category != CatBranch:
			skipped = append(skipped, Skip{ID: id, Name: it.Name, ReasonCode: CodeNotRemovable, Reason: "only a branch can be named with its commit (ID@COMMIT)"})
		case it.ReasonCode == CodeCheckedOut:
			s := checkedOutSkip(it.Details.Worktree)
			s.ID, s.Name = id, it.Name
			skipped = append(skipped, s)
		case commit != "" && !strings.HasPrefix(it.head, commit):
			s := newCommitSkip(it.head, it.Details.HeadDate)
			s.ID, s.Name = id, it.Name
			skipped = append(skipped, s)
		case t.Approved.changed(it):
			skipped = append(skipped, Skip{ID: id, Name: it.Name, ReasonCode: CodeChanged, Reason: fmt.Sprintf(
				"changed since it was approved: it was %s (%s), now it is %s (%s)", t.Approved.Verdict, t.Approved.ReasonCode, it.Verdict, it.Reason)})
		case it.Verdict == Keep && !it.recreated:
			skipped = append(skipped, Skip{ID: id, Name: it.Name, ReasonCode: CodeKept, ItemReasonCode: it.ReasonCode, Reason: "kept: " + it.Reason})
		case !it.CanRemove():
			skipped = append(skipped, Skip{ID: id, Name: it.Name, ReasonCode: CodeNotRemovable, Reason: "mobclean cannot remove it"})
		default:
			it.approved = t.Approved
			targets = append(targets, it)
		}
		if it != nil && t.Approved != nil && len(skipped) > before {
			s := &skipped[before]
			s.ItemVerdict, s.ItemReason, s.ItemReasonCode, s.ItemDowngrade = it.Verdict.String(), it.Reason, it.ReasonCode, it.Downgrade
		}
		picked[id] = true
	}
	return targets, skipped
}
