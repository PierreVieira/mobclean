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
func scanToolchain(repos []string, procs ProcessIndex, opts Options, now time.Time) []*Item {
	var items []*Item
	items = append(items, scanStudioVersions()...)
	items = append(items, scanSystemImages()...)
	var discovered []string
	if !opts.NoDiscover {
		discovered = discoverGradleProjects()
	}
	items = append(items, scanGradleVersions(repos, discovered, procs, now)...)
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
		reason  string
	}{
		{filepath.Join(lib, "Caches", "Google"), Remove, "cache of an Android Studio version you upgraded from"},
		{filepath.Join(lib, "Logs", "Google"), Remove, "logs of an Android Studio version you upgraded from"},
		{filepath.Join(lib, "Application Support", "Google"), Review, "settings and plugins of an Android Studio version you upgraded from (the newer version imported them)"},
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
				Verdict: p.verdict, Reason: p.reason,
				remove: func() error { return os.RemoveAll(path) },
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

// scanSystemImages reports SDK system images no AVD is built on.
func scanSystemImages() []*Item {
	used := map[string]bool{}
	configs, _ := filepath.Glob(filepath.Join(avdHome(), "*.avd", "config.ini"))
	for _, c := range configs {
		if v := iniValue(c, "image.sysdir.1"); v != "" {
			used[filepath.Clean(v)] = true
		}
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
			Category: CatToolchain, Name: rel, Path: img, Verdict: Review,
			Reason: "Android system image no emulator uses (the next emulator on it downloads it again)",
			remove: func() error { return os.RemoveAll(img) },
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

// projectOfWrapper is the project folder of a .../gradle/wrapper/gradle-wrapper.properties
// file, or "" for wrappers that are not a project someone builds: inside an
// app bundle, ~/Library (IDE plugins), a build output or node_modules.
func projectOfWrapper(file, home string) string {
	const suffix = "/gradle/wrapper/gradle-wrapper.properties"
	if !strings.HasSuffix(file, suffix) || strings.HasPrefix(file, filepath.Join(home, "Library")+"/") {
		return ""
	}
	for _, part := range strings.Split(file, "/") {
		if strings.HasSuffix(part, ".app") || part == "build" || part == "node_modules" {
			return ""
		}
	}
	return strings.TrimSuffix(file, suffix)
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
	var dirs []string
	for _, line := range strings.Split(out, "\n") {
		if d := projectOfWrapper(strings.TrimSpace(line), home()); d != "" {
			dirs = append(dirs, d)
		}
	}
	return dirs
}

// gradleVersionsInUse reads the wrapper version of every scanned repository and
// discovered project, and of each of their worktrees (Spotlight skips the
// hidden folders agents put worktrees in, and an old branch may pin another
// version).
func gradleVersionsInUse(repos, discovered []string) map[string]bool {
	used := map[string]bool{}
	seen := map[string]bool{}
	for _, root := range append(append([]string{}, repos...), discovered...) {
		dirs := []string{root}
		if _, err := os.Stat(filepath.Join(root, ".git")); err == nil {
			if out, err := gitx.Git(root, "worktree", "list", "--porcelain"); err == nil {
				for _, wt := range parseWorktrees(out) {
					dirs = append(dirs, wt.Path)
				}
			}
		}
		for _, d := range dirs {
			if seen[d] {
				continue
			}
			seen[d] = true
			data, err := os.ReadFile(filepath.Join(d, "gradle", "wrapper", "gradle-wrapper.properties"))
			if err != nil {
				continue
			}
			if m := wrapperVersion.FindStringSubmatch(string(data)); m != nil {
				used[m[1]] = true
			}
		}
	}
	return used
}

// scanGradleVersions reports per-version Gradle folders (caches/<v>, daemon/<v>,
// wrapper/dists/gradle-<v>-*) of versions no project uses. Shared caches
// (modules-2, build-cache-1, jars-9) are left alone.
func scanGradleVersions(repos, discovered []string, procs ProcessIndex, now time.Time) []*Item {
	used := gradleVersionsInUse(repos, discovered)
	if len(used) == 0 {
		// Why: without one known version in use, every version would look stale.
		return nil
	}
	gh := os.Getenv("GRADLE_USER_HOME")
	if gh == "" {
		gh = filepath.Join(home(), ".gradle")
	}
	versionDir := regexp.MustCompile(`^\d+\.\d+`)
	var items []*Item
	lastUsed := gradleLastUse(gh)
	add := func(path, version, what string) {
		if used[version] {
			return
		}
		verdict, reason := decideGradleVersion(version, what, len(discovered) > 0, procs.gradleRunning(version), now.Sub(lastUsed[version]))
		items = append(items, &Item{
			Category: CatToolchain, Name: strings.TrimPrefix(path, home()+"/"), Path: path,
			Verdict: verdict, Reason: reason,
			remove: func() error { return os.RemoveAll(path) },
		})
	}
	for _, sub := range []string{"caches", "daemon"} {
		entries, _ := os.ReadDir(filepath.Join(gh, sub))
		for _, e := range entries {
			if e.IsDir() && versionDir.MatchString(e.Name()) {
				add(filepath.Join(gh, sub, e.Name()), e.Name(), sub)
			}
		}
	}
	dists, _ := filepath.Glob(filepath.Join(gh, "wrapper", "dists", "gradle-*"))
	distName := regexp.MustCompile(`^gradle-(.+)-(?:bin|all)$`)
	for _, d := range dists {
		if m := distName.FindStringSubmatch(filepath.Base(d)); m != nil {
			add(d, m[1], "distribution")
		}
	}
	return items
}

// decideGradleVersion is the verdict on the folders of a Gradle version no
// known project uses. Removing them costs a download and a slower first build.
func decideGradleVersion(version, what string, discovered, running bool, sinceUse time.Duration) (Verdict, string) {
	prefix := "Gradle " + version + " " + what + "; "
	switch {
	case running:
		return Keep, prefix + "a Gradle " + version + " process is running"
	case discovered:
		// Why: Spotlight saw every project on the Mac, so a recent run was a
		// project that moved on to another version, or one that is gone.
		return Remove, prefix + "no project on this Mac uses that version"
	case sinceUse < recentGradleUse:
		return Review, prefix + "no scanned repository uses that version, but it ran in the last two weeks (a project not scanned?)"
	default:
		return Remove, prefix + "no scanned repository uses that version"
	}
}
