package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

func TestE2ECleanSkipsWhatChangedSinceTheApproval(t *testing.T) {
	if testing.Short() {
		t.Skip("builds and runs the command")
	}
	e := newE2E(t)
	flags := []string{"--no-fetch", "--min-idle", "0s"}
	// approved is each item's --id value, as a program builds it from a scan.
	approved := func() map[string]string {
		var res struct{ Items []scanned }
		e.run(0, &res, append([]string{"scan", "--json"}, flags...)...)
		ids := map[string]string{}
		for _, it := range res.Items {
			id := it.ID
			if it.Details.Head != "" {
				id += "@" + it.Details.Head
			}
			ids[it.Name] = id + "=" + it.Verdict + ":" + string(it.ReasonCode)
		}
		return ids
	}
	clean := func(code int, args ...string) report.CleanResult {
		var res report.CleanResult
		e.run(code, &res, append(append([]string{"clean", "--yes", "--json"}, flags...), args...)...)
		return res
	}
	dir := filepath.Join(e.repo, ".claude", "worktrees")
	for _, name := range []string{"same", "changes"} {
		e.git("worktree", "add", "-q", "-b", "wt-"+name, filepath.Join(dir, name), "main")
	}
	e.git("branch", "done", "main")
	ids := approved()
	if !strings.HasSuffix(ids["changes"], "=REMOVE:no_commits_idle") || !strings.HasSuffix(ids["done"], "=REMOVE:no_commits_idle") {
		t.Fatalf("got %v", ids)
	}

	// Work appears after the approval.
	if err := os.WriteFile(filepath.Join(dir, "changes", "work.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	res := clean(1, "--agent", "claude-code", "--request", "req-01234567", "--asked", "5", "--id", ids["same"], "--id", ids["changes"], "--id", ids["done"], "--id", "000000000000=REMOVE:pr_merged")
	if len(res.Removed) != 2 || res.Removed[0].Name != "same" || res.Removed[1].Name != "done" || len(res.Skipped) != 2 {
		t.Fatalf("got %+v", res)
	}
	if s := res.Skipped[0]; s.Name != "changes" || s.ReasonCode != scan.CodeChanged || s.ItemVerdict != "REVIEW" ||
		s.ItemReasonCode != scan.CodeUncommittedChanges || s.ItemReason == "" {
		t.Fatalf("got %+v", s)
	}
	if s := res.Skipped[1]; s.ReasonCode != scan.CodeNotFound {
		t.Fatalf("got %+v", s)
	}
	if _, err := os.Stat(filepath.Join(dir, "changes", "work.txt")); err != nil {
		t.Fatal("the changed worktree must stay:", err)
	}
	var recs []scan.HistoryRecord
	e.run(0, &recs, "history", "--json")
	if len(recs) != 2 {
		t.Fatalf("got %+v", recs)
	}
	for _, r := range recs {
		if r.Agent != "claude-code" || r.Approved == nil || *r.Approved != (scan.Approval{Verdict: "REMOVE", ReasonCode: scan.CodeNoCommitsIdle}) {
			t.Errorf("got %+v", r)
		}
		if r.Request == nil || *r.Request != (scan.AgentRequest{ID: "req-01234567", Asked: 5, Approved: 4}) {
			t.Errorf("got %+v", r.Request)
		}
	}
	if out := e.run(0, nil, "history"); strings.Count(out, "asked by claude-code; you approved 4 of 5") != 2 {
		t.Errorf("got %s", out)
	}

	// Usage errors remove nothing.
	id, _, _ := strings.Cut(ids["changes"], "=")
	now := approved()["changes"]
	for _, args := range [][]string{{"--agent", "claude-code", "--request", "req-01234567", "--without-asking", "--id", now},
		{"--request", "req-01234567", "--asked", "1", "--id", now}, {"--agent", "claude-code", "--asked", "1", "--id", now},
		{"--agent", "claude-code"}, {"--agent", "claude-code", "--id", id}, {"--agent=", "--id", now}, {"--id", id + "=REMOVE"}} {
		if res := clean(2, args...); res.Error == "" || len(res.Removed) != 0 {
			t.Errorf("%v: got %+v", args, res)
		}
	}
	// Another command says the real cause first, whatever the values are.
	for want, args := range map[string][]string{
		"--agent only goes with clean": {"scan", "--agent", "", "--id", "a=REMOVE:pr_merged"},
		"--id only goes with clean":    {"scan", "--id", "a=nonsense"},
		"only go with clean":           {"scan", "--without-asking"},
	} {
		if out := e.run(2, nil, args...); !strings.Contains(out, want) {
			t.Errorf("%v: got %s", args, out)
		}
	}

	// Approved as it is now, or with no approval stated as before, it goes.
	if res := clean(0, "--id", id); len(res.Removed) != 1 || res.Removed[0].BackupRef == "" {
		t.Fatalf("got %+v", res)
	}
	recs = nil
	e.run(0, &recs, "history", "--json")
	if recs[0].Agent != "" || recs[0].Approved != nil || recs[0].Request != nil {
		t.Errorf("got %+v", recs[0])
	}

	// What is safe can go without asking, and the history says so.
	e.git("branch", "later", "main")
	clean(0, "--agent", "claude-code", "--request", "req-01234568", "--without-asking", "--id", approved()["later"])
	recs = nil
	e.run(0, &recs, "history", "--json")
	if r := recs[0].Request; r == nil || !r.WithoutAsking || r.Asked != 0 {
		t.Errorf("got %+v", recs[0])
	}
	if out := e.run(0, nil, "history"); !strings.Contains(out, "asked by claude-code, removed without asking") {
		t.Errorf("got %s", out)
	}
}
