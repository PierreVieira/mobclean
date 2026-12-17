package scan

import (
	"bufio"
	"encoding/json"
	"github.com/PierreVieira/mobclean/internal/gitx"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

func slugOfPath(p string) string { return slug(filepath.Base(p)) }

func home() string {
	h, _ := os.UserHomeDir()
	return h
}

// avdHome follows the emulator's own lookup order.
func avdHome() string {
	if d := os.Getenv("ANDROID_AVD_HOME"); d != "" {
		return d
	}
	if d := os.Getenv("ANDROID_USER_HOME"); d != "" {
		return filepath.Join(d, "avd")
	}
	return filepath.Join(home(), ".android", "avd")
}

// scanAVDs reports Android emulators made for a task (BiblePlanner_<task>, ...).
func scanAVDs(tasks TaskIndex, procs ProcessIndex, opts Options) []*Item {
	dir := avdHome()
	inis, _ := filepath.Glob(filepath.Join(dir, "*.ini"))
	var items []*Item
	for _, ini := range inis {
		name := strings.TrimSuffix(filepath.Base(ini), ".ini")
		avdPath := iniValue(ini, "path")
		if avdPath == "" {
			avdPath = filepath.Join(dir, name+".avd")
		}
		slugs := deviceTaskSlugs(name, opts.DevicePrefixes)
		prefixed := len(opts.DevicePrefixes) > 0 && len(slugs) > 0
		task := tasks.find(slugs)
		verdict, reason := decideDevice(task, procs.emulatorRunning(name), prefixed)
		if task == nil && !prefixed && !opts.All {
			continue
		}
		items = append(items, &Item{
			Category: CatAVD, Name: name, Path: avdPath, Verdict: verdict, Reason: reason,
			Device: avdConfig(name, filepath.Join(avdPath, "config.ini")),
			remove: func() error {
				if err := os.RemoveAll(avdPath); err != nil {
					return err
				}
				return os.Remove(ini)
			},
		})
	}
	return items
}

func iniValue(path, key string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		k, v, ok := strings.Cut(sc.Text(), "=")
		if ok && strings.TrimSpace(k) == key {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

type simDevice struct {
	UDID        string `json:"udid"`
	Name        string `json:"name"`
	State       string `json:"state"`
	IsAvailable bool   `json:"isAvailable"`
	Error       string `json:"availabilityError"`
	DataPath    string `json:"dataPath"`
	// DataPathSize and LastUsedAt are missing on older Xcode versions.
	DataPathSize int64  `json:"dataPathSize"`
	LastUsedAt   string `json:"lastUsedAt"`
	DeviceType   string `json:"deviceTypeIdentifier"`
	// Runtime is the key simctl lists the device under.
	Runtime string `json:"-"`
}

func parseSimctl(out string) []simDevice {
	var parsed struct {
		Devices map[string][]simDevice `json:"devices"`
	}
	if json.Unmarshal([]byte(out), &parsed) != nil {
		return nil
	}
	// Why: non-nil even when empty, so nil only means simctl could not be read.
	res := []simDevice{}
	for runtime, devs := range parsed.Devices {
		for _, d := range devs {
			d.Runtime = runtime
			res = append(res, d)
		}
	}
	sort.Slice(res, func(i, j int) bool { return res[i].Name < res[j].Name })
	return res
}

// loadSimulators lists every simulator; nil when simctl cannot be read.
func loadSimulators() []simDevice {
	if !gitx.HasCommand("xcrun") {
		return nil
	}
	out, err := gitx.Run("", nil, "xcrun", "simctl", "list", "devices", "--json")
	if err != nil {
		return nil
	}
	return parseSimctl(out)
}

// scanSimulators reports simulators whose runtime is gone, simulators made for
// a task and simulators nobody booted for a long time.
func scanSimulators(sims []simDevice, tasks TaskIndex, opts Options, now time.Time) []*Item {
	var items []*Item
	for _, d := range sims {
		var verdict Verdict
		var reason string
		slugs := deviceTaskSlugs(d.Name, opts.DevicePrefixes)
		prefixed := len(opts.DevicePrefixes) > 0 && len(slugs) > 0
		task := tasks.find(slugs)
		switch {
		case !d.IsAvailable:
			// Why: an unmounted runtime image also reports this, and it can come back;
			// deleting a simulator is final, so a person decides.
			verdict, reason = Review, "unavailable ("+d.Error+"); reinstalling its runtime would bring it back"
		case task != nil || prefixed:
			verdict, reason = decideDevice(task, d.State == "Booted", prefixed)
		default:
			var include bool
			verdict, reason, include = decideIdleSimulator(d, now, opts.SimIdle)
			if !include && !opts.All {
				continue
			}
		}
		dir := filepath.Dir(d.DataPath)
		if d.DataPath == "" {
			dir = filepath.Join(home(), "Library", "Developer", "CoreSimulator", "Devices", d.UDID)
		}
		udid := d.UDID
		items = append(items, &Item{
			Category: CatSimulator, Name: d.Name, Path: dir, Bytes: d.DataPathSize, Verdict: verdict, Reason: reason,
			Device: simConfig(d),
			remove: func() error { _, err := gitx.Run("", nil, "xcrun", "simctl", "delete", udid); return err },
		})
	}
	return items
}

// scanDerivedData reports DerivedData folders whose project no longer exists,
// which is what removed worktrees leave behind in Xcode's shared folder.
func scanDerivedData(opts Options) []*Item {
	root := filepath.Join(home(), "Library", "Developer", "Xcode", "DerivedData")
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	var items []*Item
	for _, e := range entries {
		dir := filepath.Join(root, e.Name())
		plist := filepath.Join(dir, "info.plist")
		if _, err := os.Stat(plist); err != nil {
			continue
		}
		ws, err := gitx.Run("", nil, "plutil", "-extract", "WorkspacePath", "raw", "-o", "-", plist)
		if err != nil || ws == "" {
			continue
		}
		verdict, reason := Keep, "project still exists"
		if _, err := os.Stat(ws); os.IsNotExist(err) {
			verdict, reason = Remove, "its project is gone: "+ws
		} else if !opts.All {
			continue
		}
		items = append(items, &Item{
			Category: CatDerivedData, Name: e.Name(), Path: dir, Verdict: verdict, Reason: reason,
			remove: func() error { return os.RemoveAll(dir) },
		})
	}
	return items
}

// scanAgentData reports what AI agents keep outside repositories that is large
// and rarely needed again. It is always left for review.
func scanAgentData() []*Item {
	h := home()
	known := []struct{ path, reason string }{
		{filepath.Join(h, ".gemini", "antigravity", "browser_recordings"), "Antigravity's recordings of its browser sessions"},
	}
	backups, _ := filepath.Glob(filepath.Join(h, ".gemini", "antigravity-backup*"))
	for _, b := range backups {
		known = append(known, struct{ path, reason string }{b, "an old Antigravity backup"})
	}
	var items []*Item
	for _, k := range known {
		if _, err := os.Stat(k.path); err != nil {
			continue
		}
		p := k.path
		items = append(items, &Item{
			Category: CatAgentData, Name: strings.TrimPrefix(p, h+"/"), Path: p, Verdict: Review, Reason: k.reason,
			remove: func() error { return os.RemoveAll(p) },
		})
	}
	return items
}
