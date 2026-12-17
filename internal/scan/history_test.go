package scan

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestShellQuote(t *testing.T) {
	if got := shellQuote("Store screenshots iphone's"); got != `'Store screenshots iphone'\''s'` {
		t.Fatalf("got %s", got)
	}
}

func TestAVDConfigRecreatesWithTheSameImageAndProfile(t *testing.T) {
	ini := filepath.Join(t.TempDir(), "config.ini")
	writeFile(t, ini, "hw.device.name=pixel_9\nimage.sysdir.1=system-images/android-36/google_apis_playstore/arm64-v8a/\nhw.ramSize=4096\n")
	d := avdConfig("BiblePlanner_task", ini)
	if d == nil || d.Kind != "android-emulator" || d.Config["hw.ramSize"] != "4096" {
		t.Fatalf("got %+v", d)
	}
	want := "sdkmanager 'system-images;android-36;google_apis_playstore;arm64-v8a' && avdmanager create avd -n 'BiblePlanner_task' -k 'system-images;android-36;google_apis_playstore;arm64-v8a' -d 'pixel_9'"
	if d.Manual != want {
		t.Fatalf("manual\n got %s\nwant %s", d.Manual, want)
	}
	if avdConfig("x", filepath.Join(t.TempDir(), "missing.ini")) != nil {
		t.Fatal("an emulator without a readable config has nothing to record")
	}
}

func TestSimConfigRecreatesWithTheSameTypeAndRuntime(t *testing.T) {
	d := simConfig(simDevice{Name: "iPhone 17", IsAvailable: true, DeviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-17", Runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2"})
	want := "xcrun simctl create 'iPhone 17' 'com.apple.CoreSimulator.SimDeviceType.iPhone-17' 'com.apple.CoreSimulator.SimRuntime.iOS-27-2'"
	if d == nil || d.Manual != want {
		t.Fatalf("got %+v", d)
	}
	gone := simConfig(simDevice{Name: "x", DeviceType: "t", Runtime: "r", IsAvailable: false})
	if gone == nil || !strings.Contains(gone.Note, "runtime is not installed") {
		t.Fatalf("a simulator whose runtime is gone must say so: %+v", gone)
	}
	if simConfig(simDevice{Name: "old Xcode"}) != nil {
		t.Fatal("without a device type there is nothing to recreate")
	}
}

func TestParseSimctlReadsTheDeviceType(t *testing.T) {
	sims := parseSimctl(`{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"udid":"A","name":"iPhone 17","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}}`)
	if len(sims) != 1 || sims[0].DeviceType != "com.apple.CoreSimulator.SimDeviceType.iPhone-17" {
		t.Fatalf("got %+v", sims)
	}
}

func TestScanAVDsRecordsTheDeviceConfig(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("ANDROID_AVD_HOME", dir)
	t.Setenv("ANDROID_USER_HOME", "")
	avd := filepath.Join(dir, "MyApp_done.avd")
	if err := os.MkdirAll(avd, 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(dir, "MyApp_done.ini"), "path="+avd+"\n")
	writeFile(t, filepath.Join(avd, "config.ini"), "hw.device.name=pixel_9\nimage.sysdir.1=system-images/android-36/google_apis/arm64-v8a/\n")
	items := scanAVDs(TaskIndex{}, ProcessIndex{}, Options{DevicePrefixes: []string{"MyApp_"}})
	if len(items) != 1 || items[0].Device == nil || items[0].Device.Config["hw.device.name"] != "pixel_9" {
		t.Fatalf("got %+v", items)
	}
}

func TestHistoryRoundTripNewestFirst(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	if recs, err := ReadHistory(); err != nil || recs != nil {
		t.Fatalf("an empty history must read as nothing, got %v %v", recs, err)
	}
	t0 := time.Date(2026, 12, 15, 10, 32, 0, 0, time.UTC)
	wt := &Item{ID: "a1", Category: CatWorktree, Name: "mac-app-sandbox", Bytes: 2 << 30, BackupRef: "refs/mobclean/mac-app-sandbox-20261215-1032"}
	avd := &Item{ID: "b2", Category: CatAVD, Name: "MyApp_done", Device: &DeviceConfig{Kind: "android-emulator", Recreate: "avdmanager create avd -n 'MyApp_done'"}}
	if err := AppendHistory(wt, t0); err != nil {
		t.Fatal(err)
	}
	if err := AppendHistory(avd, t0.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	// A damaged line is skipped, not fatal.
	path, _ := HistoryPath()
	f, _ := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o644)
	_, _ = f.WriteString("{not json\n" + strings.Repeat("x", 5<<20) + "\n")
	f.Close()
	recs, err := ReadHistory()
	if err != nil || len(recs) != 2 {
		t.Fatalf("got %d records, %v", len(recs), err)
	}
	if recs[0].Name != "MyApp_done" || recs[0].Event != EventRemoved || recs[0].Device == nil || recs[0].Device.Recreate == "" {
		t.Fatalf("newest first with its device config, got %+v", recs[0])
	}
	if recs[1].BackupRef != wt.BackupRef {
		t.Fatalf("backup ref lost: %+v", recs[1])
	}
}

func TestHistoryPathNeedsAHome(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", "")
	t.Setenv("HOME", "")
	t.Setenv("XDG_CONFIG_HOME", "")
	if _, err := HistoryPath(); err == nil {
		t.Fatal("without a home folder the history must not land in a relative path")
	}
}

func TestHistoryTimesAreWholeUTCSecondsNewestFirst(t *testing.T) {
	t.Setenv("MOBCLEAN_HOME", t.TempDir())
	at := time.Date(2026, 12, 17, 18, 0, 0, 0, time.FixedZone("BRT", -3*3600))
	for i, name := range []string{"first", "second"} {
		// Both in the same second: the later line is the newer one.
		if err := AppendHistory(&Item{ID: name, Name: name}, at.Add(time.Duration(i)*time.Millisecond)); err != nil {
			t.Fatal(err)
		}
	}
	recs, err := ReadHistory()
	if err != nil {
		t.Fatal(err)
	}
	if recs[0].Name != "second" || recs[1].Name != "first" {
		t.Fatalf("order %s, %s", recs[0].Name, recs[1].Name)
	}
	if b, _ := json.Marshal(recs[0].Time); string(b) != `"2026-12-17T21:00:00Z"` {
		t.Fatalf("time %s", b)
	}
}
