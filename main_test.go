package main

import (
	"reflect"
	"testing"
)

func TestSplitIDs(t *testing.T) {
	got := splitIDs([]string{"a1,b2", " c3 ", "", "d4,"})
	if want := []string{"a1", "b2", "c3", "d4"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestFlagOn(t *testing.T) {
	for args, want := range map[string]bool{"--json": true, "-json": true, "--json=true": true, "--json=1": true,
		"--json=false": false, "-json=0": false, "--json=maybe": true, "--jsonx": false, "--yes": false} {
		if got := flagOn([]string{"--id", "x", args}, "json"); got != want {
			t.Errorf("%s: got %v, want %v", args, got, want)
		}
	}
}
