package scan

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

const fullHead = "b0edce0f2a6d0c1b7f4f5d6c7a8b9c0d1e2f3a4b"

func TestParseTarget(t *testing.T) {
	merged := &Approval{Verdict: "REMOVE", ReasonCode: CodePRMerged}
	for arg, want := range map[string]Target{
		"a1":                          {ID: "a1"},
		"a1@B0EDCE0":                  {ID: "a1", Commit: "b0edce0"},
		"a1=REMOVE:pr_merged":         {ID: "a1", Approved: merged},
		"a1@b0edce0=REMOVE:pr_merged": {ID: "a1", Commit: "b0edce0", Approved: merged},
		"a1=KEEP:recreated":           {ID: "a1", Approved: &Approval{"KEEP", CodeRecreated}},
		"a1=REVIEW:api_34_unused":     {ID: "a1", Approved: &Approval{"REVIEW", "api_34_unused"}},
		"a1=LATER_ON:pr_merged":       {ID: "a1", Approved: &Approval{"LATER_ON", CodePRMerged}},
	} {
		if got, err := ParseTarget(arg); err != nil || !reflect.DeepEqual(got, want) {
			t.Errorf("%s: got %+v, %v", arg, got, err)
		}
	}
	for _, arg := range []string{"a1@", "a1@xyz", "a1@b0edce", "a1=", "a1=REMOVE", "a1=REMOVE:", "a1=:pr_merged", "a1=remove:pr_merged",
		"a1=REMOVE:pr-merged", "a1=REMOVE:PR #8 merged", "=REMOVE:pr_merged", "a1=REMOVE:pr_merged=x", "a1@=REMOVE:pr_merged", "a1=REMOVE:pr_merged@b0edce0"} {
		if got, err := ParseTarget(arg); err == nil {
			t.Errorf("%s: taken as %+v", arg, got)
		}
	}
}

func TestParseTargets(t *testing.T) {
	claude, empty, long, newline, spaced := "claude-code", "", strings.Repeat("a", 101), "a\nb", " a"
	for _, c := range []struct {
		name  string
		args  []string
		agent *string
		err   string // "" when it is fine
	}{
		{"nothing given", nil, nil, ""},
		{"plain ids, one repeated", []string{"a", "b", "a"}, nil, ""},
		{"the same approval twice", []string{"a=REMOVE:pr_merged", "a=REMOVE:pr_merged"}, nil, ""},
		{"an approval lost behind a plain id", []string{"a", "a=REMOVE:pr_merged"}, nil, "given twice"},
		{"the same commit and approval, written otherwise", []string{"a@B0EDCE0=REMOVE:pr_merged", "a@b0edce0=REMOVE:pr_merged"}, nil, ""},
		{"one approval at two commits", []string{"a@b0edce0=REMOVE:pr_merged", "a@1234567=REMOVE:pr_merged"}, nil, "given twice"},
		{"one branch at two commits, no approval", []string{"a@b0edce0", "a@1234567"}, nil, ""},
		{"two approvals of one id", []string{"a=REVIEW:pr_closed", "a=REMOVE:pr_merged"}, nil, "given twice"},
		{"an agent and what was approved", []string{"a=REMOVE:pr_merged"}, &claude, ""},
		{"an agent, with an id not said to be approved", []string{"a=REMOVE:pr_merged", "b"}, &claude, "--id b"},
		{"an agent and no id", nil, &claude, "needs --id"},
		{"an empty agent", []string{"a=REMOVE:pr_merged"}, &empty, "connection's name"},
		{"a long agent", []string{"a=REMOVE:pr_merged"}, &long, "connection's name"},
		{"an agent of two lines", []string{"a=REMOVE:pr_merged"}, &newline, "connection's name"},
		{"an agent with a space around", []string{"a=REMOVE:pr_merged"}, &spaced, "connection's name"},
	} {
		targets, err := ParseTargets(c.args, c.agent)
		if (err == nil) != (c.err == "") || (err != nil && !strings.Contains(err.Error(), c.err)) {
			t.Errorf("%s: got %v, want %q", c.name, err, c.err)
		}
		if err == nil && len(targets) != len(c.args) {
			t.Errorf("%s: got %+v", c.name, targets)
		}
	}
}

