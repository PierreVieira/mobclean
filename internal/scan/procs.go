package scan

import (
	"context"
	"fmt"
	"github.com/PierreVieira/mobclean/internal/gitx"
	"strings"
)

// ProcessIndex knows which processes work where, so nothing in use is removed.
type ProcessIndex struct {
	cwds     []procCwd
	commands []string
	psOK     bool      // the command lines could be read
	exes     []procCwd // cwd holds the executable path
	exesOK   bool      // the executables could be read
}

type procCwd struct {
	pid, name, cwd string
}

func loadProcesses(ctx context.Context) ProcessIndex {
	var idx ProcessIndex
	if out, err := gitx.RunContext(ctx, "", 0, "lsof", "-a", "-d", "cwd", "-F", "pcn"); err == nil || out != "" {
		idx.cwds = parseLsofCwds(out)
	}
	if out, err := gitx.RunContext(ctx, "", 0, "ps", "-axo", "command="); err == nil {
		idx.commands = strings.Split(out, "\n")
		idx.psOK = true
	}
	if out, err := gitx.RunContext(ctx, "", 0, "ps", "-axo", "pid=,comm="); err == nil {
		idx.exes = parsePsExes(out)
		idx.exesOK = true
	}
	return idx
}

// parseLsofCwds reads `lsof -F pcn` output: p<pid>, c<command>, n<path> lines.
func parseLsofCwds(out string) []procCwd {
	var res []procCwd
	var cur procCwd
	for _, line := range strings.Split(out, "\n") {
		if line == "" {
			continue
		}
		switch line[0] {
		case 'p':
			cur = procCwd{pid: line[1:]}
		case 'c':
			cur.name = line[1:]
		case 'n':
			cur.cwd = line[1:]
			res = append(res, cur)
		}
	}
	return res
}

// parsePsExes reads `ps -axo pid=,comm=`, where comm is the executable's path.
func parsePsExes(out string) []procCwd {
	var res []procCwd
	for _, line := range strings.Split(out, "\n") {
		pid, exe, ok := strings.Cut(strings.TrimSpace(line), " ")
		if ok {
			exe = strings.TrimSpace(exe)
			res = append(res, procCwd{pid: pid, name: exe[strings.LastIndex(exe, "/")+1:], cwd: exe})
		}
	}
	return res
}

// inside names a process working in dir, or an app built there and still running
// from it (an agent that launched the app to check a screen and left it open).
func (p ProcessIndex) inside(dir string) string {
	for _, c := range p.cwds {
		if c.cwd == dir || strings.HasPrefix(c.cwd, dir+"/") {
			return fmt.Sprintf("%s (pid %s)", c.name, c.pid)
		}
	}
	for _, c := range p.exes {
		if strings.HasPrefix(c.cwd, dir+"/") {
			return fmt.Sprintf("%s, an app running from its build (pid %s)", c.name, c.pid)
		}
	}
	return ""
}

// emulatorRunning tells whether an Android emulator runs this AVD.
func (p ProcessIndex) emulatorRunning(avd string) bool {
	for _, cmd := range p.commands {
		if !strings.Contains(cmd, "emulator") && !strings.Contains(cmd, "qemu") {
			continue
		}
		if strings.Contains(cmd, "-avd "+avd+" ") || strings.HasSuffix(cmd, "-avd "+avd) ||
			strings.Contains(cmd, "@"+avd+" ") || strings.HasSuffix(cmd, "@"+avd) {
			return true
		}
	}
	return false
}

// gradleRunning tells whether a Gradle process of this version runs: a
// wrapper distribution's path (gradle-<v>/lib/...) or a daemon's version
// argument (GradleDaemon <v>, for Homebrew or SDKMAN installs). known is false
// when the processes could not be listed.
func (p ProcessIndex) gradleRunning(version string) (running, known bool) {
	for _, cmd := range p.commands {
		if strings.Contains(cmd, "/gradle-"+version+"/") ||
			strings.HasSuffix(cmd, "GradleDaemon "+version) || strings.Contains(cmd, "GradleDaemon "+version+" ") {
			return true, p.psOK
		}
	}
	return false, p.psOK
}
