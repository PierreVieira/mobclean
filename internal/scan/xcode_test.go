package scan

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

func TestDecideIdleSimulator(t *testing.T) {
	idle := 30 * 24 * time.Hour
	cases := []struct {
		name    string
		d       simDevice
		verdict Verdict
		include bool
		reason  string
		code    ReasonCode
	}{
		{"unused for longer than the limit needs review",
			simDevice{LastUsedAt: "2026-10-01T10:00:00Z", DataPathSize: 5 << 30}, Review, true, "not used for 77 days", CodeIdleSimulator},
		{"used within the limit is left out",
			simDevice{LastUsedAt: "2026-12-10T10:00:00Z", DataPathSize: 5 << 30}, Keep, false, "used recently", CodeUsedRecently},
		{"never booted and nearly empty is left out",
			simDevice{DataPathSize: 17 << 20}, Keep, false, "never booted", CodeNeverBooted},
		{"large with no record of use needs review",
			simDevice{DataPathSize: 2 << 30}, Review, true, "no record", CodeIdleNoRecord},
		{"running is never listed, however old",
			simDevice{State: "Booted", LastUsedAt: "2026-01-01T10:00:00Z"}, Keep, false, "running", CodeDeviceRunning},
		{"an Xcode that reports no usage data is not guessed at",
			simDevice{}, Keep, false, "does not report", CodeNoUsageInfo},
		{"an unreadable date is not called recent use",
			simDevice{LastUsedAt: "yesterday", DataPathSize: 5 << 30}, Keep, false, "unreadable", CodeLastUseUnreadable},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v, code, reason, include := decideIdleSimulator(c.d, now, idle)
			checkCodeVerdict(t, v, code)
			if v != c.verdict || code != c.code || include != c.include || !strings.Contains(reason, c.reason) {
				t.Fatalf("got %s %s %v %q, want %s %s %v containing %q", v, code, include, reason, c.verdict, c.code, c.include, c.reason)
			}
		})
	}
}

func TestIdleCheckCanBeTurnedOff(t *testing.T) {
	old := simDevice{LastUsedAt: "2025-01-01T10:00:00Z", DataPathSize: 5 << 30}
	if _, _, _, include := decideIdleSimulator(old, now, 0); include {
		t.Fatal("--sim-idle 0 must list no idle simulator")
	}
}

func TestParseSimctlWithNoDevicesIsNotNil(t *testing.T) {
	if parseSimctl(`{"devices":{}}`) == nil {
		t.Fatal("an empty list must differ from simctl failing, or unused runtimes are never reported")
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
	// The old format without a model is never grouped: it may come from different devices.
	want := []string{"iPhone15,4 26.4 (23E244)", "iPhone15,4 27.2.1 (24B156)"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func TestOlderApps(t *testing.T) {
	const xcode, studio = "com.apple.dt.Xcode", "com.google.android.studio"
	apps := []ideApp{
		{path: "/Applications/Xcode.app", version: "27.3", channel: xcode},
		{path: "/Applications/Xcode-26.4.app", version: "26.4", channel: xcode},
		{path: "/Applications/Xcode-27.3-copy.app", version: "27.3", channel: xcode},
		{path: "/Applications/Xcode-beta.app", version: "27.4", channel: xcode + "-beta"},
		{path: "/Applications/Xcode-26.1.app", version: "26.1", channel: xcode},
		{path: "/Users/me/Applications/Android Studio.app", version: "2026.2", channel: studio},
		{path: "/Users/me/Applications/Android Studio Preview.app", version: "2026.3", channel: studio + "-beta"},
	}
	var got []string
	for _, a := range olderApps(apps, "/Applications/Xcode-26.1.app") {
		got = append(got, a.path)
	}
	// A beta does not make the release older, a same-version copy is not older,
	// and the selected Xcode stays.
	if want := []string{"/Applications/Xcode-26.4.app"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func writeApp(t *testing.T, path, id, version string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(path, "Contents"), 0o755); err != nil {
		t.Fatal(err)
	}
	plist := `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>` + id + `</string>
<key>CFBundleShortVersionString</key><string>` + version + `</string>
</dict></plist>`
	if err := os.WriteFile(filepath.Join(path, "Contents", "Info.plist"), []byte(plist), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestReadIDEAppKeepsOnlyRealCopies(t *testing.T) {
	if !gitx.HasCommand("plutil") {
		t.Skip("plutil is macOS only")
	}
	dir := t.TempDir()
	writeApp(t, filepath.Join(dir, "Xcode.app"), "com.apple.dt.Xcode", "27.3")
	writeApp(t, filepath.Join(dir, "Xcodes.app"), "com.robotsandpencils.XcodesApp", "2.0.0")
	if err := os.Symlink(filepath.Join(dir, "Xcode.app"), filepath.Join(dir, "Xcode-link.app")); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(dir, "Xcode-broken.app"), 0o755); err != nil {
		t.Fatal(err)
	}
	for name, want := range map[string]bool{"Xcode.app": true, "Xcodes.app": false, "Xcode-link.app": false, "Xcode-broken.app": false} {
		app, label, ok := readIDEApp(filepath.Join(dir, name))
		if ok != want {
			t.Errorf("%s: ok=%v, want %v", name, ok, want)
		}
		if ok && (label != "Xcode" || app.version != "27.3" || app.channel != "com.apple.dt.Xcode") {
			t.Errorf("%s: got %+v %q", name, app, label)
		}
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
	// Both copied by Migration Assistant: fresh change times, so the date folder decides.
	mk("2026-06-01/App 6-1-26.xcarchive", 0)
	mk("2026-12-01/App 12-1-26.xcarchive", 0)
	items := scanArchives(root, now)
	if len(items) != 1 || items[0].Verdict != Review || !strings.Contains(items[0].Name, "6-1-26") {
		t.Fatalf("got %+v", items)
	}
	if !strings.Contains(items[0].Reason, "dSYM") {
		t.Fatalf("the reason must warn about the dSYMs: %q", items[0].Reason)
	}
}
