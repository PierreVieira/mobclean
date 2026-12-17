package scan

import (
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
func scanXcode(procs ProcessIndex, simulators []simDevice, now time.Time) []*Item {
	dev := filepath.Join(home(), "Library", "Developer")
	var items []*Item
	items = append(items, scanRuntimes(simulators)...)
	items = append(items, scanDeviceSupport(filepath.Join(dev, "Xcode"))...)
	items = append(items, scanArchives(filepath.Join(dev, "Xcode", "Archives"), now)...)
	items = append(items, scanOldApps(procs)...)
	return items
}

// decideIdleSimulator is the verdict on a simulator not tied to a task.
// include is false when it is not worth listing.
func decideIdleSimulator(d simDevice, now time.Time, idle time.Duration) (verdict Verdict, reason string, include bool) {
	if d.State == "Booted" {
		return Keep, "running", false
	}
	if d.LastUsedAt == "" {
		if d.DataPathSize < idleSimulatorMinBytes {
			return Keep, "never booted", false
		}
		return Review, "no record of its last use", true
	}
	last, err := time.Parse(time.RFC3339, d.LastUsedAt)
	if err != nil || now.Sub(last) < idle {
		return Keep, "used recently", false
	}
	days := int(now.Sub(last).Hours() / 24)
	return Review, "not used for " + strconv.Itoa(days) + " days (its apps and data go with it)", true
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

func scanRuntimes(simulators []simDevice) []*Item {
	if simulators == nil || !gitx.HasCommand("xcrun") {
		// Why: without the simulator list every runtime would look unused.
		return nil
	}
	out, err := gitx.Run("", nil, "xcrun", "simctl", "runtime", "list", "--json")
	if err != nil {
		return nil
	}
	var items []*Item
	for _, r := range unusedRuntimes(parseRuntimes(out), simulators) {
		id := r.Identifier
		items = append(items, &Item{
			Category: CatXcode,
			Name:     platformName(r.PlatformID) + " " + r.Version + " runtime (" + r.Build + ")",
			Path:     r.Path, Bytes: r.SizeBytes, Verdict: Review,
			Reason: "simulator runtime no simulator uses (Xcode downloads it again when needed)",
			remove: func() error { _, err := gitx.Run("", nil, "xcrun", "simctl", "runtime", "delete", id); return err },
		})
	}
	return items
}

var supportVersion = regexp.MustCompile(`(\d+(?:\.\d+)+)`)

// staleDeviceSupport returns, per device model, every DeviceSupport folder
// older than the newest one: "iPhone15,4 27.2.1 (24B156)" or "17.2 (21C62)".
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

func scanDeviceSupport(xcodeDir string) []*Item {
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
		for _, n := range staleDeviceSupport(names) {
			path := filepath.Join(p, n)
			items = append(items, &Item{
				Category: CatXcode, Name: filepath.Base(p) + "/" + n, Path: path, Verdict: Remove,
				Reason: "symbols of a system version your device moved past (Xcode copies them again if a device on it connects)",
				remove: func() error { return os.RemoveAll(path) },
			})
		}
	}
	return items
}

// scanArchives reports archives older than oldArchive. They hold the only copy
// of a build's dSYMs, so they are always left for review.
func scanArchives(root string, now time.Time) []*Item {
	archives, _ := filepath.Glob(filepath.Join(root, "*", "*.xcarchive"))
	var items []*Item
	for _, a := range archives {
		st, err := os.Stat(a)
		if err != nil || now.Sub(st.ModTime()) < oldArchive {
			continue
		}
		path := a
		items = append(items, &Item{
			Category: CatXcode, Name: "Archives/" + filepath.Base(filepath.Dir(a)) + "/" + filepath.Base(a), Path: path,
			Verdict: Review,
			Reason:  "archive older than 90 days; it keeps the dSYMs that symbolicate that build's crashes, which the App Store does not give back",
			remove:  func() error { return os.RemoveAll(path) },
		})
	}
	return items
}

type ideApp struct {
	path, version string
}

func appVersion(app string) string {
	v, _ := gitx.Run("", nil, "plutil", "-extract", "CFBundleShortVersionString", "raw", "-o", "-", filepath.Join(app, "Contents", "Info.plist"))
	return strings.TrimSpace(v)
}

// olderApps returns every copy of an app but the newest one, and the one
// that is current (Xcode's xcode-select), which is never older.
func olderApps(apps []ideApp, current string) []ideApp {
	if len(apps) < 2 {
		return nil
	}
	newest := apps[0]
	for _, a := range apps[1:] {
		if compareVersions(a.version, newest.version) > 0 {
			newest = a
		}
	}
	var res []ideApp
	for _, a := range apps {
		if a.path != newest.path && a.path != current {
			res = append(res, a)
		}
	}
	return res
}

// scanOldApps reports Xcode and Android Studio copies older than the newest
// one installed, in /Applications and ~/Applications.
func scanOldApps(procs ProcessIndex) []*Item {
	current := ""
	if out, err := gitx.Run("", nil, "xcode-select", "-p"); err == nil {
		if i := strings.Index(out, ".app/"); i >= 0 {
			current = out[:i+len(".app")]
		}
	}
	families := []struct{ glob, label string }{
		{"Xcode*.app", "Xcode"},
		{"Android Studio*.app", "Android Studio"},
	}
	var items []*Item
	for _, f := range families {
		var apps []ideApp
		for _, dir := range []string{"/Applications", filepath.Join(home(), "Applications")} {
			found, _ := filepath.Glob(filepath.Join(dir, f.glob))
			for _, a := range found {
				apps = append(apps, ideApp{path: a, version: appVersion(a)})
			}
		}
		for _, a := range olderApps(apps, current) {
			path := a.path
			verdict, reason := Review, f.label+" "+a.version+", older than another copy installed"
			if by := procs.inside(path); by != "" {
				verdict, reason = Keep, "running ("+by+")"
			}
			items = append(items, &Item{
				Category: CatToolchain, Name: filepath.Base(path) + " " + a.version, Path: path, Verdict: verdict, Reason: reason,
				remove: func() error { return os.RemoveAll(path) },
			})
		}
	}
	return items
}
