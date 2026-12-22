package scan

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// History events.
const (
	EventRemoved   = "removed"
	EventRecreated = "recreated"
)

// Recreated is a device made again from its history record.
type Recreated struct {
	Name string `json:"name"`
	Kind string `json:"kind"`
	ID   string `json:"id"`
	Path string `json:"path"`
}

// errNotRemoved: no removed record has that id or name.
var errNotRemoved = errors.New("not in mobclean history")

// findRemoved is the newest removed record with this id, or with this name
// when every record of that name has the same key (one device kind, one
// folder); otherwise the error lists their ids. what names the kind of item.
func findRemoved(recs []HistoryRecord, nameOrID, what string, keep func(HistoryRecord) bool, key func(HistoryRecord) string) (HistoryRecord, error) {
	var byName []HistoryRecord
	for _, r := range recs { // newest first
		if r.Event != EventRemoved || !keep(r) {
			continue
		}
		if r.ID == nameOrID {
			return r, nil
		}
		if r.Name == nameOrID {
			byName = append(byName, r)
		}
	}
	if len(byName) == 0 {
		return HistoryRecord{}, fmt.Errorf("no removed %s named %s: %w", what, nameOrID, errNotRemoved)
	}
	for _, r := range byName[1:] {
		if key(r) != key(byName[0]) {
			var ids []string
			for _, x := range byName {
				ids = append(ids, x.ID+" ("+key(x)+", "+x.Time.Local().Format("Jan 2 15:04")+")")
			}
			return HistoryRecord{}, fmt.Errorf("more than one %s was named %s; use its id: %s", what, nameOrID, strings.Join(ids, ", "))
		}
	}
	return byName[0], nil
}

// FindRemovedDevice is the newest record of a removed device with this id,
// or with this name when only one kind of device had it. A name two kinds of
// device share (an emulator and a simulator named after the same task) is
// ambiguous: the error lists their ids.
func FindRemovedDevice(recs []HistoryRecord, nameOrID string) (HistoryRecord, error) {
	return findRemoved(recs, nameOrID, "emulator or simulator",
		func(r HistoryRecord) bool { return r.Device != nil },
		func(r HistoryRecord) string { return string(r.Category) })
}

// SetRecreateCommands fills in each device's mobclean recreate command, by id
// so that two devices with one name stay apart. Ids are known only once the
// scan is done.
func SetRecreateCommands(items []*Item) {
	for _, it := range items {
		if it.Device != nil {
			it.Device.Recreate = "mobclean recreate " + it.ID
		}
	}
}

// Recreate makes an empty device like the removed one, records it in the
// history (by is the agent whose request this answers, if any) so later scans keep
// it, and returns where it is.
func Recreate(rec HistoryRecord, by Asker, now time.Time) (*Recreated, error) {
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
	mark := &Item{ID: out.ID, Category: rec.Category, Name: out.Name, Path: out.Path, agent: by.Agent, request: by.Request}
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
	// Why: only an SDK found where we looked proves the image is missing; one
	// elsewhere (no ANDROID_HOME) may well have it.
	if _, err := os.Stat(sdk); err == nil {
		if _, err := os.Stat(filepath.Join(sdk, sysdir)); err != nil {
			pkg := sysdirPackage(sysdir)
			return nil, fmt.Errorf("its system image %s is not installed: install it in Android Studio (Settings > Languages & Frameworks > Android SDK > SDK Platforms > Show Package Details) or with sdkmanager %s, then run this again", pkg, shellQuote(pkg))
		}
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
	pointer := "avd.ini.encoding=UTF-8\npath=" + dir + "\n"
	if avdDir == filepath.Join(home(), ".android", "avd") {
		// Why: path.rel is relative to ~/.android; elsewhere it would point wrong.
		pointer += "path.rel=avd/" + name + ".avd\n"
	}
	pointer += "target=" + avdTarget(sysdir) + "\n"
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
	for _, s := range loadSimulators() {
		if s.Name == name && s.Runtime == d.Runtime {
			return nil, fmt.Errorf("a simulator named %s on that runtime already exists (%s)", name, s.UDID)
		}
	}
	out, err := gitx.Run("", nil, "xcrun", "simctl", "create", name, d.DeviceType, d.Runtime)
	if err != nil {
		return nil, fmt.Errorf("%v (is its runtime installed? Xcode > Settings > Components)", err)
	}
	udid := strings.TrimSpace(out)
	if udid == "" {
		return nil, fmt.Errorf("simctl created %s but printed no UDID", name)
	}
	path := simDeviceDir(simDevice{UDID: udid})
	for _, s := range loadSimulators() {
		if s.UDID == udid {
			// Why: the id must be the one a scan computes, from simctl's own path.
			path = simDeviceDir(s)
		}
	}
	return &Recreated{Name: name, Kind: "ios-simulator", ID: itemID(CatSimulator, path, inodeOf(path)), Path: path}, nil
}

// keepRecreated keeps devices the user recreated, and worktrees and branches
// they restored: their task may be done, but they asked for them back. A recreated
// or restored item has a new id (a new folder, UDID or inode), so this never
// reaches the one that was removed. Only clean --id removes it again.
func keepRecreated(items []*Item, recs []HistoryRecord) {
	type mark struct {
		event string
		at    time.Time
		head  string
	}
	marks := map[string]mark{}
	for _, r := range recs { // newest first
		// Why: the newest event counts. A branch keeps its id, so one restored
		// and then deleted again is no longer a restored one.
		if _, seen := marks[r.ID]; !seen {
			marks[r.ID] = mark{r.Event, r.Time, r.Head}
		}
	}
	for _, it := range items {
		m, ok := marks[it.ID]
		switch {
		case !ok:
		case m.event == EventRecreated && (it.Category == CatAVD || it.Category == CatSimulator) && it.ReasonCode == CodeDeviceRunning:
			// Why: a recreated device can go when named (clean --id), but never while it
			// runs: it keeps that reason, like a worktree in use.
		case m.event == EventRecreated && (it.Category == CatAVD || it.Category == CatSimulator):
			it.Verdict = Keep
			it.recreated = true
			it.ReasonCode = CodeRecreated
			it.Reason = "you recreated it on " + m.at.Local().Format("Jan 2") + "; kept until you remove it (clean --id " + it.ID + ")"
		case m.event == EventRestored && (it.Category == CatWorktree && it.Verdict != Keep || it.Category == CatBranch && restoredBranch(it, m.head)):
			// Why: a worktree kept for being in use or locked keeps that reason.
			it.Verdict = Keep
			it.recreated = true
			it.ReasonCode = CodeRestored
			it.Reason = "you restored it on " + m.at.Local().Format("Jan 2") + "; kept until you remove it (clean --id " + it.ID + ")"
		}
	}
}

// restoredBranch tells whether a branch restored at head is kept for that
// alone. Restoring moves it, so it looks active: that is no reason to refuse
// its own --id, unless it has new commits.
func restoredBranch(it *Item, head string) bool {
	if it.head != head {
		return false
	}
	switch it.ReasonCode {
	case CodeBranchActive, CodeNoCommitsActive, CodeNoPRRecent:
		return true
	}
	return it.Verdict != Keep
}

// distrustDevices is the fallback when the history can't be read: a device
// that would be removed may be one the user recreated, so it waits for review.
func distrustDevices(items []*Item) {
	for _, it := range items {
		if (it.Category == CatAVD || it.Category == CatSimulator) && it.Verdict == Remove {
			it.Verdict = Review
			it.Downgrade = DowngradeHistoryUnreadable
			it.Reason += " (mobclean history unreadable: it may be one you recreated)"
		}
	}
}
