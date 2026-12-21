package applink

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
)

// OpenedForAgent is the argument the app gets when a request opens it: it then
// shows no window, and its notification says why it opened. It decides nothing.
const OpenedForAgent = "--opened-for-agent"

// open opens this very bundle, whatever other copies there are, and leaves the
// program in front where it is.
func (a *App) open(ctx context.Context) error {
	cmd := exec.CommandContext(ctx, "/usr/bin/open", openArgs(a.Path)...)
	cmd.Env = openEnv(os.Environ())
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("%w: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// openArgs: a path, never a name or a bundle id, which could find another copy.
func openArgs(bundle string) []string {
	return []string{"-g", "-a", bundle, "--args", OpenedForAgent}
}

// openEnv is what the app gets of the agent's environment, as open hands it on.
// The app outlives the agent, so it gets what a launch from the Finder has, and
// the data folder, where this command looks for its socket.
func openEnv(env []string) []string {
	out := []string{"PATH=/usr/bin:/bin:/usr/sbin:/sbin"}
	for _, kv := range env {
		switch name, _, _ := strings.Cut(kv, "="); name {
		case "HOME", "USER", "LOGNAME", "TMPDIR", "SHELL", "LANG", "MOBCLEAN_HOME":
			out = append(out, kv)
		}
	}
	return out
}
