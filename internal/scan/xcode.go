package scan

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/PierreVieira/mobclean/internal/gitx"
)

// oldArchive is how long an archive stays out of the report: a recent release
// may still need its dSYMs any day.
const oldArchive = 90 * 24 * time.Hour

// idleSimulatorMinBytes keeps never-booted simulators, which hold almost
// nothing, out of the report.
const idleSimulatorMinBytes = 100 << 20

// scanXcode reports what Xcode keeps for devices, runtimes, builds and
// versions nothing uses anymore.
func scanXcode(ctx context.Context, procs ProcessIndex, simulators []simDevice, now time.Time) []*Item {
	dev := filepath.Join(home(), "Library", "Developer")
	var items []*Item
	items = append(items, scanRuntimes(ctx, simulators)...)
	items = append(items, scanDeviceSupport(filepath.Join(dev, "Xcode"), procs)...)
	items = append(items, scanArchives(filepath.Join(dev, "Xcode", "Archives"), now)...)
	items = append(items, scanOldApps(procs)...)
	return items
}

// decideIdleSimulator is the verdict on a simulator not tied to a task.
// include is false when it is not worth listing.
func decideIdleSimulator(d simDevice, now time.Time, idle time.Duration) (verdict Verdict, code ReasonCode, reason string, include bool) {
	switch {
	case d.State == "Booted":
		return Keep, CodeDeviceRunning, "running", false
	case idle <= 0:
		return Keep, CodeIdleCheckOff, "idle check off (--sim-idle 0)", false
	case d.LastUsedAt == "" && d.DataPathSize == 0:
		// Why: Xcode versions before 15 report neither field.
		return Keep, CodeNoUsageInfo, "this Xcode does not report when it was used", false
	case d.LastUsedAt == "" && d.DataPathSize < idleSimulatorMinBytes:
		return Keep, CodeNeverBooted, "never booted", false
	case d.LastUsedAt == "":
		return Review, CodeIdleNoRecord, "no record of its last use", true
	}
	last, err := time.Parse(time.RFC3339, d.LastUsedAt)
	if err != nil {
		return Keep, CodeLastUseUnreadable, "last use unreadable: " + d.LastUsedAt, false
	}
	if now.Sub(last) < idle {
		return Keep, CodeUsedRecently, "used recently", false
	}
	days := int(now.Sub(last).Hours() / 24)
	return Review, CodeIdleSimulator, "not used for " + strconv.Itoa(days) + " days (its apps and data go with it)", true
}

type simRuntime struct {
	Identifier        string `json:"identifier"`
	RuntimeIdentifier string `json:"runtimeIdentifier"`
	Version           string `json:"version"`
	Build             string `json:"build"`
	Path              string `json:"path"`
	SizeBytes         int64  `json:"sizeBytes"`
	Deletable         bool   `json:"deletable"`
	PlatformID        string `json:"platformIdentifier"`
}

func parseRuntimes(out string) []simRuntime {
	var parsed map[string]simRuntime
	if json.Unmarshal([]byte(out), &parsed) != nil {
		return nil
	}
	res := make([]simRuntime, 0, len(parsed))
	for _, r := range parsed {
		res = append(res, r)
	}
	sort.Slice(res, func(i, j int) bool { return res[i].Identifier < res[j].Identifier })
	return res
}

// unusedRuntimes returns the deletable runtimes no simulator is built on.
func unusedRuntimes(runtimes []simRuntime, simulators []simDevice) []simRuntime {
	used := map[string]bool{}
	for _, d := range simulators {
		used[d.Runtime] = true
	}
	var res []simRuntime
	for _, r := range runtimes {
		if r.Deletable && !used[r.RuntimeIdentifier] {
			res = append(res, r)
		}
	}
	return res
}

func platformName(id string) string {
	name := strings.TrimSuffix(strings.TrimPrefix(id, "com.apple.platform."), "simulator")
	switch name {
	case "iphone":
		return "iOS"
	case "watch":
		return "watchOS"
	case "appletv":
		return "tvOS"
	case "xr":
		return "visionOS"
	}
	return name
}

