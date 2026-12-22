package scan

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// The caches developer tools rebuild or download again. They are large and in
// use, so they are never REMOVE: a person decides (REVIEW), and one whose tool
// is running is kept. Only the folders named here are ever listed, never a
// tool's whole home folder.

// processState is what the process list says about the tool a cache belongs to.
type processState struct {
	// by names what is running, "" when nothing is.
	by string
	// known is false when the processes could not be listed.
	known bool
}

// gradleMarkers are in the command line of a Gradle wrapper, daemon or worker,
// and of a Kotlin daemon or compiler.
var gradleMarkers = []string{"GradleDaemon", "GradleWorkerMain", "GradleWrapperMain", "gradle-wrapper.jar",
	"-Dorg.gradle.appname", "org.gradle.launcher", "KotlinCompileDaemon", "org.jetbrains.kotlin.cli"}

// gradleBusy tells whether any Gradle or Kotlin process runs. Which version or
// cache it reads can't be told, so it keeps them all.
func (p ProcessIndex) gradleBusy() processState {
	for _, cmd := range p.commands {
		// Why: only Java processes, or a shell that merely mentions Gradle would count.
		if !strings.Contains(cmd, "/java ") && !strings.HasPrefix(cmd, "java ") {
			continue
		}
		for _, m := range gradleMarkers {
			if strings.Contains(cmd, m) {
				return processState{"a Gradle or Kotlin process is running (./gradlew --stop ends it)", p.psOK}
			}
		}
	}
	return processState{known: p.psOK}
}

// running tells whether a program with one of these executable names runs.
func (p ProcessIndex) running(names ...string) processState {
	for _, e := range p.exes {
		for _, n := range names {
			if e.name == n {
				return processState{n + " is running", true}
			}
		}
	}
	return processState{known: p.exesOK}
}

// xcodeBusy tells whether Xcode or a build of it runs.
func (p ProcessIndex) xcodeBusy() processState {
	return p.running("Xcode", "xcodebuild", "XCBBuildService", "SWBBuildService")
}

// npmBusy tells whether npm or npx runs.
func (p ProcessIndex) npmBusy() processState {
	for _, cmd := range p.commands {
		if strings.HasPrefix(cmd, "npm ") || strings.HasPrefix(cmd, "npx ") ||
			strings.Contains(cmd, "/npm-cli.js") || strings.Contains(cmd, "/npx-cli.js") {
			return processState{"npm is running", p.psOK}
		}
	}
	return processState{known: p.psOK}
}

// playwrightMarkers are in the command line of what launches Playwright's
// browsers: its test runner and its MCP server, running before any browser is.
var playwrightMarkers = []string{"@playwright/", "playwright-mcp", "/playwright/cli.js", "/.bin/playwright",
	"playwright test", "-m playwright", "/playwright/driver/"}

// playwrightBusy tells whether something that launches Playwright's browsers runs.
func (p ProcessIndex) playwrightBusy() processState {
	for _, cmd := range p.commands {
		for _, m := range playwrightMarkers {
			if strings.Contains(cmd, m) {
				return processState{"Playwright is running", p.psOK}
			}
		}
	}
	return processState{known: p.psOK}
}

// using names a process that runs from dir, works in it or names a file of it.
func (p ProcessIndex) using(dir string) processState {
	if by := p.inside(dir); by != "" {
		return processState{"in use by " + by, true}
	}
	for _, cmd := range p.commands {
		if strings.Contains(cmd, dir+"/") {
			return processState{"a running process uses it", true}
		}
	}
	return processState{known: p.psOK}
}

// decideCache is the verdict on a cache: kept while its tool runs, else left
// for review with what removing it costs.
func decideCache(code ReasonCode, cost string, states ...processState) (Verdict, ReasonCode, string) {
	known := true
	for _, s := range states {
		if s.by != "" {
			return Keep, CodeCacheInUse, s.by
		}
		known = known && s.known
	}
	if !known {
		return Review, CodeCacheProcsUnread, cost + "; the running processes could not be listed, so check nothing is using it"
	}
	return Review, code, cost
}

