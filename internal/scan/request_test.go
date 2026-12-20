package scan

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestRequestRecords(t *testing.T) {
	home := t.TempDir()
	t.Setenv("MOBCLEAN_HOME", home)
	// Records of 0.6, which had no event, and of 1.0.
	old := `{"time":"2026-01-02T10:00:00Z","id":"aaaaaaaaaaaa","category":"Git worktrees","name":"old","path":"/p","bytes":5}
{"time":"2026-01-03T10:00:00Z","event":"removed","id":"bbbbbbbbbbbb","category":"Git worktrees","name":"new","path":"/p","bytes":5,"agent":"codex","approved":{"verdict":"REMOVE","reason_code":"pr_merged"}}
`
	if err := os.WriteFile(filepath.Join(home, "history.jsonl"), []byte(old), 0o644); err != nil {
		t.Fatal(err)
	}
	rec, err := ParseRequest(`{"event":"denied","id":"req-01234567","agent":"codex","items":[{"id":"bbbbbbbbbbbb","category":"Git worktrees","name":"new","path":"/p","bytes":5,"verdict":"REVIEW","reason_code":"no_pr"},{"id":"cccccccccccc"}]}`)
	if err != nil {
		t.Fatal(err)
	}
	if err := AppendRequest(rec, time.Date(2026, 1, 4, 10, 0, 0, 0, time.UTC)); err != nil {
		t.Fatal(err)
	}
	recs, err := ReadHistory()
	if err != nil || len(recs) != 3 {
		t.Fatalf("%+v %v", recs, err)
	}
	if r := recs[0]; r.Event != EventDenied || r.Agent != "codex" || len(r.Items) != 2 || r.Items[0].Verdict != "REVIEW" || r.Items[1].ID != "cccccccccccc" {
		t.Errorf("%+v", r)
	}
	if recs[1].Event != EventRemoved || recs[1].Approved == nil || recs[2].Event != EventRemoved || recs[2].Name != "old" || recs[2].Items != nil {
		t.Errorf("the older records changed: %+v", recs[1:])
	}
	// A request is nothing to restore or recreate, by its id or its items'.
	if _, err := FindRestorable(recs, "req-01234567"); err == nil {
		t.Error("a request can be restored")
	}
	if r, err := FindRestorable(recs, "bbbbbbbbbbbb"); err != nil || r.Event != EventRemoved {
		t.Errorf("%+v %v", r, err)
	}
}

func TestBadRequestRecords(t *testing.T) {
	const good = `{"event":"expired","id":"req-01234567","agent":"codex","items":[{"id":"aaaaaaaaaaaa"}]}`
	if _, err := ParseRequest(good); err != nil {
		t.Fatal(err)
	}
	for name, bad := range map[string]string{
		"empty":            "",
		"two":              good + good,
		"a removal":        strings.Replace(good, "expired", "removed", 1),
		"an item's id":     strings.Replace(good, "req-01234567", "aaaaaaaaaaaa", 1),
		"no agent":         strings.Replace(good, "codex", "", 1),
		"an escape":        strings.Replace(good, "codex", `\u001b[2J`, 1),
		"a stray bracket":  good + "]",
		"a request's id":   strings.Replace(good, "aaaaaaaaaaaa", "req-01234567", 1),
		"no items":         `{"event":"expired","id":"req-01234567","agent":"codex","items":[]}`,
		"an unnamed item":  strings.Replace(good, "aaaaaaaaaaaa", "", 1),
		"an unknown field": strings.Replace(good, `"agent"`, `"bytes":1,"agent"`, 1),
	} {
		if r, err := ParseRequest(bad); err == nil {
			t.Errorf("%s: %+v", name, r)
		}
	}
}
