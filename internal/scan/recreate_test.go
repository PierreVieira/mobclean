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
		{Event: EventRemoved, Category: CatSimulator, Name: "A", ID: "old2", Device: dev},
		{Event: EventRemoved, Category: CatSimulator, Name: "A", ID: "old1", Device: dev},
		{Event: EventRemoved, Name: "worktree", ID: "w"},
		{Event: EventRemoved, Category: CatAVD, Name: "Task_x", ID: "avd1", Device: dev},
		{Event: EventRemoved, Category: CatSimulator, Name: "Task_x", ID: "sim1", Device: dev},
	}
	if r, err := FindRemovedDevice(recs, "A"); err != nil || r.ID != "old2" {
		t.Fatalf("got %+v %v; want the newest removal, not the recreate event", r, err)
	}
	if _, err := FindRemovedDevice(recs, "worktree"); err == nil {
		t.Fatal("a record without a device can't be recreated")
	}
	if r, err := FindRemovedDevice(recs, "old1"); err != nil || r.ID != "old1" {
		t.Fatal("an id finds its record")
	}
	_, err := FindRemovedDevice(recs, "Task_x")
	if err == nil || !strings.Contains(err.Error(), "avd1") || !strings.Contains(err.Error(), "sim1") {
		t.Fatalf("an emulator and a simulator sharing a name must be told apart by id: %v", err)
	}
	if r, err := FindRemovedDevice(recs, "sim1"); err != nil || r.Category != CatSimulator {
		t.Fatal("their ids still work")
	}
}

func TestRecreatedKeepCanStillBeRemovedByID(t *testing.T) {
	it := &Item{ID: "new", Category: CatAVD, Verdict: Remove, remove: func() error { return nil }}
	keepRecreated([]*Item{it}, []HistoryRecord{{Event: EventRecreated, ID: "new"}})
	if targets, _ := Select([]*Item{it}, nil, true); len(targets) != 0 {
		t.Fatal("a recreated device is never removed by a plain clean")
	}
	if targets, skipped := Select([]*Item{it}, named(t, "new"), false); len(targets) != 1 || len(skipped) != 0 {
		t.Fatal("naming it by --id removes it")
	}
}

func TestDistrustDevicesWhenHistoryIsUnreadable(t *testing.T) {
	items := []*Item{{Category: CatAVD, Verdict: Remove, ReasonCode: CodeTaskPRMerged}, {Category: CatWorktree, Verdict: Remove}}
	distrustDevices(items)
	if items[0].Verdict != Review || items[1].Verdict != Remove {
		t.Fatalf("only devices wait for review: %v %v", items[0].Verdict, items[1].Verdict)
	}
	// The decision stays readable; the downgrade says why it waits.
	if items[0].ReasonCode != CodeTaskPRMerged || items[0].Downgrade != DowngradeHistoryUnreadable || items[1].Downgrade != "" {
		t.Fatalf("code %q, downgrade %q", items[0].ReasonCode, items[0].Downgrade)
	}
}

func TestSetRecreateCommandsUsesTheID(t *testing.T) {
	it := &Item{ID: "ab12", Device: &DeviceConfig{}}
	SetRecreateCommands([]*Item{it, {ID: "x"}})
	if it.Device.Recreate != "mobclean recreate ab12" {
		t.Fatalf("got %q", it.Device.Recreate)
	}
}

func TestRecreateAVDWithTheSDKElsewhere(t *testing.T) {
	// No SDK where mobclean looked: it can't tell the image is missing, so it goes ahead.
	out, err := recreateAVD("X", map[string]string{"image.sysdir.1": "system-images/android-36/default/arm64-v8a/"}, t.TempDir(), filepath.Join(t.TempDir(), "nosdk"))
	if err != nil || out == nil {
		t.Fatalf("got %v", err)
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
	if items[0].Verdict != Keep || items[0].ReasonCode != CodeRecreated || !strings.Contains(items[0].Reason, "recreated") {
		t.Fatalf("a recreated device is kept: %+v", items[0])
	}
	if items[1].Verdict != Remove {
		t.Fatal("a removal record doesn't keep anything")
	}
	if items[2].Verdict != Remove {
		t.Fatal("only devices are kept this way")
	}
}
