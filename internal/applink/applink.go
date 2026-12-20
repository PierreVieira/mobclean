// Package applink is how mobclean mcp reaches the Mac app: a Unix socket the
// app listens on, and the file where the app keeps the agents it knows. The
// contract is docs/agent-socket.md.
//
// The socket only carries questions. No message approves anything: the app
// scans the items again, the user decides there, and the app removes them.
package applink

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
)

const (
	// SocketName and SettingsName are files of mobclean's data folder.
	SocketName   = "agents.sock"
	SettingsName = "agents.json"

	settingsVersion = 1
	maxSettings     = 1 << 20
)

// App is the mobclean.app a command is inside of.
type App struct {
	// Path is the bundle: /Applications/mobclean.app.
	Path string

	mu sync.Mutex
	// checked is the last process found to be this app.
	checked string
}

// Around returns the app the executable is the helper of, or nil for a command
// installed on its own (Homebrew's formula, go install). Links are followed, as
// Homebrew's cask and the app's own switch link the helper onto the PATH.
func Around(executable string) *App {
	real, err := filepath.EvalSymlinks(executable)
	if err != nil {
		return nil
	}
	bundle, ok := strings.CutSuffix(real, "/Contents/Helpers/mobclean")
	if !ok || !strings.HasSuffix(bundle, ".app") {
		return nil
	}
	a := &App{Path: bundle}
	if st, err := os.Stat(a.executable()); err != nil || !st.Mode().IsRegular() {
		return nil
	}
	return a
}

// executable is the app's own program.
func (a *App) executable() string { return filepath.Join(a.Path, "Contents", "MacOS", "mobclean") }

// A Connection is one agent the user connected in the app.
type Connection struct {
	// ID is what --agent says.
	ID string `json:"id"`
	// Name is what the app calls it, such as Claude Code.
	Name string `json:"name"`
}

// Settings is what the app tells the server, through a file rather than the
// socket: it holds with the app closed too. Only the app writes it.
type Settings struct {
	Version     int          `json:"version"`
	Connections []Connection `json:"connections"`
	Scan        ScanSettings `json:"scan"`
}

// ScanSettings are the app's choices a scan follows when the agent names no folder.
type ScanSettings struct {
	// Folders hold repositories; they can start with ~/.
	Folders        []string `json:"folders"`
	DevicePrefixes []string `json:"device_prefixes"`
}

// Knows tells whether the user connected this agent.
func (s Settings) Knows(id string) bool {
	return slices.ContainsFunc(s.Connections, func(c Connection) bool { return c.ID == id })
}

// ReadSettings reads the app's file in dir. A missing one is an app that has
// connected nobody yet; one that can't be read is an error, so nobody is let in
// because of it.
func ReadSettings(dir string) (Settings, error) {
	f, err := os.Open(filepath.Join(dir, SettingsName))
	if errors.Is(err, fs.ErrNotExist) {
		return Settings{Version: settingsVersion}, nil
	}
	if err != nil {
		return Settings{}, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, maxSettings+1))
	if err != nil {
		return Settings{}, err
	}
	if len(b) > maxSettings {
		return Settings{}, fmt.Errorf("%s is too large", SettingsName)
	}
	var s Settings
	if err := json.Unmarshal(b, &s); err != nil {
		return Settings{}, fmt.Errorf("%s: %w", SettingsName, err)
	}
	if s.Version != settingsVersion {
		return Settings{}, fmt.Errorf("%s has version %d, and this mobclean reads %d", SettingsName, s.Version, settingsVersion)
	}
	return s, nil
}