func TestSelectSkipsWhatChangedSinceItWasApproved(t *testing.T) {
	item := func(id string, v Verdict, code ReasonCode, reason string) *Item {
		it := removable(id, v)
		it.Category, it.ReasonCode, it.Reason = CatWorktree, code, reason
		return it
	}
	recreated := item("device", Keep, CodeRecreated, "you recreated it on Dec 19")
	recreated.recreated = true
	downgraded := item("downgraded", Review, CodeTaskPRMerged, "PR #8 merged (mobclean history unreadable)")
	downgraded.Downgrade = DowngradeHistoryUnreadable
	branch := item("branch", Remove, CodePRMerged, "PR #8 merged")
	branch.Category, branch.head = CatBranch, fullHead
	held := item("held", Keep, CodeCheckedOut, "checked out in /w")
	held.Category, held.head, held.Details.Worktree = CatBranch, fullHead, "/w"
	items := []*Item{
		item("merged", Remove, CodePRMerged, "PR #8 merged"),
		item("dirty", Review, CodeUncommittedChanges, "PR #8 merged, but 2 uncommitted change(s)"),
		item("closed", Review, CodePRClosed, "PR #8 closed without merging"),
		item("used", Keep, CodeInUse, "in use by node"),
		recreated, downgraded, branch, held,
	}
	for _, c := range []struct {
		name, arg string
		skip      ReasonCode // "" when it goes
		now       string     // verdict:code[:downgrade] in the skip
	}{
		{"nothing changed", "merged=REMOVE:pr_merged", "", ""},
		{"nothing changed in a REVIEW item, whatever its text counts", "dirty=REVIEW:uncommitted_changes", "", ""},
		{"no approval stated: a REVIEW item goes, as before", "dirty", "", ""},
		{"REMOVE became REVIEW", "dirty=REMOVE:pr_merged", CodeChanged, "REVIEW:uncommitted_changes"},
		{"REVIEW became REMOVE", "merged=REVIEW:pr_closed", CodeChanged, "REMOVE:pr_merged"},
		{"same verdict, another reason", "closed=REVIEW:uncommitted_changes", CodeChanged, "REVIEW:pr_closed"},
		{"same reason, lowered to REVIEW", "downgraded=REMOVE:task_pr_merged", CodeChanged, "REVIEW:task_pr_merged:history_unreadable"},
		{"became KEEP", "used=REMOVE:pr_merged", CodeChanged, "KEEP:in_use"},
		{"KEEP then and now", "used=KEEP:in_use", CodeKept, "KEEP:in_use"},
		{"a recreated device, approved as one", "device=KEEP:recreated", "", ""},
		{"recreated since the approval", "device=REMOVE:task_pr_merged", CodeChanged, "KEEP:recreated"},
		{"gone, or an unknown id", "nope=REMOVE:pr_merged", CodeNotFound, ""},
		{"a code of another version", "merged=REMOVE:not_a_code", CodeChanged, "REMOVE:pr_merged"},
		{"a code with a digit, of another version", "merged=REMOVE:api_34_unused", CodeChanged, "REMOVE:pr_merged"},
		{"a verdict of another version", "merged=ARCHIVE:pr_merged", CodeChanged, "REMOVE:pr_merged"},
		{"a verdict of another version, on a kept item", "used=ARCHIVE:in_use", CodeChanged, "KEEP:in_use"},
		{"a branch at its commit, unchanged", "branch@b0edce0=REMOVE:pr_merged", "", ""},
		{"a branch at its commit, changed", "branch@b0edce0=REVIEW:pr_closed", CodeChanged, "REMOVE:pr_merged"},
		{"a branch at another commit, unchanged", "branch@1234567=REMOVE:pr_merged", CodeNewCommit, "REMOVE:pr_merged"},
		{"a branch at another commit, changed", "branch@1234567=REVIEW:pr_closed", CodeNewCommit, "REMOVE:pr_merged"},
		{"a branch checked out since", "held@b0edce0=REMOVE:pr_merged", CodeCheckedOut, "KEEP:checked_out"},
		{"a commit on something else", "merged@b0edce0=REMOVE:pr_merged", CodeNotRemovable, "REMOVE:pr_merged"},
	} {
		t.Run(c.name, func(t *testing.T) {
			// "closed" goes too: a skip leaves the rest of the batch alone.
			ids := []string{c.arg}
			if !strings.HasPrefix(c.arg, "closed") {
				ids = append(ids, "closed")
			}
			targets, skipped := Select(items, named(t, ids...), false)
			if c.skip == "" {
				if len(skipped) != 0 || len(targets) != 2 {
					t.Fatalf("targets %v, skipped %+v", names(targets), skipped)
				}
				return
			}
			if len(skipped) != 1 || len(targets) != len(ids)-1 {
				t.Fatalf("targets %v, skipped %+v", names(targets), skipped)
			}
			s := skipped[0]
			now := strings.Trim(s.ItemVerdict+":"+string(s.ItemReasonCode)+":"+string(s.ItemDowngrade), ":")
			if s.ReasonCode != c.skip || now != c.now || (now != "") != (s.ItemReason != "") {
				t.Fatalf("got %+v, want %s with %q", s, c.skip, c.now)
			}
			if c.skip == CodeChanged && !strings.Contains(s.Reason, "now it is "+s.ItemVerdict+" ("+string(s.ItemReasonCode)+": "+s.ItemReason+")") {
				t.Errorf("the reason must name both codes, got %q", s.Reason)
			}
		})
	}
}