// cache is one folder to list.
type cache struct {
	path    string
	code    ReasonCode
	cost    string
	version string
	// lastUsed, when known.
	lastUsed time.Time
	// spare is a folder inside path that removal leaves.
	spare string
	busy  []processState
}

func (c cache) item(procs ProcessIndex) *Item {
	verdict, code, reason := decideCache(c.code, c.cost, append(c.busy, procs.using(c.path))...)
	path, spare := c.path, c.spare
	return &Item{
		Category: CatBuildCache, Name: strings.TrimPrefix(path, home()+"/"), Path: path,
		Verdict: verdict, ReasonCode: code, Reason: reason,
		Details:  Details{Version: c.version, LastUsed: timePtr(c.lastUsed)},
		spare:    spare,
		ByIDOnly: true,
		remove:   func() error { return removeSparing(path, spare) },
	}
}

// removeSparing removes path, or all it holds but the folder named spare.
func removeSparing(path, spare string) error {
	if spare == "" || !isDir(filepath.Join(path, spare)) {
		return os.RemoveAll(path)
	}
	entries, err := os.ReadDir(path)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if e.Name() != spare {
			if err := os.RemoveAll(filepath.Join(path, e.Name())); err != nil {
				return err
			}
		}
	}
	return nil
}

// isDir tells whether path is a folder itself, not a link to one.
func isDir(path string) bool {
	st, err := os.Lstat(path)
	return err == nil && st.IsDir()
}

// envDir is the folder the variable names when it is an absolute path other
// than the home folder, else def.
func envDir(env, def string) string {
	if d := os.Getenv(env); filepath.IsAbs(d) && filepath.Clean(d) != filepath.Clean(home()) && filepath.Clean(d) != "/" {
		return filepath.Clean(d)
	}
	return def
}

// scanBuildCaches lists the developer caches. taken are the paths already
// listed, such as the folders of Gradle versions no project uses.
func scanBuildCaches(procs ProcessIndex, taken []*Item) []*Item {
	listed := map[string]bool{}
	for _, it := range taken {
		listed[it.Path] = true
	}
	var caches []cache
	caches = append(caches, gradleCaches(procs)...)
	caches = append(caches, konanCaches(procs)...)
	caches = append(caches, ideCaches(procs)...)
	caches = append(caches, goCache(procs)...)
	caches = append(caches, npmCaches(procs)...)
	caches = append(caches, playwrightBrowsers(procs)...)
	caches = append(caches, swiftPMCache(procs)...)
	var items []*Item
	for _, c := range caches {
		if !listed[c.path] && isDir(c.path) {
			items = append(items, c.item(procs))
		}
	}
	return items
}

var gradleVersionDir = regexp.MustCompile(`^\d+\.\d+`)

// gradleHome is Gradle's folder, for every scanner that reads it.
func gradleHome() string { return envDir("GRADLE_USER_HOME", filepath.Join(home(), ".gradle")) }

func gradleCaches(procs ProcessIndex) []cache {
	root := gradleHome()
	busy := []processState{procs.gradleBusy()}
	res := []cache{
		{path: filepath.Join(root, "caches", "build-cache-1"), code: CodeGradleBuildCache, busy: busy,
			cost: "Gradle's build cache (the next builds are slower)"},
		{path: filepath.Join(root, "caches", "modules-2"), code: CodeGradleDependencies, busy: busy,
			cost: "dependencies Gradle downloaded (downloaded again; one since deleted from its repository does not come back)"},
		{path: filepath.Join(root, "jdks"), code: CodeGradleJDKs, busy: busy,
			cost: "JDKs Gradle downloaded (downloaded again when a build asks for one)"},
	}
	last := gradleLastUse(root)
	entries, _ := os.ReadDir(filepath.Join(root, "caches"))
	for _, e := range entries {
		if gradleVersionDir.MatchString(e.Name()) {
			res = append(res, cache{path: filepath.Join(root, "caches", e.Name()), code: CodeGradleVersionCache, busy: busy,
				version: e.Name(), lastUsed: last[e.Name()],
				cost: "caches of Gradle " + e.Name() + " (the next build with it is slow)"})
		}
	}
	return res
}

