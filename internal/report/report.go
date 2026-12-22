// Package report prints scan results as a table or as JSON.
package report

import (
	"encoding/json"
	"fmt"
	"io"
	"sort"
	"strings"

	"github.com/PierreVieira/mobclean/internal/legal"
	"github.com/PierreVieira/mobclean/internal/scan"
)

// HumanBytes formats a size the way du -h does: 1.5G, 300.0M.
func HumanBytes(b int64) string {
	const unit = 1024
	if b < unit {
		return fmt.Sprintf("%dB", b)
	}
	div, exp := int64(unit), 0
	for n := b / unit; n >= unit; n /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f%c", float64(b)/float64(div), "KMGTPE"[exp])
}

// Totals is what removing the REMOVE items frees, and the REVIEW items on top.
func Totals(items []*scan.Item) (remove, review int64) {
	var rm, all []*scan.Item
	for _, it := range items {
		switch it.Verdict {
		case scan.Remove:
			rm = append(rm, it)
			all = append(all, it)
		case scan.Review:
			if it.ByIDOnly {
				continue
			}
			all = append(all, it)
		}
	}
	remove = scan.TotalBytes(rm)
	return remove, scan.TotalBytes(all) - remove
}

// Table prints the items by category, the largest REMOVE first.
func Table(w io.Writer, items []*scan.Item, repos []string) {
	byCat := map[scan.Category][]*scan.Item{}
	for _, it := range items {
		byCat[it.Category] = append(byCat[it.Category], it)
	}
	fmt.Fprintf(w, "Repositories: %s\n", strings.Join(repos, ", "))
	for _, cat := range scan.CategoryOrder {
		list := byCat[cat]
		if len(list) == 0 {
			continue
		}
		sort.SliceStable(list, func(i, j int) bool {
			if list[i].Verdict != list[j].Verdict {
				return list[i].Verdict > list[j].Verdict
			}
			return list[i].Bytes > list[j].Bytes
		})
		if cat == scan.CatBranch {
			fmt.Fprintf(w, "\n%s (deleted only by id: mobclean clean --id ID)\n", cat)
		} else {
			fmt.Fprintf(w, "\n%s\n", cat)
		}
		for _, it := range list {
			if cat == scan.CatBranch {
				// Why: a branch has no size, and goes only by the id.
				day := ""
				if it.Details.HeadDate != nil {
					day = it.Details.HeadDate.Local().Format("2006-01-02")
				}
				fmt.Fprintf(w, "  %-6s %s  %s  %-40s %s\n", it.Verdict, it.ID, day, it.Name, it.Reason)
				continue
			}
			fmt.Fprintf(w, "  %-6s %7s  %-40s %s\n", it.Verdict, HumanBytes(it.Bytes), it.Name, it.Reason)
		}
	}
	if len(items) == 0 {
		fmt.Fprintln(w, "\nNothing to clean.")
		return
	}
	remove, review := Totals(items)
	fmt.Fprintf(w, "\nREMOVE frees %s. REVIEW holds %s more (--include-review).\n", HumanBytes(remove), HumanBytes(review))
}

// ScanRow is one item of scan --json: the item, its verdict as text.
type ScanRow struct {
	*scan.Item
	Verdict string `json:"verdict"`
}

// ScanResult is what scan --json prints.
type ScanResult struct {
	// Repos are the repositories scanned.
	Repos []string  `json:"repos"`
	Items []ScanRow `json:"items"`
	// Problems are what the scan could not read.
	Problems []scan.Problem `json:"problems"`
}

// NewScanRow is one item as scan --json prints it.
func NewScanRow(it *scan.Item) ScanRow { return ScanRow{Item: it, Verdict: it.Verdict.String()} }

// NewScanResult is the object scan --json prints, with empty lists, not nulls.
func NewScanResult(repos []string, items []*scan.Item, problems []scan.Problem) ScanResult {
	res := ScanResult{Repos: repos, Items: make([]ScanRow, 0, len(items)), Problems: problems}
	if res.Repos == nil {
		res.Repos = []string{}
	}
	if res.Problems == nil {
		res.Problems = []scan.Problem{}
	}
	for _, it := range items {
		res.Items = append(res.Items, NewScanRow(it))
	}
	return res
}

