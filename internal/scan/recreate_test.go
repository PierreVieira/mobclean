package scan

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAVDTarget(t *testing.T) {
	if got := avdTarget("system-images/android-36/google_apis_playstore/arm64-v8a/"); got != "android-36" {
		t.Fatalf("got %q", got)
	}
}

func TestRecreateAVDWritesItBackWithEverySetting(t *testing.T) {
	avds, sdk := t.TempDir(), t.TempDir()
	sysdir := "system-images/android-36/google_apis_playstore/arm64-v8a/"
	if err := os.MkdirAll(filepath.Join(sdk, sysdir), 0o755); err != nil {
		t.Fatal(err)
	}
	cfg := map[string]string{"image.sysdir.1": sysdir, "hw.device.name": "pixel_9", "hw.ramSize": "4096", "disk.dataPartition.size": "8G"}
	out, err := recreateAVD("MyApp_done", cfg, avds, sdk)
	if err != nil {
		t.Fatal(err)
	}
	got := readIni(filepath.Join(out.Path, "config.ini"))
	if got["hw.ramSize"] != "4096" || got["disk.dataPartition.size"] != "8G" {
		t.Fatalf("old settings lost: %v", got)
	}
	ini := readIni(filepath.Join(avds, "MyApp_done.ini"))
	if ini["path"] != out.Path || ini["target"] != "android-36" {
		t.Fatalf("pointer file: %v", ini)
	}
	if out.ID != itemID(CatAVD, out.Path, inodeOf(out.Path)) {
		t.Fatal("the id must be the one a scan gives the new emulator")
	}
	if _, err := recreateAVD("MyApp_done", cfg, avds, sdk); err == nil || !strings.Contains(err.Error(), "already exists") {
		t.Fatalf("an existing emulator must not be overwritten: %v", err)
	}
}

func TestRecreateAVDNeedsItsImage(t *testing.T) {
	_, err := recreateAVD("x", map[string]string{"image.sysdir.1": "system-images/android-30/default/x86/"}, t.TempDir(), t.TempDir())
	if err == nil || !strings.Contains(err.Error(), "system-images;android-30;default;x86") {
		t.Fatalf("got %v", err)
	}
}

func TestFindRemovedDevice(t *testing.T) {
	dev := &DeviceConfig{Kind: "ios-simulator"}
	recs := []HistoryRecord{ // newest first
		{Event: EventRecreated, Name: "A", ID: "new"},
		{Name: "A", ID: "old2", Device: dev},
		{Name: "A", ID: "old1", Device: dev},
		{Name: "worktree", ID: "w"},
	}
	if r, ok := FindRemovedDevice(recs, "A"); !ok || r.ID != "old2" {
		t.Fatalf("got %+v %v; want the newest removal, not the recreate event", r, ok)
	}
	if _, ok := FindRemovedDevice(recs, "worktree"); ok {
		t.Fatal("a record without a device can't be recreated")
	}
	if r, ok := FindRemovedDevice(recs, "old1"); !ok || r.ID != "old1" {
		t.Fatal("an id finds its record")
	}
}

func TestKeepRecreated(t *testing.T) {
	now := time.Date(2026, 12, 17, 22, 6, 0, 0, time.UTC)
	items := []*Item{
		{ID: "new", Category: CatAVD, Verdict: Remove, Reason: "its task's PR merged"},
		{ID: "other", Category: CatAVD, Verdict: Remove, Reason: "its task's PR merged"},
		{ID: "new", Category: CatWorktree, Verdict: Remove},
	}
	keepRecreated(items, []HistoryRecord{{Event: EventRecreated, ID: "new", Time: now}, {ID: "other", Time: now}})
	if items[0].Verdict != Keep || !strings.Contains(items[0].Reason, "recreated") {
		t.Fatalf("a recreated device is kept: %+v", items[0])
	}
	if items[1].Verdict != Remove {
		t.Fatal("a removal record doesn't keep anything")
	}
	if items[2].Verdict != Remove {
		t.Fatal("only devices are kept this way")
	}
}
