package scan

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestDecideIdleSimulator(t *testing.T) {
	idle := 30 * 24 * time.Hour
	cases := []struct {
		name    string
		d       simDevice
		verdict Verdict
		include bool
		reason  string
	}{
		{"unused for longer than the limit needs review",
			simDevice{LastUsedAt: "2026-10-01T10:00:00Z", DataPathSize: 5 << 30}, Review, true, "not used for 77 days"},
		{"used within the limit is left out",
			simDevice{LastUsedAt: "2026-12-10T10:00:00Z", DataPathSize: 5 << 30}, Keep, false, "used recently"},
		{"never booted and nearly empty is left out",
			simDevice{DataPathSize: 17 << 20}, Keep, false, "never booted"},
		{"large with no record of use needs review",
			simDevice{DataPathSize: 2 << 30}, Review, true, "no record"},
		{"running is never listed, however old",
			simDevice{State: "Booted", LastUsedAt: "2026-01-01T10:00:00Z"}, Keep, false, "running"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v, reason, include := decideIdleSimulator(c.d, now, idle)
			if v != c.verdict || include != c.include || !strings.Contains(reason, c.reason) {
				t.Fatalf("got %s %v %q, want %s %v containing %q", v, include, reason, c.verdict, c.include, c.reason)
			}
		})
	}
}

func TestParseSimctlKeepsTheRuntime(t *testing.T) {
	sims := parseSimctl(`{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[
		{"udid":"A","name":"iPhone 17","lastUsedAt":"2026-12-16T21:48:42Z","dataPathSize":7700000000}]}}`)
	if len(sims) != 1 || sims[0].Runtime != "com.apple.CoreSimulator.SimRuntime.iOS-27-2" ||
		sims[0].LastUsedAt == "" || sims[0].DataPathSize != 7700000000 {
		t.Fatalf("got %+v", sims)
	}
}

func TestUnusedRuntimes(t *testing.T) {
	runtimes := parseRuntimes(`{
		"1": {"identifier":"1","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2","deletable":true},
		"2": {"identifier":"2","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-4","deletable":true},
		"3": {"identifier":"3","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.tvOS-26-4","deletable":false}}`)
	sims := []simDevice{{Runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2"}}
	var got []string
	for _, r := range unusedRuntimes(runtimes, sims) {
		got = append(got, r.Identifier)
	}
	if want := []string{"2"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v (used and built-in runtimes stay)", got, want)
	}
}

func TestStaleDeviceSupport(t *testing.T) {
	got := staleDeviceSupport([]string{
		"iPhone15,4 27.2.1 (24B156)", "iPhone15,4 26.4 (23E244)", "iPhone15,4 27.10 (24H1)",
		"iPhone17,1 26.4 (23E244)",
		"17.2 (21C62)", "18.0 (22A3354)",
		".DS_Store",
	})
	want := []string{"17.2 (21C62)", "iPhone15,4 26.4 (23E244)", "iPhone15,4 27.2.1 (24B156)"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestOlderApps(t *testing.T) {
	apps := []ideApp{
		{path: "/Applications/Xcode.app", version: "27.3"},
		{path: "/Applications/Xcode-26.4.app", version: "26.4"},
		{path: "/Applications/Xcode-beta.app", version: "27.4"},
	}
	var got []string
	for _, a := range olderApps(apps, "/Applications/Xcode.app") {
		got = append(got, a.path)
	}
	if want := []string{"/Applications/Xcode-26.4.app"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v (the newest and the selected one stay)", got, want)
	}
	if olderApps(apps[:1], "") != nil {
		t.Fatal("a single copy is never older")
	}
}

func TestScanArchivesListsOnlyOldOnes(t *testing.T) {
	root := t.TempDir()
	mk := func(rel string, age time.Duration) {
		p := filepath.Join(root, rel)
		if err := os.MkdirAll(p, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, now.Add(-age), now.Add(-age)); err != nil {
			t.Fatal(err)
		}
	}
	mk("2026-06-01/App 6-1-26.xcarchive", 200*24*time.Hour)
	mk("2026-12-01/App 12-1-26.xcarchive", 16*24*time.Hour)
	items := scanArchives(root, now)
	if len(items) != 1 || items[0].Verdict != Review || !strings.Contains(items[0].Name, "6-1-26") {
		t.Fatalf("got %+v", items)
	}
	if !strings.Contains(items[0].Reason, "dSYM") {
		t.Fatalf("the reason must warn about the dSYMs: %q", items[0].Reason)
	}
}
