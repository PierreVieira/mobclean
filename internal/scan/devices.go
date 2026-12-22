package scan

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"github.com/PierreVieira/mobclean/internal/gitx"
	"io"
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

// avdHomes are the folders emulators may be in, in the emulator's own lookup
// order: ANDROID_AVD_HOME, ANDROID_USER_HOME/avd, ~/.android/avd. The emulator
// uses the first; the others hold emulators made before a variable was set
// (or by a shell without it), and they count too.
func avdHomes() []string {
	var dirs []string
	if d := os.Getenv("ANDROID_AVD_HOME"); d != "" {
		dirs = append(dirs, d)
	}
	if d := os.Getenv("ANDROID_USER_HOME"); d != "" {
		dirs = append(dirs, filepath.Join(d, "avd"))
	}
	dirs = append(dirs, filepath.Join(home(), ".android", "avd"))
	var out []string
	seen := map[string]bool{}
	for _, d := range dirs {
		if !seen[d] {
			seen[d] = true
			out = append(out, d)
		}
	}
	return out
}

// avdHome is where the emulator looks first, and where recreate makes one.
func avdHome() string { return avdHomes()[0] }

// avdRef is one emulator: its <name>.ini and the folder its path= names.
type avdRef struct{ name, ini, path string }

// listAVDs finds the emulators of every AVD folder the way the emulator does,
// through <name>.ini and its path= (an AVD may live on another disk); a name
// found twice counts once, from the folder looked in first. os.ReadDir, not a
// glob: a folder name may hold [ or *.
func listAVDs() []avdRef {
	var out []avdRef
	seen := map[string]bool{}
	for _, dir := range avdHomes() {
		entries, _ := os.ReadDir(dir)
		for _, e := range entries {
			name, ok := strings.CutSuffix(e.Name(), ".ini")
			if !ok || e.IsDir() || seen[name] {
				continue
			}
			seen[name] = true
			ini := filepath.Join(dir, e.Name())
			path := iniValue(ini, "path")
			if path == "" {
				path = filepath.Join(dir, name+".avd")
			}
			out = append(out, avdRef{name, ini, path})
		}
	}
	return out
}