// konanVersion matches what comes before the version in a compiler's folder name:
// the system and the processor. A version can have a hyphen: "2.2.0-Beta1".
var konanVersion = regexp.MustCompile(`^kotlin-native-prebuilt-[a-z]+-[a-z0-9_]+-`)

func konanCaches(procs ProcessIndex) []cache {
	root := envDir("KONAN_DATA_DIR", filepath.Join(home(), ".konan"))
	busy := []processState{procs.gradleBusy()}
	// Why: any of its compilers may be reading the shared dependencies.
	if s := procs.using(root); s.by != "" {
		busy = append(busy, s)
	}
	res := []cache{{path: filepath.Join(root, "dependencies"), code: CodeKonanDependencies, busy: busy,
		cost: "LLVM and other tools Kotlin/Native downloaded (downloaded again by the next native build)"}}
	found, _ := filepath.Glob(filepath.Join(root, "kotlin-native-prebuilt-*"))
	for _, dir := range found {
		name := filepath.Base(dir)
		version := konanVersion.ReplaceAllString(name, "")
		res = append(res, cache{path: dir, code: CodeKonanToolchain, busy: busy, version: version,
			lastUsed: newestChange(dir, filepath.Join(dir, "klib", "cache")),
			cost:     "Kotlin/Native " + version + " compiler and its caches (downloaded again by a project of that version)"})
	}
	return res
}

// newestChange is the newest change of the folders and of what they hold directly.
func newestChange(dirs ...string) time.Time {
	var newest time.Time
	for _, dir := range dirs {
		if st, err := os.Stat(dir); err == nil && st.ModTime().After(newest) {
			newest = st.ModTime()
		}
		entries, _ := os.ReadDir(dir)
		for _, e := range entries {
			if info, err := e.Info(); err == nil && info.ModTime().After(newest) {
				newest = info.ModTime()
			}
		}
	}
	return newest
}

// jetbrainsDir is an IDE's folder in Library/Caches/JetBrains: "IntelliJIdea2026.2".
var jetbrainsDir = regexp.MustCompile(`^([A-Za-z]+?)(\d{4}\.\d+(?:\.\d+)*)$`)

// ideExecutables are the executable names of the IDEs, by their folder's product.
var ideExecutables = map[string]string{
	"IntelliJIdea": "idea", "IdeaIC": "idea", "AndroidStudio": "studio", "AndroidStudioPreview": "studio",
	"PyCharm": "pycharm", "PyCharmCE": "pycharm", "WebStorm": "webstorm", "CLion": "clion", "GoLand": "goland",
	"PhpStorm": "phpstorm", "RubyMine": "rubymine", "Rider": "rider", "DataGrip": "datagrip", "RustRover": "rustrover", "DataSpell": "dataspell", "Aqua": "aqua", "Writerside": "writerside",
}

// ide tells whether an IDE with this executable runs that uses the cache folder.
// Several versions can be installed, so each running one is asked which folder
// is its own; one that can't say keeps them all.
func (p ProcessIndex) ide(exe, folder string) processState {
	for _, e := range p.exes {
		if e.name != exe {
			continue
		}
		if own := ideDataDir(e.cwd); own == "" || own == folder {
			return processState{exe + " is running", true}
		}
	}
	return processState{known: p.exesOK}
}

// ideDataDir reads, from the app of an IDE's executable (X.app/Contents/MacOS/idea),
// the name of its folders in Library: "IntelliJIdea2026.2". "" when it can't.
func ideDataDir(exe string) string {
	data, err := os.ReadFile(filepath.Join(filepath.Dir(exe), "..", "Resources", "product-info.json"))
	if err != nil {
		return ""
	}
	var info struct {
		DataDirectoryName string `json:"dataDirectoryName"`
	}
	if json.Unmarshal(data, &info) != nil {
		return ""
	}
	return info.DataDirectoryName
}

// localHistory is where an IDE keeps the earlier contents of the files edited
// in it, which may be the only copy of work never committed.
const localHistory = "LocalHistory"