// JSON prints a ScanResult.
func JSON(w io.Writer, repos []string, items []*scan.Item, problems []scan.Problem) error {
	return WriteJSON(w, NewScanResult(repos, items, problems))
}

// RestoreResult is what restore --json prints: the worktree or branch, or why not.
type RestoreResult struct {
	*scan.Restored
	Error string `json:"error,omitempty"`
	// ErrorCode is a refusal to restore a branch as a stable code, and
	// Existing the branch that has its name.
	ErrorCode string               `json:"error_code,omitempty"`
	Existing  *scan.ExistingBranch `json:"existing,omitempty"`
}

// Copy is a deleted branch's saved commit.
type Copy struct {
	ID        string `json:"id"`
	Repo      string `json:"repo"`
	Branch    string `json:"branch"`
	Head      string `json:"head"`
	BackupRef string `json:"backup_ref"`
	// Error is why it could not be deleted.
	Error string `json:"error,omitempty"`
}

// CopiesResult is what delete-copies --json prints.
type CopiesResult struct {
	Deleted []Copy `json:"deleted"`
	Failed  []Copy `json:"failed"`
	// NotFound are the ids and refs given that name no saved copy.
	NotFound []string `json:"not_found"`
	Error    string   `json:"error,omitempty"`
}

// NewCopiesResult has empty lists, not nulls.
func NewCopiesResult() *CopiesResult {
	return &CopiesResult{Deleted: []Copy{}, Failed: []Copy{}, NotFound: []string{}}
}

// RecreateResult is what recreate --json prints: the new device, or why not.
type RecreateResult struct {
	*scan.Recreated
	Error string `json:"error,omitempty"`
}

// LegalResult is what privacy --json and terms --json print: the text, or why not.
type LegalResult struct {
	// Text is privacy or terms.
	Text     legal.Text `json:"text,omitempty"`
	Language string     `json:"language,omitempty"`
	// Source is where this copy came from: site, saved or release.
	Source string `json:"source,omitempty"`
	*legal.Document
	Error string `json:"error,omitempty"`
}

// Removed is an item clean deleted.
type Removed struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Path  string `json:"path"`
	Bytes int64  `json:"bytes"`
	// BackupRef is where a worktree's uncommitted work, or a branch's commit,
	// was saved.
	BackupRef string `json:"backup_ref,omitempty"`
	// Device is how to make a removed emulator or simulator again.
	Device *scan.DeviceConfig `json:"device,omitempty"`
}

// NotReached is an item a stopped clean did not try.
type NotReached struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Bytes int64  `json:"bytes"`
}

// Failed is an item clean tried and could not delete.
type Failed struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Error string `json:"error"`
}

// CleanResult is what clean --json prints: one object, whatever happened.
type CleanResult struct {
	Removed []Removed   `json:"removed"`
	Failed  []Failed    `json:"failed"`
	Skipped []scan.Skip `json:"skipped"`
	// Stopped is true when SIGINT or SIGTERM stopped the clean after the item
	// it was removing; NotReached are the items it did not get to.
	Stopped    bool         `json:"stopped"`
	NotReached []NotReached `json:"not_reached"`
	// Problems are what the scan before the removal could not read.
	Problems []scan.Problem `json:"problems"`
	// FreedBytes is what the removals free, clones and hard links counted once.
	FreedBytes int64 `json:"freed_bytes"`
	// Free space on the data volume before and after; 0 when unknown.
	FreeBefore int64  `json:"free_before"`
	FreeAfter  int64  `json:"free_after"`
	Error      string `json:"error,omitempty"`
}

// WriteJSON prints any value as indented JSON.
func WriteJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	return enc.Encode(v)
}

// NewCleanResult has empty lists, not nulls, so readers need no nil check.
func NewCleanResult() *CleanResult {
	return &CleanResult{Removed: []Removed{}, Failed: []Failed{}, Skipped: []scan.Skip{}, NotReached: []NotReached{}, Problems: []scan.Problem{}}
}
