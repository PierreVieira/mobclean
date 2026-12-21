package scan

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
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
	// Recreate is the mobclean command that makes an empty device like it,
	// from its history record.
	Recreate string `json:"recreate"`
	// Manual does the same without mobclean or its history: the image and
	// profile only for an emulator.
	Manual string `json:"manual,omitempty"`
	// Note says what Recreate does not bring back, or what it needs first.
	Note string `json:"note,omitempty"`
}

// sysdirPackage turns an image folder, "system-images/android-36/google_apis_playstore/arm64-v8a/",
// into its sdkmanager package, "system-images;android-36;google_apis_playstore;arm64-v8a".
func sysdirPackage(sysdir string) string {
	return strings.ReplaceAll(strings.Trim(sysdir, "/"), "/", ";")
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
	if pkg := sysdirPackage(cfg["image.sysdir.1"]); pkg != "" {
		cmd := "sdkmanager " + shellQuote(pkg) + " && avdmanager create avd -n " + shellQuote(name) + " -k " + shellQuote(pkg)
		if dev := cfg["hw.device.name"]; dev != "" {
			cmd += " -d " + shellQuote(dev)
		}
		d.Manual = cmd
		d.Note = "mobclean recreate brings it back empty with every setting of config; it needs its system image installed."
	}
	return d
}

// simConfig is the config of a simulator, read before it is removed.
func simConfig(d simDevice) *DeviceConfig {
	if d.DeviceType == "" || d.Runtime == "" {
		return nil
	}
	c := &DeviceConfig{
		Kind: "ios-simulator", DeviceType: d.DeviceType, Runtime: d.Runtime,
		Manual: "xcrun simctl create " + shellQuote(d.Name) + " " + shellQuote(d.DeviceType) + " " + shellQuote(d.Runtime),
	}
	if !d.IsAvailable {
		c.Note = "Its runtime is not installed; install it first (Xcode > Settings > Components)."
	}
	return c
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

// HistoryRecord is one item clean removed, a device recreate made again, or an
// agent's request that removed nothing.
type HistoryRecord struct {
	Time time.Time `json:"time"`
	// Event is EventRemoved, EventRecreated, EventRestored, EventDenied or
	// EventExpired (records before 0.7.0 have none: removed).
	Event     string        `json:"event"`
	ID        string        `json:"id"`
	Category  Category      `json:"category"`
	Name      string        `json:"name"`
	Path      string        `json:"path"`
	Bytes     int64         `json:"bytes"`
	BackupRef string        `json:"backup_ref,omitempty"`
	Device    *DeviceConfig `json:"device,omitempty"`
	// Repo and Branch are a worktree's or branch's repository and branch, for
	// restore (records before 1.0 have neither).
	Repo   string `json:"repo,omitempty"`
	Branch string `json:"branch,omitempty"`
	// Head is the commit a worktree was on, so restore can bring it back
	// after clean deleted its branch.
	Head string `json:"head,omitempty"`
	// ReasonCode and Details are why a branch went, as the scan said it.
	ReasonCode ReasonCode `json:"reason_code,omitempty"`
	Details    *Details   `json:"details,omitempty"`
	// GitConfig is a deleted branch's settings (its upstream), as key=value,
	// which restore puts back.
	GitConfig []string `json:"git_config,omitempty"`
	// Agent is the connection, as set up in mobclean, of the AI agent that asked
	// for this; empty when none did. Approved is the decision the user approved,
	// when the caller of clean stated it.
	Agent    string    `json:"agent,omitempty"`
	Approved *Approval `json:"approved,omitempty"`
	// Request is the agent's request this was a part of, when the caller said so.
	Request *AgentRequest `json:"request,omitempty"`
	// Action is what a denied or expired request asked for, ActionRestore or
	// ActionRecreate; empty when it asked to remove.
	Action string `json:"action,omitempty"`
	// Items are what a denied or expired request asked to remove. ID is then the
	// request's, and Category, Name and Path are empty.
	Items []RequestedItem `json:"items,omitempty"`
	// Restorable is whether a deleted branch's saved commit is still there.
	// Nil when its repository could not be read. Read from git when the history is shown (MarkRestorable), never stored.
	Restorable *bool `json:"restorable,omitempty"`
}

// DataDir is mobclean's folder. MOBCLEAN_HOME moves it (tests, several setups).
// Without a home folder there is no stable place for it, so callers get an error
// instead of a relative path.
func DataDir() (string, error) {
	if d := os.Getenv("MOBCLEAN_HOME"); d != "" {
		return d, nil
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", fmt.Errorf("no place for mobclean's files: %w (set MOBCLEAN_HOME)", err)
	}
	return filepath.Join(dir, "mobclean"), nil
}

// HistoryPath is where clean keeps what it removed: one JSON record per line.
func HistoryPath() (string, error) {
	dir, err := DataDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "history.jsonl"), nil
}

// AppendHistory records a removed item.
func AppendHistory(it *Item, now time.Time) error { return appendRecord(it, EventRemoved, now) }

func appendRecord(it *Item, event string, now time.Time) error {
	rec := HistoryRecord{Time: JSONTime(now), Event: event, ID: it.ID, Category: it.Category, Name: it.Name, Path: it.Path,
		Bytes: it.Bytes, BackupRef: it.BackupRef, Device: it.Device, Agent: it.agent, Approved: it.approved, Request: it.request}
	if it.Category == CatWorktree {
		rec.Repo, rec.Branch, rec.Head = it.repo, it.Details.Branch, it.head
	}
	if it.Category == CatBranch {
		rec.Repo, rec.Branch, rec.Head = it.repo, it.Name, it.head
		if event == EventRemoved {
			d := it.Details
			rec.ReasonCode, rec.Details, rec.GitConfig = it.ReasonCode, &d, it.gitConfig
		}
	}
	return writeRecord(rec)
}

// writeRecord adds one line to the history.
func writeRecord(rec HistoryRecord) error {
	path, err := HistoryPath()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	if err := json.NewEncoder(f).Encode(rec); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

// ReadHistory returns the records, newest first. A missing file is an empty
// history; a line that doesn't parse, however long, is skipped.
func ReadHistory() ([]HistoryRecord, error) {
	path, err := HistoryPath()
	if err != nil {
		return nil, err
	}
	f, err := os.Open(path)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var recs []HistoryRecord
	r := bufio.NewReader(f)
	for {
		line, err := r.ReadBytes('\n')
		var rec HistoryRecord
		if len(line) > 0 && json.Unmarshal(line, &rec) == nil {
			if rec.Event == "" {
				rec.Event = EventRemoved
			}
			recs = append(recs, rec)
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return recs, err
		}
	}
	// Why: newest first, and within one second (times are whole seconds) the
	// later line first; then times as every reader takes them.
	for i, j := 0, len(recs)-1; i < j; i, j = i+1, j-1 {
		recs[i], recs[j] = recs[j], recs[i]
	}
	sort.SliceStable(recs, func(i, j int) bool { return recs[i].Time.After(recs[j].Time) })
	for i := range recs {
		recs[i].Time = JSONTime(recs[i].Time)
	}
	return recs, nil
}
