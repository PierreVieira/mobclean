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

func TestAgentRequestOfAClean(t *testing.T) {
	agent := "codex"
	of := func(args ...string) []Target {
		ts, err := ParseTargets(args, nil)
		if err != nil {
			t.Fatal(err)
		}
		return ts
	}
	safe, risky := of("aaaaaaaaaaaa=REMOVE:pr_merged", "bbbbbbbbbbbb=REMOVE:pr_merged"), of("aaaaaaaaaaaa=REMOVE:pr_merged", "cccccccccccc=REVIEW:no_pr")
	const id = "req-01234567"
	if r, err := NewAgentRequest("", 0, false, &agent, safe); r != nil || err != nil {
		t.Errorf("nothing said: %+v %v", r, err)
	}
	if r, err := NewAgentRequest(id, 5, false, &agent, risky); err != nil || *r != (AgentRequest{ID: id, Asked: 5, Approved: 2}) {
		t.Errorf("%+v %v", r, err)
	}
	if r, err := NewAgentRequest(id, 0, true, &agent, safe); err != nil || *r != (AgentRequest{ID: id, WithoutAsking: true}) {
		t.Errorf("%+v %v", r, err)
	}
	for name, bad := range map[string]func() (*AgentRequest, error){
		"an item for review without asking": func() (*AgentRequest, error) { return NewAgentRequest(id, 0, true, &agent, risky) },
		"no approval without asking":        func() (*AgentRequest, error) { return NewAgentRequest(id, 0, true, &agent, of("aaaaaaaaaaaa")) },
		"both":                              func() (*AgentRequest, error) { return NewAgentRequest(id, 2, true, &agent, safe) },
		"no agent":                          func() (*AgentRequest, error) { return NewAgentRequest(id, 2, false, nil, safe) },
		"no request":                        func() (*AgentRequest, error) { return NewAgentRequest("", 2, false, &agent, safe) },
		"an item's id":                      func() (*AgentRequest, error) { return NewAgentRequest("aaaaaaaaaaaa", 2, false, &agent, safe) },
		"fewer asked than approved":         func() (*AgentRequest, error) { return NewAgentRequest(id, 1, false, &agent, safe) },
		"how many asked is missing":         func() (*AgentRequest, error) { return NewAgentRequest(id, 0, false, &agent, safe) },
		"too many":                          func() (*AgentRequest, error) { return NewAgentRequest(id, 201, false, &agent, safe) },
	} {
		if r, err := bad(); err == nil {
			t.Errorf("%s: %+v", name, r)
		}
	}
}

func TestAsker(t *testing.T) {
	if by, err := NewAsker("", ""); err != nil || by != (Asker{}) {
		t.Errorf("%+v %v", by, err)
	}
	if by, err := NewAsker("codex", "req-01234567"); err != nil || by.Agent != "codex" || *by.Request != (AgentRequest{ID: "req-01234567", Asked: 1, Approved: 1}) {
		t.Errorf("%+v %v", by, err)
	}
	for _, bad := range [][2]string{{"codex", ""}, {"", "req-01234567"}, {"codex", "aaaaaaaaaaaa"}, {"a\nb", "req-01234567"}} {
		if by, err := NewAsker(bad[0], bad[1]); err == nil {
			t.Errorf("%q: %+v", bad, by)
		}
	}
}

func TestBadRequestRecords(t *testing.T) {
	const good = `{"event":"expired","id":"req-01234567","agent":"codex","items":[{"id":"aaaaaaaaaaaa"}]}`
	if _, err := ParseRequest(good); err != nil {
		t.Fatal(err)
	}
	for name, bad := range map[string]string{
		"empty":             "",
		"two":               good + good,
		"a removal":         strings.Replace(good, "expired", "removed", 1),
		"an item's id":      strings.Replace(good, "req-01234567", "aaaaaaaaaaaa", 1),
		"no agent":          strings.Replace(good, "codex", "", 1),
		"an escape":         strings.Replace(good, "codex", `\u001b[2J`, 1),
		"a stray bracket":   good + "]",
		"a request's id":    strings.Replace(good, "aaaaaaaaaaaa", "req-01234567", 1),
		"no items":          `{"event":"expired","id":"req-01234567","agent":"codex","items":[]}`,
		"an unnamed item":   strings.Replace(good, "aaaaaaaaaaaa", "", 1),
		"an unknown action": strings.Replace(good, `"agent"`, `"action":"clean","agent"`, 1),
		"two to restore":    `{"event":"denied","action":"restore","id":"req-01234567","agent":"codex","items":[{"id":"aaaaaaaaaaaa"},{"id":"bbbbbbbbbbbb"}]}`,
		"an unknown field":  strings.Replace(good, `"agent"`, `"bytes":1,"agent"`, 1),
	} {
		if r, err := ParseRequest(bad); err == nil {
			t.Errorf("%s: %+v", name, r)
		}
	}
}
