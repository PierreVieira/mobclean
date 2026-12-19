package scan

import (
	"reflect"
	"strings"
	"testing"
)

func removable(id string, v Verdict) *Item {
	return &Item{ID: id, Name: "item-" + id, Verdict: v, Reason: "its reason", remove: func() error { return nil }}
}

// named parses --id values as clean does.
func named(t *testing.T, ids ...string) []Target {
	t.Helper()
	targets, err := ParseTargets(ids, nil)
	if err != nil {
		t.Fatal(err)
	}
	return targets
}

func names(items []*Item) []string {
	var out []string
	for _, it := range items {
		out = append(out, it.ID)
	}
	return out
}

func TestItemIDIsStableAndDistinct(t *testing.T) {
	a := itemID(CatDerivedData, "/x/App-abc", 7)
	if a != itemID(CatDerivedData, "/x/App-abc", 7) || len(a) != 12 {
		t.Fatalf("unstable or wrong length: %q", a)
	}
	if a == itemID(CatDerivedData, "/x/App-abd", 7) || a == itemID(CatToolchain, "/x/App-abc", 7) {
		t.Fatal("a different path or category must give a different id")
	}
	if a == itemID(CatDerivedData, "/x/App-abc", 8) {
		t.Fatal("a folder made again at the same path (a new inode) must get a new id")
	}
}

func TestSelect(t *testing.T) {
	items := []*Item{
		removable("rm", Remove),
		removable("rv", Review),
		removable("kp", Keep),
		{ID: "ro", Name: "report-only", Verdict: Remove}, // no remove func
	}
	cases := []struct {
		name          string
		ids           []string
		includeReview bool
		targets       []string
		skipped       []string // "id: reason_code: reason prefix"
	}{
		{"no ids: the REMOVE items", nil, false, []string{"rm"}, nil},
		{"no ids with --include-review: REVIEW too", nil, true, []string{"rm", "rv"}, nil},
		{"an id picks a REVIEW item without --include-review", []string{"rv"}, false, []string{"rv"}, nil},
		{"ids keep their order and repeats count once", []string{"rv", "rm", "rv"}, false, []string{"rv", "rm"}, nil},
		{"a KEEP item is never removed, even by id", []string{"kp"}, false, nil, []string{"kp: kept: kept: its reason"}},
		{"an unknown id is reported", []string{"nope"}, false, nil, []string{"nope: not_found: not found"}},
		{"an item mobclean cannot delete is reported", []string{"ro", "rm"}, false, []string{"rm"}, []string{"ro: not_removable: mobclean cannot"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			targets, skipped := Select(items, named(t, c.ids...), c.includeReview)
			if got := names(targets); !reflect.DeepEqual(got, c.targets) {
				t.Fatalf("targets %v, want %v", got, c.targets)
			}
			if len(skipped) != len(c.skipped) {
				t.Fatalf("skipped %+v, want %v", skipped, c.skipped)
			}
			for i, s := range skipped {
				if got := s.ID + ": " + string(s.ReasonCode) + ": " + s.Reason; !strings.HasPrefix(got, c.skipped[i]) {
					t.Errorf("skipped %q, want prefix %q", got, c.skipped[i])
				}
			}
		})
	}
}

func TestSortByCategoryKeepsFoundOrder(t *testing.T) {
	items := []*Item{
		{ID: "wt-a", Category: CatWorktree}, {ID: "left-a", Category: CatLeftover},
		{ID: "wt-b", Category: CatWorktree}, {ID: "left-b", Category: CatLeftover}, {ID: "avd", Category: CatAVD},
	}
	sortByCategory(items)
	if got, want := names(items), []string{"wt-a", "wt-b", "left-a", "left-b", "avd"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}
