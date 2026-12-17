package scan

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// EventRecreated marks a history record of a device mobclean made again.
const EventRecreated = "recreated"

// Recreated is a device made again from its history record.
type Recreated struct {
	Name string `json:"name"`
	Kind string `json:"kind"`
	ID   string `json:"id"`
	Path string `json:"path"`
}

// FindRemovedDevice is the newest record of a removed device with this name or id.
func FindRemovedDevice(recs []HistoryRecord, nameOrID string) (HistoryRecord, bool) {
	for _, r := range recs { // newest first
		if r.Event == "" && r.Device != nil && (r.Name == nameOrID || r.ID == nameOrID) {
			return r, true
		}
	}
	return HistoryRecord{}, false
}

// Recreate makes an empty device like the removed one, records it in the
// history so later scans keep it, and returns where it is.
func Recreate(rec HistoryRecord, now time.Time) (*Recreated, error) {
	if rec.Device == nil {
		return nil, fmt.Errorf("%s has no device record", rec.Name)
	}
	var out *Recreated
	var err error
	switch rec.Device.Kind {
	case "android-emulator":
		out, err = recreateAVD(rec.Name, rec.Device.Config, avdHome(), sdkRoot())
	case "ios-simulator":
		out, err = recreateSimulator(rec.Name, rec.Device)
	default:
		return nil, fmt.Errorf("%s: unknown device kind %q", rec.Name, rec.Device.Kind)
	}
	if err != nil {
		return nil, err
	}
	mark := &Item{ID: out.ID, Category: rec.Category, Name: out.Name, Path: out.Path}
	if err := appendRecord(mark, EventRecreated, now); err != nil {
		return out, fmt.Errorf("recreated, but not recorded, so a scan may suggest removing it: %w", err)
	}
	return out, nil
}

// avdTarget is the .ini target of an image: "system-images/android-36/..." is android-36.
func avdTarget(sysdir string) string {
	parts := strings.Split(strings.Trim(sysdir, "/"), "/")
	if len(parts) >= 2 {
		return parts[1]
	}
	return ""
}

// recreateAVD writes the emulator back from its saved config.ini, so every
// setting returns; the emulator makes a fresh data disk on its first boot.
// It needs neither avdmanager nor sdkmanager, which Android Studio installs
// don't always have.
func recreateAVD(name string, cfg map[string]string, avdDir, sdk string) (*Recreated, error) {
	sysdir := cfg["image.sysdir.1"]
	if sysdir == "" {
		return nil, fmt.Errorf("%s: its record has no system image", name)
	}
	if _, err := os.Stat(filepath.Join(sdk, sysdir)); err != nil {
		pkg := strings.ReplaceAll(strings.Trim(sysdir, "/"), "/", ";")
		return nil, fmt.Errorf("its system image %s is not installed: install it in Android Studio (Settings > Languages & Frameworks > Android SDK > SDK Platforms > Show Package Details) or with sdkmanager %s, then run this again", pkg, shellQuote(pkg))
	}
	dir := filepath.Join(avdDir, name+".avd")
	ini := filepath.Join(avdDir, name+".ini")
	for _, p := range []string{dir, ini} {
		if _, err := os.Lstat(p); err == nil {
			return nil, fmt.Errorf("an emulator named %s already exists (%s)", name, p)
		}
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	keys := make([]string, 0, len(cfg))
	for k := range cfg {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, k := range keys {
		b.WriteString(k + "=" + cfg[k] + "\n")
	}
	if err := os.WriteFile(filepath.Join(dir, "config.ini"), []byte(b.String()), 0o644); err != nil {
		os.RemoveAll(dir)
		return nil, err
	}
	pointer := "avd.ini.encoding=UTF-8\npath=" + dir + "\npath.rel=avd/" + name + ".avd\ntarget=" + avdTarget(sysdir) + "\n"
	if err := os.WriteFile(ini, []byte(pointer), 0o644); err != nil {
		os.RemoveAll(dir)
		return nil, err
	}
	return &Recreated{Name: name, Kind: "android-emulator", ID: itemID(CatAVD, dir, inodeOf(dir)), Path: dir}, nil
}

func recreateSimulator(name string, d *DeviceConfig) (*Recreated, error) {
	if d.DeviceType == "" || d.Runtime == "" {
		return nil, fmt.Errorf("%s: its record has no device type or runtime", name)
	}
	out, err := gitx.Run("", nil, "xcrun", "simctl", "create", name, d.DeviceType, d.Runtime)
	if err != nil {
		return nil, fmt.Errorf("simctl create: %v (is its runtime installed? Xcode > Settings > Components)", err)
	}
	udid := strings.TrimSpace(out)
	path := filepath.Join(home(), "Library", "Developer", "CoreSimulator", "Devices", udid)
	return &Recreated{Name: name, Kind: "ios-simulator", ID: itemID(CatSimulator, path, inodeOf(path)), Path: path}, nil
}

// keepRecreated keeps devices the user recreated: their task may be done, but
// they asked for them back. A recreated device has a new id (a new folder or
// UDID), so this never reaches the device that was removed.
func keepRecreated(items []*Item, recs []HistoryRecord) {
	when := map[string]time.Time{}
	for _, r := range recs {
		if r.Event == EventRecreated {
			if _, seen := when[r.ID]; !seen {
				when[r.ID] = r.Time
			}
		}
	}
	for _, it := range items {
		if t, ok := when[it.ID]; ok && (it.Category == CatAVD || it.Category == CatSimulator) {
			it.Verdict = Keep
			it.Reason = "you recreated it on " + t.Local().Format("Jan 2") + "; kept until you remove it"
		}
	}
}
