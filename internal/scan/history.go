package scan

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// DeviceConfig is what it takes to make a removed emulator or simulator
// again. Devices are not backed up (their disks are large and rebuilt from a
// system image), so this is all that is kept of one.
type DeviceConfig struct {
	Kind string `json:"kind"` // "android-emulator" or "ios-simulator"
	// Config is the emulator's whole config.ini: device profile, image, memory.
	Config map[string]string `json:"config,omitempty"`
	// DeviceType and Runtime are the simulator's simctl identifiers.
	DeviceType string `json:"device_type,omitempty"`
	Runtime    string `json:"runtime,omitempty"`
	// Recreate is a shell command that makes an empty device like it.
	Recreate string `json:"recreate"`
}

func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// avdConfig is the config of an emulator, read before it is removed.
func avdConfig(name, configIni string) *DeviceConfig {
	cfg := readIni(configIni)
	if len(cfg) == 0 {
		return nil
	}
	d := &DeviceConfig{Kind: "android-emulator", Config: cfg}
	// image.sysdir.1 is "system-images/android-36/google_apis_playstore/arm64-v8a/";
	// sdkmanager names it "system-images;android-36;google_apis_playstore;arm64-v8a".
	pkg := strings.ReplaceAll(strings.Trim(cfg["image.sysdir.1"], "/"), "/", ";")
	if pkg != "" {
		cmd := "sdkmanager " + shellQuote(pkg) + " && avdmanager create avd -n " + shellQuote(name) + " -k " + shellQuote(pkg)
		if dev := cfg["hw.device.name"]; dev != "" {
			cmd += " -d " + shellQuote(dev)
		}
		d.Recreate = cmd
	}
	return d
}

// simConfig is the config of a simulator, read before it is removed.
func simConfig(d simDevice) *DeviceConfig {
	if d.DeviceType == "" || d.Runtime == "" {
		return nil
	}
	return &DeviceConfig{
		Kind: "ios-simulator", DeviceType: d.DeviceType, Runtime: d.Runtime,
		Recreate: "xcrun simctl create " + shellQuote(d.Name) + " " + shellQuote(d.DeviceType) + " " + shellQuote(d.Runtime),
	}
}

func readIni(path string) map[string]string {
	f, err := os.Open(path)
	if err != nil {
		return nil
	}
	defer f.Close()
	out := map[string]string{}
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		if k, v, ok := strings.Cut(sc.Text(), "="); ok && strings.TrimSpace(k) != "" {
			out[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	return out
}

// HistoryRecord is one item clean removed.
type HistoryRecord struct {
	Time      time.Time     `json:"time"`
	ID        string        `json:"id"`
	Category  Category      `json:"category"`
	Name      string        `json:"name"`
	Path      string        `json:"path"`
	Bytes     int64         `json:"bytes"`
	BackupRef string        `json:"backup_ref,omitempty"`
	Device    *DeviceConfig `json:"device,omitempty"`
}

// HistoryPath is where clean keeps what it removed: one JSON record per line.
// MOBCLEAN_HOME moves it (tests, several setups).
func HistoryPath() string {
	if d := os.Getenv("MOBCLEAN_HOME"); d != "" {
		return filepath.Join(d, "history.jsonl")
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = filepath.Join(home(), ".config")
	}
	return filepath.Join(dir, "mobclean", "history.jsonl")
}

// AppendHistory records a removed item.
func AppendHistory(it *Item, now time.Time) error {
	path := HistoryPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	rec := HistoryRecord{Time: now, ID: it.ID, Category: it.Category, Name: it.Name, Path: it.Path,
		Bytes: it.Bytes, BackupRef: it.BackupRef, Device: it.Device}
	if err := json.NewEncoder(f).Encode(rec); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

// ReadHistory returns the records, newest first. A missing file is an empty
// history; a line that doesn't parse is skipped.
func ReadHistory() ([]HistoryRecord, error) {
	f, err := os.Open(HistoryPath())
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var recs []HistoryRecord
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		var r HistoryRecord
		if json.Unmarshal(sc.Bytes(), &r) == nil {
			recs = append(recs, r)
		}
	}
	sort.SliceStable(recs, func(i, j int) bool { return recs[i].Time.After(recs[j].Time) })
	return recs, sc.Err()
}
