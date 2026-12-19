package scan

import (
	"encoding/json"
	"github.com/PierreVieira/mobclean/internal/gitx"
)

// PR is a pull request as gh reports it.
type PR struct {
	Number      int    `json:"number"`
	State       string `json:"state"` // OPEN, MERGED or CLOSED
	HeadRefName string `json:"headRefName"`
	HeadRefOid  string `json:"headRefOid"`
	URL         string `json:"url"`
	// IsCrossRepository: its head branch is in another fork.
	IsCrossRepository bool `json:"isCrossRepository"`
	// MergedAt is read as text, so an odd value can't make the whole list
	// unreadable: it is only shown, never decided on.
	MergedAt string `json:"mergedAt"`
}

// PRIndex finds the newest PR of a branch, or of a task slug.
type PRIndex struct {
	byBranch map[string]PR
	bySlug   map[string]PR
	// all holds every PR of a branch name, newest first.
	all map[string][]PR
	ok  bool
	// missing is true when gh is not installed; err is why gh failed otherwise.
	missing bool
	err     error
}

// loadPRs lists the repository's pull requests with gh. When gh is missing or not
// signed in, the index is empty and mobclean falls back to git ancestry, which
// misses squash merges.
func loadPRs(repo string, limit int) PRIndex {
	idx := PRIndex{byBranch: map[string]PR{}, bySlug: map[string]PR{}, all: map[string][]PR{}}
	if !gitx.HasCommand("gh") {
		idx.missing = true
		return idx
	}
	out, err := gitx.Run(repo, nil, "gh", "pr", "list", "--state", "all", "--limit", itoa(limit),
		"--json", "number,state,headRefName,headRefOid,url,mergedAt,isCrossRepository")
	if err != nil {
		idx.err = err
		return idx
	}
	var prs []PR
	if err := json.Unmarshal([]byte(out), &prs); err != nil {
		idx.err = err
		return idx
	}
	idx.ok = true
	// gh lists newest first: keep the first PR seen for each branch.
	for _, pr := range prs {
		idx.all[pr.HeadRefName] = append(idx.all[pr.HeadRefName], pr)
		if _, seen := idx.byBranch[pr.HeadRefName]; !seen {
			idx.byBranch[pr.HeadRefName] = pr
		}
		s := branchSlug(pr.HeadRefName)
		if _, seen := idx.bySlug[s]; !seen {
			idx.bySlug[s] = pr
		}
	}
	return idx
}

func (i PRIndex) forBranch(branch string) *PR {
	if pr, ok := i.byBranch[branch]; ok {
		return &pr
	}
	return nil
}

// forLocalBranch is the PR of a local branch: an open one, else the newest. A
// PR from another fork counts only when related says it holds the same work.
func (i PRIndex) forLocalBranch(branch string, related func(PR) bool) *PR {
	var newest *PR
	for _, pr := range i.all[branch] {
		if pr.IsCrossRepository && !related(pr) {
			continue
		}
		if pr.State == "OPEN" {
			return &pr
		}
		if newest == nil {
			newest = &pr
		}
	}
	return newest
}

func (i PRIndex) forSlug(s string) *PR {
	if pr, ok := i.bySlug[s]; ok {
		return &pr
	}
	return nil
}
