package scan

import (
	"github.com/PierreVieira/mobclean/internal/gitx"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// scanToolchain reports what Android Studio, the Android SDK and Gradle keep for
// versions nothing uses anymore. Only provably unused versions are listed; the
// live caches of the versions in use are never touched.
// note is told when Spotlight can't be asked for the projects on the Mac.
func scanToolchain(repos []string, procs ProcessIndex, opts Options, now time.Time, note func(Problem)) []*Item {
	var items []*Item
	items = append(items, scanStudioVersions()...)
	items = append(items, scanSystemImages()...)
	discover := func() []string {
		dirs := discoverGradleProjects()
		if len(dirs) == 0 && spotlightOff() {
			note(Problem{Code: ProblemSpotlightOff, Categories: []Category{CatToolchain},
				Message: "Spotlight indexing is off on the startup disk: only the scanned repositories count as using a Gradle version, so a version another project uses may be listed (turn it on with sudo mdutil -i on /)"})
		}
		return dirs
	}
	if opts.NoDiscover {
		discover = nil
	}
	items = append(items, scanGradleVersions(repos, discover, procs, now)...)
	return items
}

var studioDir = regexp.MustCompile(`^(AndroidStudio(?:Preview)?)(\d+(?:\.\d+)*)$`)

// compareVersions compares dotted numeric versions: 2026.2.3 > 2026.2.10 is false.
func compareVersions(a, b string) int {
	pa, pb := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < len(pa) || i < len(pb); i++ {
		var x, y int
		if i < len(pa) {
			x, _ = strconv.Atoi(strings.TrimFunc(pa[i], notDigit))
		}
		if i < len(pb) {
			y, _ = strconv.Atoi(strings.TrimFunc(pb[i], notDigit))
		}
		if x != y {
			if x < y {
				return -1
			}
			return 1
		}
	}
	return 0
}

// studioVersion is the version of an Android Studio folder name, "" for another name.
func studioVersion(name string) string {
	if m := studioDir.FindStringSubmatch(name); m != nil {
		return m[2]
	}
	return ""
}

func notDigit(r rune) bool { return r < '0' || r > '9' }

// staleStudioDirs returns, per family (stable, Preview), every version folder
// older than the newest one, which is the version in use.
func staleStudioDirs(names []string) []string {
	newest := map[string]string{}
	for _, n := range names {
		if m := studioDir.FindStringSubmatch(n); m != nil {
			if cur, ok := newest[m[1]]; !ok || compareVersions(m[2], cur) > 0 {
				newest[m[1]] = m[2]
			}
		}
	}
	var stale []string
	for _, n := range names {
		if m := studioDir.FindStringSubmatch(n); m != nil && m[2] != newest[m[1]] {
			stale = append(stale, n)
		}
	}
	sort.Strings(stale)
	return stale
}

func scanStudioVersions() []*Item {
	lib := filepath.Join(home(), "Library")
	places := []struct {
		dir     string
		verdict Verdict
		code    ReasonCode
		reason  string
	}{
		{filepath.Join(lib, "Caches", "Google"), Remove, CodeStudioOldCaches, "cache of an Android Studio version you upgraded from"},
		{filepath.Join(lib, "Logs", "Google"), Remove, CodeStudioOldLogs, "logs of an Android Studio version you upgraded from"},
		{filepath.Join(lib, "Application Support", "Google"), Review, CodeStudioOldSettings, "settings and plugins of an Android Studio version you upgraded from (the newer version imported them)"},
	}
	var items []*Item
	for _, p := range places {
		entries, err := os.ReadDir(p.dir)
		if err != nil {
			continue
		}
		var names []string
		for _, e := range entries {
			if e.IsDir() {
				names = append(names, e.Name())
			}
		}
		for _, n := range staleStudioDirs(names) {
			path := filepath.Join(p.dir, n)
			items = append(items, &Item{
				Category: CatToolchain, Name: strings.TrimPrefix(path, home()+"/"), Path: path,
				Verdict: p.verdict, ReasonCode: p.code, Reason: p.reason,
				Details: Details{Version: studioVersion(n)},
				remove:  func() error { return os.RemoveAll(path) },
			})
		}
	}
	return items
}

func sdkRoot() string {
	for _, env := range []string{"ANDROID_HOME", "ANDROID_SDK_ROOT"} {
		if d := os.Getenv(env); d != "" {
			return d
		}
	}
	return filepath.Join(home(), "Library", "Android", "sdk")
}

// avdHomes are the folders emulators may be in: the one the emulator uses
// now, and the default ones, which hold the emulators made before
// ANDROID_AVD_HOME or ANDROID_USER_HOME was set (or by another shell).
func avdHomes() []string {
	dirs := []string{avdHome()}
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

// scanSystemImages reports SDK system images no AVD is built on. With no AVD
// found at all it reports none: an SDK whose emulators live where mobclean
// does not look (an ANDROID_AVD_HOME set only in another shell) would have
// every image look unused.
func scanSystemImages() []*Item {
	used := map[string]bool{}
	avds := 0
	for _, dir := range avdHomes() {
		configs, _ := filepath.Glob(filepath.Join(dir, "*.avd", "config.ini"))
		avds += len(configs)
		for _, c := range configs {
			if v := iniValue(c, "image.sysdir.1"); v != "" {
				used[filepath.Clean(v)] = true
			}
		}
	}
	if avds == 0 {
		return nil
	}
	root := sdkRoot()
	// system-images/<api>/<tag>/<abi>
	images, _ := filepath.Glob(filepath.Join(root, "system-images", "*", "*", "*"))
	var items []*Item
	for _, img := range images {
		rel, _ := filepath.Rel(root, img)
		if st, err := os.Stat(img); err != nil || !st.IsDir() || used[filepath.Clean(rel)] {
			continue
		}
		items = append(items, &Item{
			Category: CatToolchain, Name: rel, Path: img, Verdict: Review, ReasonCode: CodeImageUnused,
			Details: Details{Version: strings.Split(rel, string(filepath.Separator))[1]},
			Reason:  "Android system image no emulator uses (the next emulator on it downloads it again)",
			remove:  func() error { return os.RemoveAll(img) },
		})
	}
	return items
}

const recentGradleUse = 14 * 24 * time.Hour

// gradleLastUse is, per version, the newest change in its caches, daemon folder
// (registry and logs are written on every build) or distribution.
func gradleLastUse(gradleHome string) map[string]time.Time {
	last := map[string]time.Time{}
	bump := func(version string, t time.Time) {
		if t.After(last[version]) {
			last[version] = t
		}
	}
	for _, sub := range []string{"caches", "daemon"} {
		entries, _ := os.ReadDir(filepath.Join(gradleHome, sub))
		for _, e := range entries {
			dir := filepath.Join(gradleHome, sub, e.Name())
			if st, err := os.Stat(dir); err == nil {
				bump(e.Name(), st.ModTime())
			}
			files, _ := os.ReadDir(dir)
			for _, f := range files {
				if info, err := f.Info(); err == nil {
					bump(e.Name(), info.ModTime())
				}
			}
		}
	}
	return last
}

var wrapperVersion = regexp.MustCompile(`gradle-([0-9][0-9A-Za-z.\-]*?)-(?:bin|all)\.zip`)

// buildFiles mark a folder as a project, so a "build" folder inside it is
// that project's output.
var buildFiles = []string{"build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "pubspec.yaml", "package.json"}

// projectOfWrapper is the project folder of a .../gradle/wrapper/gradle-wrapper.properties
// file, or "" for wrappers that are not a project someone builds: inside an
// app bundle, ~/Library (IDE plugins; iCloud Drive and cloud storage folders
// are kept), node_modules, or the build output of another project.
func projectOfWrapper(file, home string, exists func(string) bool) string {
	const suffix = "/gradle/wrapper/gradle-wrapper.properties"
	if !strings.HasSuffix(file, suffix) || strings.Contains(file, ".app/Contents/") {
		return ""
	}
	lib := filepath.Join(home, "Library") + "/"
	if strings.HasPrefix(file, lib) && !strings.HasPrefix(file, lib+"Mobile Documents/") && !strings.HasPrefix(file, lib+"CloudStorage/") {
		return ""
	}
	parts := strings.Split(file, "/")
	for i, part := range parts {
		if part == "node_modules" {
			return ""
		}
		if part == "build" && i > 0 {
			parent := strings.Join(parts[:i], "/")
			for _, f := range buildFiles {
				if exists(filepath.Join(parent, f)) {
					return ""
				}
			}
		}
	}
	return strings.TrimSuffix(file, suffix)
}

func fileExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

// discoverGradleProjects asks Spotlight for every Gradle wrapper on the Mac, so
// a version counts as used when any project uses it, not only a scanned one.
// Nil when Spotlight cannot answer (not macOS, indexing off).
func discoverGradleProjects() []string {
	if !gitx.HasCommand("mdfind") {
		return nil
	}
	out, err := gitx.Run("", nil, "mdfind", "kMDItemFSName == 'gradle-wrapper.properties'")
	if err != nil {
		return nil
	}
	h := home()
	var dirs []string
	for _, line := range strings.Split(out, "\n") {
		if d := projectOfWrapper(strings.TrimSpace(line), h, fileExists); d != "" {
			dirs = append(dirs, d)
		}
	}
	return dirs
}

// gradleVersionsInUse reads the wrapper version of every project and of the
// same folder in each worktree of its repository: Spotlight skips the hidden
// folders agents put worktrees in, and an old branch may pin another version.
// A project may sit below its repository's root (android/ of a Flutter app).
func gradleVersionsInUse(projects []string) map[string]bool {
	used := map[string]bool{}
	seen := map[string]bool{}
	listed := map[string][]string{} // repository root -> worktree roots
	read := func(d string) {
		if seen[d] {
			return
		}
		seen[d] = true
		data, err := os.ReadFile(filepath.Join(d, "gradle", "wrapper", "gradle-wrapper.properties"))
		if err != nil {
			return
		}
		if m := wrapperVersion.FindStringSubmatch(string(data)); m != nil {
			used[m[1]] = true
		}
	}
	for _, project := range projects {
		if seen[project] {
			continue
		}
		read(project)
		top, err := gitx.Git(project, "rev-parse", "--show-toplevel")
		if err != nil {
			continue
		}
		top = strings.TrimSpace(top)
		rel, err := filepath.Rel(top, project)
		if err != nil {
			continue
		}
		wts, ok := listed[top]
		if !ok {
			if out, err := gitx.Git(top, "worktree", "list", "--porcelain"); err == nil {
				for _, wt := range parseWorktrees(out) {
					wts = append(wts, wt.Path)
				}
			}
			listed[top] = wts
		}
		for _, wt := range wts {
			read(filepath.Join(wt, rel))
		}
	}
	return used
}

// scanGradleVersions reports per-version Gradle folders (caches/<v>, daemon/<v>,
// wrapper/dists/gradle-<v>-*) of versions no project uses. Shared caches
// (modules-2, build-cache-1, jars-9) are left alone. discover, when not nil,
// finds the projects beyond the scanned repositories; it only runs when a
// version is not used by a scanned one.
func scanGradleVersions(repos []string, discover func() []string, procs ProcessIndex, now time.Time) []*Item {
	gh := os.Getenv("GRADLE_USER_HOME")
	if gh == "" {
		gh = filepath.Join(home(), ".gradle")
	}
	type folder struct{ path, version, what string }
	var folders []folder
	versionDir := regexp.MustCompile(`^\d+\.\d+`)
	for _, sub := range []string{"caches", "daemon"} {
		entries, _ := os.ReadDir(filepath.Join(gh, sub))
		for _, e := range entries {
			if e.IsDir() && versionDir.MatchString(e.Name()) {
				folders = append(folders, folder{filepath.Join(gh, sub, e.Name()), e.Name(), sub})
			}
		}
	}
	dists, _ := filepath.Glob(filepath.Join(gh, "wrapper", "dists", "gradle-*"))
	distName := regexp.MustCompile(`^gradle-(.+)-(?:bin|all)$`)
	for _, d := range dists {
		if m := distName.FindStringSubmatch(filepath.Base(d)); m != nil {
			folders = append(folders, folder{d, m[1], "distribution"})
		}
	}

	used := gradleVersionsInUse(repos)
	discovered := false
	for _, f := range folders {
		if !used[f.version] && discover != nil {
			if projects := discover(); len(projects) > 0 {
				discovered = true
				for v := range gradleVersionsInUse(projects) {
					used[v] = true
				}
			}
			break
		}
	}
	if len(used) == 0 {
		// Why: without one known version in use, every version would look stale.
		return nil
	}
	lastUsed := gradleLastUse(gh)
	var items []*Item
	for _, f := range folders {
		if used[f.version] {
			continue
		}
		running, known := procs.gradleRunning(f.version)
		verdict, code, reason := decideGradleVersion(f.version, f.what, discovered, running, known, now.Sub(lastUsed[f.version]))
		path := f.path
		items = append(items, &Item{
			Category: CatToolchain, Name: strings.TrimPrefix(path, home()+"/"), Path: path,
			Verdict: verdict, ReasonCode: code, Reason: reason,
			Details: Details{Version: f.version, LastUsed: timePtr(lastUsed[f.version])},
			remove:  func() error { return os.RemoveAll(path) },
		})
	}
	return items
}

// recentGradleRun is how recently a version must have run, though no known
// project uses it, to be left for review: Spotlight does not see a disk that is
// unplugged or not indexed, nor hidden folders.
const recentGradleRun = 3 * 24 * time.Hour

// decideGradleVersion is the verdict on the folders of a Gradle version no
// known project uses. Removing them costs a download and a slower first build.
func decideGradleVersion(version, what string, discovered, running, psKnown bool, sinceUse time.Duration) (Verdict, ReasonCode, string) {
	prefix := "Gradle " + version + " " + what + "; "
	nobody := "no scanned repository uses that version"
	window, windowText, guess := recentGradleUse, "the last two weeks", "a project not scanned?"
	if discovered {
		nobody = "no project on this Mac uses that version"
		window, windowText, guess = recentGradleRun, "the last three days", "a project on a disk Spotlight does not index?"
	}
	switch {
	case running:
		return Keep, CodeGradleRunning, prefix + "a Gradle " + version + " process is running"
	case !psKnown:
		return Review, CodeGradleProcsUnread, prefix + nobody + ", but the running processes could not be listed"
	case sinceUse < window:
		return Review, CodeGradleRecentRun, prefix + nobody + ", but it ran in " + windowText + " (" + guess + ")"
	default:
		return Remove, CodeGradleUnused, prefix + nobody
	}
}