// ideCaches are the caches of the JetBrains IDEs and of the Android Studio
// versions in use (older ones are listed as old toolchain versions).
func ideCaches(procs ProcessIndex) []cache {
	lib := filepath.Join(home(), "Library", "Caches")
	var res []cache
	add := func(dir, product, version string) {
		entries, err := os.ReadDir(dir)
		if err != nil || len(entries) == 0 || (len(entries) == 1 && entries[0].Name() == localHistory) {
			return
		}
		// Why: an IDE this table does not know could be running unnoticed.
		exe := ideExecutables[product]
		if exe == "" {
			return
		}
		res = append(res, cache{path: dir, code: CodeIDECache, busy: []processState{procs.ide(exe, filepath.Base(dir))},
			version: version, spare: localHistory,
			cost: "indexes and caches of " + product + " " + version + " (it indexes again; its local history is kept)"})
	}
	entries, _ := os.ReadDir(filepath.Join(lib, "JetBrains"))
	for _, e := range entries {
		if m := jetbrainsDir.FindStringSubmatch(e.Name()); m != nil {
			add(filepath.Join(lib, "JetBrains", e.Name()), m[1], m[2])
		}
	}
	entries, _ = os.ReadDir(filepath.Join(lib, "Google"))
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	stale := map[string]bool{}
	for _, n := range staleStudioDirs(names) {
		stale[n] = true
	}
	for _, n := range names {
		if m := studioDir.FindStringSubmatch(n); m != nil && !stale[n] {
			add(filepath.Join(lib, "Google", n), m[1], m[2])
		}
	}
	return res
}

func goCache(procs ProcessIndex) []cache {
	dir := envDir("GOCACHE", filepath.Join(home(), "Library", "Caches", "go-build"))
	// Why: GOCACHE can name any folder, and any folder can hold a README.
	if !isGoCache(dir) {
		return nil
	}
	return []cache{{path: dir, code: CodeGoBuildCache, busy: []processState{procs.running("go")},
		cost: "Go's build cache (the next builds are slower)"}}
}

// goCacheMark is in the README go writes into its build cache.
const goCacheMark = "cached build artifacts from the Go build system"

func isGoCache(dir string) bool {
	f, err := os.Open(filepath.Join(dir, "README"))
	if err != nil {
		return false
	}
	defer f.Close()
	head := make([]byte, 512)
	n, _ := io.ReadFull(f, head)
	return strings.Contains(string(head[:n]), goCacheMark)
}

func npmCaches(procs ProcessIndex) []cache {
	root := envDir("npm_config_cache", filepath.Join(home(), ".npm"))
	busy := []processState{procs.npmBusy()}
	return []cache{
		{path: filepath.Join(root, "_cacache"), code: CodeNPMCache, busy: busy,
			cost: "packages npm downloaded (downloaded again when installed)"},
		{path: filepath.Join(root, "_npx"), code: CodeNPMCache, busy: busy,
			cost: "packages npx runs, such as MCP servers (downloaded again on their next run)"},
	}
}

var playwrightDir = regexp.MustCompile(`^(chromium|chromium_headless_shell|firefox|webkit|ffmpeg)-(\d+)$`)

func playwrightBrowsers(procs ProcessIndex) []cache {
	root := envDir("PLAYWRIGHT_BROWSERS_PATH", filepath.Join(home(), "Library", "Caches", "ms-playwright"))
	entries, _ := os.ReadDir(root)
	var res []cache
	for _, e := range entries {
		if m := playwrightDir.FindStringSubmatch(e.Name()); m != nil {
			res = append(res, cache{path: filepath.Join(root, e.Name()), code: CodePlaywrightBrowser, version: m[2],
				busy: []processState{procs.playwrightBusy()},
				cost: "a browser Playwright downloaded (run playwright install to get it back)"})
		}
	}
	return res
}

func swiftPMCache(procs ProcessIndex) []cache {
	return []cache{{path: filepath.Join(home(), "Library", "Caches", "org.swift.swiftpm"), code: CodeSwiftPMCache,
		busy: []processState{procs.xcodeBusy(), procs.running("swift", "swift-build", "swift-package", "swift-test", "swift-run")},
		cost: "Swift packages downloaded (downloaded again by the next build)"}}
}