func scanRuntimes(ctx context.Context, simulators []simDevice) []*Item {
	if simulators == nil || !gitx.HasCommand("xcrun") {
		// Why: without the simulator list every runtime would look unused.
		return nil
	}
	out, err := gitx.RunContext(ctx, "", 0, "xcrun", "simctl", "runtime", "list", "--json")
	if err != nil {
		return nil
	}
	var items []*Item
	for _, r := range unusedRuntimes(parseRuntimes(out), simulators) {
		id := r.Identifier
		items = append(items, &Item{
			Category: CatXcode,
			Name:     platformName(r.PlatformID) + " " + r.Version + " runtime (" + r.Build + ")",
			Path:     r.Path, Bytes: r.SizeBytes, Verdict: Review, ReasonCode: CodeRuntimeUnused,
			Details: Details{Version: r.Version},
			Reason:  "simulator runtime no simulator uses (Xcode downloads it again when needed)",
			remove: func() error {
				_, err := gitx.RunShielded("", nil, "xcrun", "simctl", "runtime", "delete", id)
				return err
			},
		})
	}
	return items
}

var supportVersion = regexp.MustCompile(`(\d+(?:\.\d+)+)`)

// staleDeviceSupport returns, per device model, every DeviceSupport folder
// older than the newest one: "iPhone15,4 27.2.1 (24B156)".
func staleDeviceSupport(names []string) []string {
	type entry struct{ name, model, version string }
	var entries []entry
	newest := map[string]string{}
	for _, n := range names {
		loc := supportVersion.FindStringIndex(n)
		if loc == nil {
			continue
		}
		e := entry{name: n, model: strings.TrimSpace(n[:loc[0]]), version: n[loc[0]:loc[1]]}
		if e.model == "" {
			// Why: the old "17.2 (21C62)" format does not say which device it came from.
			continue
		}
		entries = append(entries, e)
		if cur, ok := newest[e.model]; !ok || compareVersions(e.version, cur) > 0 {
			newest[e.model] = e.version
		}
	}
	var stale []string
	for _, e := range entries {
		if compareVersions(e.version, newest[e.model]) < 0 {
			stale = append(stale, e.name)
		}
	}
	sort.Strings(stale)
	return stale
}

func scanDeviceSupport(xcodeDir string, procs ProcessIndex) []*Item {
	platforms, _ := filepath.Glob(filepath.Join(xcodeDir, "* DeviceSupport"))
	var items []*Item
	for _, p := range platforms {
		entries, err := os.ReadDir(p)
		if err != nil {
			continue
		}
		var names []string
		for _, e := range entries {
			if e.IsDir() {
				names = append(names, e.Name())
			}
		}
		stale := map[string]bool{}
		for _, n := range staleDeviceSupport(names) {
			stale[n] = true
		}
		busy := procs.xcodeBusy()
		for _, n := range names {
			version := supportVersion.FindString(n)
			// Why: the old "17.2 (21C62)" format names no device, so which one is
			// the newest of it can't be told.
			if version == "" || strings.HasPrefix(n, version) {
				continue
			}
			path := filepath.Join(p, n)
			verdict, code, reason := Review, CodeDeviceSupportOld, "symbols of an older system version of this device model (another device of it may still run that version; Xcode copies them again when it connects)"
			byIDOnly := !stale[n]
			if byIDOnly {
				verdict, code, reason = decideCache(CodeDeviceSupportNewest, "symbols of a device's system (Xcode copies them again when it connects)", busy)
			}
			items = append(items, &Item{
				Category: CatXcode, Name: filepath.Base(p) + "/" + n, Path: path, Verdict: verdict, ReasonCode: code, ByIDOnly: byIDOnly,
				Details: Details{Version: version},
				Reason:  reason,
				remove:  func() error { return os.RemoveAll(path) },
			})
		}
	}
	return items
}

// archiveDate is when the archive was made: the date folder Xcode files it
// under, or the folder's change time when that is not a date.
func archiveDate(archive string) (time.Time, error) {
	if t, err := time.Parse("2006-01-02", filepath.Base(filepath.Dir(archive))); err == nil {
		return t, nil
	}
	st, err := os.Stat(archive)
	if err != nil {
		return time.Time{}, err
	}
	return st.ModTime(), nil
}