// A clean told nothing about approvals prints the skips it always did.
func TestSelectWithoutAnApprovalAddsNothingToASkip(t *testing.T) {
	kept := removable("kp", Keep)
	kept.ReasonCode = CodeInUse
	_, skipped := Select([]*Item{kept}, named(t, "kp"), false)
	want := []Skip{{ID: "kp", Name: "item-kp", Reason: "kept: its reason", ReasonCode: CodeKept, ItemReasonCode: CodeInUse}}
	if !reflect.DeepEqual(skipped, want) {
		t.Fatalf("got %+v, want %+v", skipped, want)
	}
}

func TestHistoryRecordsTheAgentAndWhatWasApproved(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("MOBCLEAN_HOME", dir)
	file := filepath.Join(dir, "history.jsonl")
	old := `{"time":"2026-12-01T10:00:00Z","id":"old","category":"Git worktrees","name":"old","path":"/old","bytes":1}` + "\n"
	if err := os.WriteFile(file, []byte(old), 0o644); err != nil {
		t.Fatal(err)
	}
	items := []*Item{removable("asked", Review), removable("approved", Remove), removable("plain", Remove)}
	items[0].ReasonCode, items[1].ReasonCode = CodePRClosed, CodePRMerged
	asked, _ := Select(items, named(t, "asked=REVIEW:pr_closed"), false)
	SetAgent(asked, "claude-code", nil)
	rest, _ := Select(items, named(t, "approved=REMOVE:pr_merged", "plain"), false)
	for i, it := range append(asked, rest...) {
		if err := AppendHistory(it, time.Date(2026, 12, 19, 10, i, 0, 0, time.UTC)); err != nil {
			t.Fatal(err)
		}
	}
	recs, err := ReadHistory()
	if err != nil || len(recs) != 4 {
		t.Fatalf("%v, %+v", err, recs)
	}
	for i, want := range []HistoryRecord{
		{ID: "plain"},
		{ID: "approved", Approved: &Approval{"REMOVE", CodePRMerged}},
		{ID: "asked", Agent: "claude-code", Approved: &Approval{"REVIEW", CodePRClosed}},
		{ID: "old"},
	} {
		if r := recs[i]; r.ID != want.ID || r.Event != EventRemoved || r.Agent != want.Agent || !reflect.DeepEqual(r.Approved, want.Approved) {
			t.Errorf("record %d: got %+v, want %+v", i, r, want)
		}
	}
	lines, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if last := strings.Split(string(lines), "\n")[3]; strings.Contains(last, "agent") || strings.Contains(last, "approved") {
		t.Errorf("a clean told neither writes the record it always did, got %s", last)
	}
}
