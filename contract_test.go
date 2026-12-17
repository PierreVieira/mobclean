package main

import (
	"bytes"
	"encoding/json"
	"os"
	"regexp"
	"sort"
	"testing"
	"time"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

// jsonKeys collects every object key of a JSON value, nested ones too.
func jsonKeys(t *testing.T, v any) []string {
	t.Helper()
	data, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var generic any
	if err := json.Unmarshal(data, &generic); err != nil {
		t.Fatal(err)
	}
	seen := map[string]bool{}
	var walk func(any)
	walk = func(x any) {
		switch x := x.(type) {
		case map[string]any:
			for k, v := range x {
				seen[k] = true
				walk(v)
			}
		case []any:
			for _, v := range x {
				walk(v)
			}
		}
	}
	walk(generic)
	var keys []string
	for k := range seen {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// TestJSONContractDocumented fails when a JSON output gains a field that
// docs/cli-json.md does not describe: the Mac app codes against that file.
func TestJSONContractDocumented(t *testing.T) {
	doc, err := os.ReadFile("docs/cli-json.md")
	if err != nil {
		t.Fatal(err)
	}
	dev := &scan.DeviceConfig{Kind: "k", DeviceType: "t", Runtime: "r", Recreate: "c", Manual: "m", Note: "n"}
	item := &scan.Item{ID: "i", Category: scan.CatWorktree, Name: "n", Path: "p", Bytes: 1, Reason: "r", BackupRef: "b"}
	res := report.NewCleanResult()
	res.Removed = append(res.Removed, report.Removed{ID: "i", Name: "n", Path: "p", Bytes: 1, BackupRef: "b", Device: dev})
	res.Failed = append(res.Failed, report.Failed{ID: "i", Name: "n", Error: "e"})
	res.Skipped = append(res.Skipped, scan.Skip{ID: "i", Name: "n", Reason: "r"})
	res.Error = "e"
	rec := scan.HistoryRecord{Time: time.Now(), Event: "e", ID: "i", Category: scan.CatAVD, Name: "n", Path: "p", Bytes: 1, BackupRef: "b", Device: dev}
	type recreateResult struct {
		*scan.Recreated
		Error string `json:"error,omitempty"`
	}
	var scanOut bytes.Buffer
	if err := report.JSON(&scanOut, []*scan.Item{item}); err != nil {
		t.Fatal(err)
	}
	var scanRows any
	if err := json.Unmarshal(scanOut.Bytes(), &scanRows); err != nil {
		t.Fatal(err)
	}
	rows := []any{scanRows, res, rec, recreateResult{Recreated: &scan.Recreated{Name: "n", Kind: "k", ID: "i", Path: "p"}, Error: "e"}}
	for _, v := range rows {
		for _, k := range jsonKeys(t, v) {
			if !regexp.MustCompile("`" + regexp.QuoteMeta(k) + "`").Match(doc) {
				t.Errorf("field %q is printed but not documented in docs/cli-json.md", k)
			}
		}
	}
}