// scanAVDs reports Android emulators made for a task (BiblePlanner_<task>, ...).
func scanAVDs(tasks TaskIndex, procs ProcessIndex, opts Options) []*Item {
	var items []*Item
	for _, avd := range listAVDs() {
		name, ini, avdPath := avd.name, avd.ini, avd.path
		slugs := deviceTaskSlugs(name, opts.DevicePrefixes)
		prefixed := len(opts.DevicePrefixes) > 0 && len(slugs) > 0
		task := tasks.find(slugs)
		verdict, code, reason := decideDevice(task, procs.emulatorRunning(name), prefixed)
		verdict, code, reason = distrustVanished(verdict, code, reason, opts)
		if task == nil && !prefixed && !opts.All {
			continue
		}
		items = append(items, &Item{
			Category: CatAVD, Name: name, Path: avdPath, Verdict: verdict, ReasonCode: code, Reason: reason,
			Details: deviceDetails(task, newestFileTime(avdPath)), taskKey: taskKeyOf(task, slugs, prefixed),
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

// deviceDetails are the facts of an emulator or simulator: its task's PR,
// and when it was last used.
func deviceDetails(task *Task, lastUsed time.Time) Details {
	d := Details{LastUsed: timePtr(lastUsed)}
	if task != nil {
		d.PR = prDetails(task.PR)
	}
	return d
}

func simLastUsed(d simDevice) time.Time {
	t, _ := time.Parse(time.RFC3339, d.LastUsedAt)
	return t
}

// readPlist reads the top-level string and date values of a plist file with
// one plutil run (as XML: plutil's JSON can't hold dates).
func readPlist(path string) (map[string]string, error) {
	out, err := gitx.Run("", nil, "plutil", "-convert", "xml1", "-o", "-", path)
	if err != nil {
		return nil, err
	}
	return parsePlistXML(out)
}

// parsePlistXML reads the <key>/<string> and <key>/<date> pairs of a plist's
// top-level dict; nested values are skipped.
func parsePlistXML(doc string) (map[string]string, error) {
	dec := xml.NewDecoder(strings.NewReader(doc))
	values := map[string]string{}
	depth, key := 0, ""
	for {
		tok, err := dec.Token()
		if err == io.EOF {
			return values, nil
		}
		if err != nil {
			return nil, err
		}
		switch t := tok.(type) {
		case xml.StartElement:
			depth++
			// plist (1) > dict (2) > key, string, date (3)
			if depth != 3 {
				continue
			}
			var text string
			if err := dec.DecodeElement(&text, &t); err != nil {
				// Why: a nested dict or array is no text; skip it.
				key = ""
				depth--
				continue
			}
			depth--
			switch t.Name.Local {
			case "key":
				key = text
			case "string", "date":
				if key != "" {
					values[key] = text
				}
				key = ""
			default:
				key = ""
			}
		case xml.EndElement:
			depth--
		}
	}
}

func parseTime(s string) *time.Time {
	t, err := time.Parse(time.RFC3339, s)
	if err != nil {
		return nil
	}
	return timePtr(t)
}

func iniValue(path, key string) string { return readIni(path)[key] }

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
	sims, _ := readSimulators(nil)
	return sims
}

// readSimulators lists every simulator. nil, nil without xcrun (not a Mac,
// no developer tools); nil and why when simctl fails, such as when the Xcode
// license is not accepted.
func readSimulators(ctx context.Context) ([]simDevice, error) {
	if !gitx.HasCommand("xcrun") {
		return nil, nil
	}
	// Why: /usr/bin/xcrun is there on every Mac; with only the Command Line
	// Tools (xcode-select points outside an Xcode.app) there is no simctl, and
	// no simulator to miss. xcode-select answers even before the Xcode
	// license is accepted, unlike xcrun.
	if dev, err := gitx.RunContext(ctx, "", 0, "xcode-select", "-p"); err != nil || !strings.Contains(dev, ".app/") {
		return nil, nil
	}
	out, err := gitx.RunContext(ctx, "", 0, "xcrun", "simctl", "list", "devices", "--json")
	if err != nil {
		return nil, err
	}
	sims := parseSimctl(out)
	if sims == nil {
		return nil, fmt.Errorf("simctl printed a device list mobclean can't read")
	}
	return sims, nil
}

// scanSimulators reports simulators whose runtime is gone, simulators made for
// a task and simulators nobody booted for a long time.
func scanSimulators(sims []simDevice, tasks TaskIndex, opts Options, now time.Time) []*Item {
	var items []*Item
	for _, d := range sims {
		var verdict Verdict
		var code ReasonCode
		var reason string
		slugs := deviceTaskSlugs(d.Name, opts.DevicePrefixes)
		prefixed := len(opts.DevicePrefixes) > 0 && len(slugs) > 0
		task := tasks.find(slugs)
		switch {
		case !d.IsAvailable:
			// Why: an unmounted runtime image also reports this, and it can come back;
			// deleting a simulator is final, so a person decides.
			verdict, code, reason = Review, CodeSimUnavailable, "unavailable ("+d.Error+"); reinstalling its runtime would bring it back"
		case task != nil || prefixed:
			verdict, code, reason = decideDevice(task, d.State == "Booted", prefixed)
			verdict, code, reason = distrustVanished(verdict, code, reason, opts)
		default:
			var include bool
			verdict, code, reason, include = decideIdleSimulator(d, now, opts.SimIdle)
			if !include && !opts.All {
				continue
			}
		}
		dir := simDeviceDir(d)
		udid := d.UDID
		items = append(items, &Item{
			Category: CatSimulator, Name: d.Name, Path: dir, Bytes: d.DataPathSize, Verdict: verdict, ReasonCode: code, Reason: reason,
			Details: deviceDetails(task, simLastUsed(d)), taskKey: taskKeyOf(task, slugs, prefixed),
			Device: simConfig(d),
			remove: func() error { _, err := gitx.RunShielded("", nil, "xcrun", "simctl", "delete", udid); return err },
		})
	}
	return items
}

// scanDerivedData reports Xcode's DerivedData: the folders whose project no
// longer exists, which is what removed worktrees leave behind, those of
// projects still there, and the caches they share.
func scanDerivedData(procs ProcessIndex) []*Item {
	root := filepath.Join(home(), "Library", "Developer", "Xcode", "DerivedData")
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	busy := procs.xcodeBusy()
	var items []*Item
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		dir := filepath.Join(root, e.Name())
		info, err := readDerivedDataInfo(dir)
		ws := info["WorkspacePath"]
		var verdict Verdict
		var code ReasonCode
		var reason string
		byIDOnly := true
		// Why: an app or a tool can still run from a build with Xcode closed.
		used := func() processState { return procs.using(dir) }
		switch {
		case strings.HasSuffix(e.Name(), ".noindex"):
			verdict, code, reason = decideCache(CodeDerivedDataShared, "a cache all projects share (the next builds are slower)", busy, used())
		case err != nil || ws == "":
			continue
		default:
			if _, err := os.Stat(ws); os.IsNotExist(err) {
				byIDOnly = false
				verdict, code, reason = Remove, CodeProjectGone, "its project is gone: "+ws
				// Why: an app built in a worktree may still be open after its removal.
				if s := used(); s.by != "" {
					verdict, code, reason = Keep, CodeCacheInUse, s.by
				}
				break
			}
			verdict, code, reason = decideCache(CodeDerivedDataLive, "build output of a project that still exists (it is built and indexed again)", busy, used())
		}
		items = append(items, &Item{
			Category: CatDerivedData, Name: e.Name(), Path: dir, Verdict: verdict, ReasonCode: code, Reason: reason, ByIDOnly: byIDOnly,
			Details: Details{Project: ws, LastUsed: parseTime(info["LastAccessedDate"])},
			remove:  func() error { return os.RemoveAll(dir) },
		})
	}
	return items
}

// readDerivedDataInfo reads a DerivedData folder's info.plist.
func readDerivedDataInfo(dir string) (map[string]string, error) {
	plist := filepath.Join(dir, "info.plist")
	if _, err := os.Stat(plist); err != nil {
		return nil, err
	}
	return readPlist(plist)
}

// scanAgentData reports what AI agents keep outside repositories that is large
// and rarely needed again. It is always left for review.
func scanAgentData() []*Item {
	h := home()
	type agentData struct {
		path   string
		code   ReasonCode
		reason string
	}
	known := []agentData{
		{filepath.Join(h, ".gemini", "antigravity", "browser_recordings"), CodeAgentRecording, "Antigravity's recordings of its browser sessions"},
	}
	backups, _ := filepath.Glob(filepath.Join(h, ".gemini", "antigravity-backup*"))
	for _, b := range backups {
		known = append(known, agentData{b, CodeAgentBackup, "an old Antigravity backup"})
	}
	var items []*Item
	for _, k := range known {
		if _, err := os.Stat(k.path); err != nil {
			continue
		}
		p := k.path
		items = append(items, &Item{
			Category: CatAgentData, Name: strings.TrimPrefix(p, h+"/"), Path: p, Verdict: Review, ReasonCode: k.code, Reason: k.reason,
			remove: func() error { return os.RemoveAll(p) },
		})
	}
	return items
}

// simDeviceDir is a simulator's folder, as simctl reports it (it may live on
// another volume through a symlink), or the default place.
func simDeviceDir(d simDevice) string {
	if d.DataPath != "" {
		return filepath.Dir(d.DataPath)
	}
	return filepath.Join(home(), "Library", "Developer", "CoreSimulator", "Devices", d.UDID)
}