// scanArchives reports archives older than oldArchive. They hold the only copy
// of a build's dSYMs, so they are always left for review.
func scanArchives(root string, now time.Time) []*Item {
	archives, _ := filepath.Glob(filepath.Join(root, "*", "*.xcarchive"))
	days := strconv.Itoa(int(oldArchive.Hours() / 24))
	var items []*Item
	for _, a := range archives {
		made, err := archiveDate(a)
		if err != nil || now.Sub(made) < oldArchive {
			continue
		}
		path := a
		items = append(items, &Item{
			Category: CatXcode, Name: "Archives/" + filepath.Base(filepath.Dir(a)) + "/" + filepath.Base(a), Path: path,
			Verdict: Review, ReasonCode: CodeArchiveOld,
			Reason: "archive older than " + days + " days; it keeps the dSYMs that symbolicate that build's crashes, which the App Store does not give back",
			remove: func() error { return os.RemoveAll(path) },
		})
	}
	return items
}

type ideApp struct {
	path, version, channel string
}

func plistValue(app, key string) (string, error) {
	v, err := gitx.Run("", nil, "plutil", "-extract", key, "raw", "-o", "-", filepath.Join(app, "Contents", "Info.plist"))
	return strings.TrimSpace(v), err
}

// ideBundles are the apps whose older copies are reported, by bundle identifier.
var ideBundles = map[string]string{
	"com.apple.dt.Xcode":        "Xcode",
	"com.google.android.studio": "Android Studio",
}

// readIDEApp reads a copy of Xcode or Android Studio. ok is false for any
// other app (Xcodes.app, a Preview with its own identifier), a symlink and a
// bundle whose version cannot be read.
func readIDEApp(path string) (app ideApp, label string, ok bool) {
	if st, err := os.Lstat(path); err != nil || st.Mode()&os.ModeSymlink != 0 {
		return app, "", false
	}
	id, err := plistValue(path, "CFBundleIdentifier")
	if label = ideBundles[id]; err != nil || label == "" {
		return app, "", false
	}
	version, err := plistValue(path, "CFBundleShortVersionString")
	if err != nil || version == "" {
		return app, "", false
	}
	channel := id
	if n := strings.ToLower(filepath.Base(path)); strings.Contains(n, "beta") || strings.Contains(n, "preview") {
		// Why: a beta is installed next to the release on purpose; each is compared with its own kind.
		channel += "-beta"
	}
	return ideApp{path: path, version: version, channel: channel}, label, true
}

// olderApps returns, per release channel, every copy whose version is lower
// than the newest one of that channel, except current (xcode-select's).
func olderApps(apps []ideApp, current string) []ideApp {
	newest := map[string]string{}
	for _, a := range apps {
		if cur, ok := newest[a.channel]; !ok || compareVersions(a.version, cur) > 0 {
			newest[a.channel] = a.version
		}
	}
	var res []ideApp
	for _, a := range apps {
		if compareVersions(a.version, newest[a.channel]) < 0 && a.path != current {
			res = append(res, a)
		}
	}
	return res
}

// selectedXcode is the real path of the Xcode xcode-select points to.
func selectedXcode() string {
	out, err := gitx.Run("", nil, "xcode-select", "-p")
	if err != nil {
		return ""
	}
	if real, err := filepath.EvalSymlinks(strings.TrimSpace(out)); err == nil {
		out = real
	}
	if i := strings.Index(out, ".app/"); i >= 0 {
		return out[:i+len(".app")]
	}
	return ""
}

// scanOldApps reports copies of Xcode and Android Studio older than another
// copy of the same channel, in /Applications and ~/Applications.
func scanOldApps(procs ProcessIndex) []*Item {
	var apps []ideApp
	labels := map[string]string{}
	for _, dir := range []string{"/Applications", filepath.Join(home(), "Applications")} {
		for _, glob := range []string{"Xcode*.app", "Android Studio*.app"} {
			found, _ := filepath.Glob(filepath.Join(dir, glob))
			for _, p := range found {
				if app, label, ok := readIDEApp(p); ok {
					apps = append(apps, app)
					labels[p] = label
				}
			}
		}
	}
	var items []*Item
	for _, a := range olderApps(apps, selectedXcode()) {
		path := a.path
		verdict, code, reason := Review, CodeOlderAppCopy, labels[path]+" "+a.version+", older than another copy installed"
		if by := procs.inside(path); by != "" {
			verdict, code, reason = Keep, CodeAppRunning, "running ("+by+")"
		}
		items = append(items, &Item{
			Category: CatToolchain, Name: filepath.Base(path) + " " + a.version, Path: path, Verdict: verdict, ReasonCode: code, Reason: reason,
			Details: Details{Version: a.version},
			remove:  func() error { return os.RemoveAll(path) },
		})
	}
	return items
}
