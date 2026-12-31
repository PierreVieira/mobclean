package scan

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"
)

// cacheHome makes a home folder with the files, and no variable that moves a cache.
func cacheHome(t *testing.T, files ...string) string {
	t.Helper()
	h := filepath.Join(t.TempDir(), "home")
	t.Setenv("HOME", h)
	for _, env := range []string{"GRADLE_USER_HOME", "KONAN_DATA_DIR", "GOCACHE", "npm_config_cache", "PLAYWRIGHT_BROWSERS_PATH"} {
		t.Setenv(env, "")
	}
	for _, f := range files {
		p := filepath.Join(h, f)
		content := "x"
		if strings.HasSuffix(f, "go-build/README") {
			content = "This directory holds cached build artifacts from the Go build system."
		}
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return h
}

func idleProcs() ProcessIndex { return ProcessIndex{psOK: true, exesOK: true} }

func byName(t *testing.T, items []*Item) map[string]*Item {
	t.Helper()
	res := map[string]*Item{}
	for _, it := range items {
		checkCodeVerdict(t, it.Verdict, it.ReasonCode)
		res[it.Name] = it
	}
	return res
}

var everyCache = []string{
	".gradle/caches/build-cache-1/a", ".gradle/caches/modules-2/a", ".gradle/caches/9.9.3/a", ".gradle/jdks/a",
	".gradle/gradle.properties", ".gradle/caches/journal-1/a",
	".konan/dependencies/a", ".konan/kotlin-native-prebuilt-macos-aarch64-2.5.0/a",
	"Library/Caches/JetBrains/IntelliJIdea2026.2/index/a", "Library/Caches/JetBrains/IntelliJIdea2026.2/LocalHistory/a",
	"Library/Caches/JetBrains/Toolbox/a",
	"Library/Caches/Google/AndroidStudio2026.1/a", "Library/Caches/Google/AndroidStudio2026.2/a", "Library/Caches/Google/Chrome/a",
	"Library/Caches/go-build/README",
	".npm/_cacache/a", ".npm/_npx/a", ".npm/_logs/a",
	"Library/Caches/ms-playwright/chromium-1200/a", "Library/Caches/ms-playwright/.links/a",
	"Library/Caches/org.swift.swiftpm/a",
}

func TestBuildCachesAreOnlyTheNamedFoldersAndForReview(t *testing.T) {
	h := cacheHome(t, everyCache...)
	items := scanBuildCaches(idleProcs(), nil)
	var names []string
	for name, it := range byName(t, items) {
		names = append(names, name)
		if it.Verdict != Review || it.Category != CatBuildCache {
			t.Errorf("%s: %s %s", name, it.Verdict, it.Category)
		}
		if !strings.HasPrefix(it.Path, h+"/") {
			t.Errorf("%s is outside the home", it.Path)
		}
	}
	sort.Strings(names)
	want := []string{
		".gradle/caches/9.9.3", ".gradle/caches/build-cache-1", ".gradle/caches/modules-2", ".gradle/jdks",
		".konan/dependencies", ".konan/kotlin-native-prebuilt-macos-aarch64-2.5.0",
		".npm/_cacache", ".npm/_npx",
		"Library/Caches/Google/AndroidStudio2026.2", "Library/Caches/JetBrains/IntelliJIdea2026.2",
		"Library/Caches/go-build", "Library/Caches/ms-playwright/chromium-1200", "Library/Caches/org.swift.swiftpm",
	}
	if strings.Join(names, "\n") != strings.Join(want, "\n") {
		t.Fatalf("got\n%s", strings.Join(names, "\n"))
	}
}

func TestBuildCachesOfARunningToolAreKept(t *testing.T) {
	h := cacheHome(t, everyCache...)
	procs := idleProcs()
	procs.commands = []string{
		"/jdk/bin/java -cp x org.gradle.launcher.daemon.bootstrap.GradleDaemon 9.9.3",
		"npm exec some-mcp-server",
		h + "/Library/Caches/ms-playwright/chromium-1200/chrome --headless",
	}
	procs.exes = []procCwd{{pid: "1", name: "idea", cwd: "/Applications/IDEA.app/Contents/MacOS/idea"},
		{pid: "2", name: "go", cwd: "/usr/local/go/bin/go"}, {pid: "3", name: "Xcode", cwd: "/Applications/Xcode.app/Contents/MacOS/Xcode"}}
	got := byName(t, scanBuildCaches(procs, nil))
	for _, name := range []string{".gradle/caches/9.9.3", ".gradle/caches/build-cache-1", ".gradle/jdks",
		".konan/dependencies", ".konan/kotlin-native-prebuilt-macos-aarch64-2.5.0", ".npm/_cacache", ".npm/_npx",
		"Library/Caches/JetBrains/IntelliJIdea2026.2", "Library/Caches/go-build",
		"Library/Caches/ms-playwright/chromium-1200", "Library/Caches/org.swift.swiftpm"} {
		if it := got[name]; it.Verdict != Keep || it.ReasonCode != CodeCacheInUse {
			t.Errorf("%s: %s %s", name, it.Verdict, it.ReasonCode)
		}
	}
	// Android Studio is not running.
	if it := got["Library/Caches/Google/AndroidStudio2026.2"]; it.Verdict != Review {
		t.Errorf("Android Studio: %s", it.ReasonCode)
	}
}

func TestAShellNamingGradleKeepsNothing(t *testing.T) {
	procs := idleProcs()
	procs.commands = []string{"/bin/zsh -c grep GradleDaemon log"}
	if s := procs.gradleBusy(); s.by != "" {
		t.Fatal(s.by)
	}
}

func TestBuildCachesSayWhenProcessesCannotBeRead(t *testing.T) {
	cacheHome(t, everyCache...)
	for name, it := range byName(t, scanBuildCaches(ProcessIndex{}, nil)) {
		// A browser is known only by its own path, which also needs the processes.
		if it.Verdict != Review || it.ReasonCode != CodeCacheProcsUnread {
			t.Errorf("%s: %s %s", name, it.Verdict, it.ReasonCode)
		}
	}
}

func TestBuildCachesLeaveWhatIsAlreadyListed(t *testing.T) {
	h := cacheHome(t, ".gradle/caches/8.1/a")
	taken := []*Item{{Path: filepath.Join(h, ".gradle", "caches", "8.1")}}
	if items := scanBuildCaches(idleProcs(), taken); len(items) != 0 {
		t.Fatalf("listed again: %s", items[0].Name)
	}
}

func TestAGoCacheThatIsNotOneIsLeftAlone(t *testing.T) {
	h := cacheHome(t, "work/a")
	t.Setenv("GOCACHE", filepath.Join(h, "work"))
	if items := scanBuildCaches(idleProcs(), nil); len(items) != 0 {
		t.Fatalf("listed %s", items[0].Name)
	}
}

func TestRemovingIDECachesKeepsTheLocalHistory(t *testing.T) {
	const ide = "Library/Caches/JetBrains/IntelliJIdea2026.2"
	h := cacheHome(t, ide+"/index/a", ide+"/LocalHistory/a")
	items := scanBuildCaches(idleProcs(), nil)
	if len(items) != 1 {
		t.Fatalf("%d items", len(items))
	}
	with := freedTogether(measureUsage(context.Background(), items[0].Path, "", nil))
	without := freedTogether(measureUsage(context.Background(), items[0].Path, items[0].spare, nil))
	if without >= with {
		t.Errorf("the local history is counted: %d, %d", without, with)
	}
	if err := items[0].Delete(); err != nil {
		t.Fatal(err)
	}
	if !fileExists(filepath.Join(h, ide, "LocalHistory", "a")) || fileExists(filepath.Join(h, ide, "index")) {
		t.Fatal("removal must leave the local history and nothing else")
	}
	// What is left is not listed again.
	if items := scanBuildCaches(idleProcs(), nil); len(items) != 0 {
		t.Fatal("listed with only its local history")
	}
}

func TestLiveDerivedData(t *testing.T) {
	needsPlutil(t)
	const dd = "Library/Developer/Xcode/DerivedData/"
	h := cacheHome(t, "p/App.xcodeproj", dd+"ModuleCache.noindex/a", dd+"Other/a")
	plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>WorkspacePath</key><string>` +
		filepath.Join(h, "p", "App.xcodeproj") + `</string></dict></plist>`
	cacheHomeFile := filepath.Join(h, dd, "App-abc", "info.plist")
	if err := os.MkdirAll(filepath.Dir(cacheHomeFile), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cacheHomeFile, []byte(plist), 0o644); err != nil {
		t.Fatal(err)
	}
	got := byName(t, scanDerivedData(idleProcs()))
	if len(got) != 2 || got["App-abc"].ReasonCode != CodeDerivedDataLive || got["ModuleCache.noindex"].ReasonCode != CodeDerivedDataShared {
		t.Fatalf("got %v", got)
	}
	busy := idleProcs()
	busy.exes = []procCwd{{pid: "1", name: "xcodebuild", cwd: "/usr/bin/xcodebuild"}}
	got = byName(t, scanDerivedData(busy))
	if got["App-abc"].Verdict != Keep || got["ModuleCache.noindex"].Verdict != Keep {
		t.Fatal("Xcode running must keep both")
	}
}

func TestDerivedDataAnAppRunsFromIsKept(t *testing.T) {
	const dd = "Library/Developer/Xcode/DerivedData/"
	h := cacheHome(t, dd+"ModuleCache.noindex/a")
	procs := idleProcs()
	procs.exes = []procCwd{{pid: "1", name: "tool", cwd: filepath.Join(h, dd, "ModuleCache.noindex", "tool")}}
	got := byName(t, scanDerivedData(procs))
	if it := got["ModuleCache.noindex"]; it.Verdict != Keep || it.ReasonCode != CodeCacheInUse {
		t.Fatalf("%s %s", it.Verdict, it.ReasonCode)
	}
}

func TestSwiftTestKeepsTheSwiftPMCache(t *testing.T) {
	cacheHome(t, "Library/Caches/org.swift.swiftpm/a")
	for _, exe := range []string{"swift-test", "swift-run"} {
		procs := idleProcs()
		procs.exes = []procCwd{{pid: "1", name: exe, cwd: "/usr/bin/" + exe}}
		if items := scanBuildCaches(procs, nil); len(items) != 1 || items[0].Verdict != Keep {
			t.Errorf("%s does not keep it", exe)
		}
	}
}

func TestAnUnknownIDEIsNotListed(t *testing.T) {
	cacheHome(t, "Library/Caches/JetBrains/SomethingNew2026.2/index/a")
	if items := scanBuildCaches(idleProcs(), nil); len(items) != 0 {
		t.Fatalf("listed %s", items[0].Name)
	}
}

func TestPreReleaseKonanVersion(t *testing.T) {
	cacheHome(t, ".konan/kotlin-native-prebuilt-macos-aarch64-2.2.0-Beta1/a")
	items := scanBuildCaches(idleProcs(), nil)
	if len(items) != 1 || items[0].Details.Version != "2.2.0-Beta1" {
		t.Fatalf("got %+v", items)
	}
}

func TestTheHomeFolderIsNeverACache(t *testing.T) {
	h := cacheHome(t)
	t.Setenv("HOME", h+"/")
	t.Setenv("GOCACHE", h)
	if d := envDir("GOCACHE", "def"); d != "def" {
		t.Fatal(d)
	}
}

func TestNewestDeviceSupportIsForReview(t *testing.T) {
	const dir = "Library/Developer/Xcode/iOS DeviceSupport/"
	h := cacheHome(t, dir+"iPhone15,4 27.2 (24B1)/a", dir+"iPhone15,4 27.1 (24A1)/a")
	got := byName(t, scanDeviceSupport(filepath.Join(h, "Library", "Developer", "Xcode"), idleProcs()))
	if got["iOS DeviceSupport/iPhone15,4 27.2 (24B1)"].ReasonCode != CodeDeviceSupportNewest ||
		got["iOS DeviceSupport/iPhone15,4 27.1 (24A1)"].ReasonCode != CodeDeviceSupportOld {
		t.Fatalf("got %v", got)
	}
}

// needsPlutil skips what reads an info.plist where there is no plutil: Linux CI.
func needsPlutil(t *testing.T) {
	t.Helper()
	if _, err := exec.LookPath("plutil"); err != nil {
		t.Skip("plutil is macOS only")
	}
}

func TestIncludeReviewLeavesTheCaches(t *testing.T) {
	cacheHome(t, everyCache...)
	items := scanBuildCaches(idleProcs(), nil)
	if targets, _ := Select(items, nil, true); len(targets) != 0 {
		t.Fatalf("--include-review takes %s", targets[0].Name)
	}
	items[0].ID = "a"
	if targets, _ := Select(items, []Target{{ID: "a"}}, false); len(targets) != 1 {
		t.Fatal("naming it must remove it")
	}
}

func TestAGoneProjectsBuildAnAppRunsFromIsKept(t *testing.T) {
	needsPlutil(t)
	const dd = "Library/Developer/Xcode/DerivedData/App-abc/"
	h := cacheHome(t, dd+"a")
	plist := `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>WorkspacePath</key><string>` +
		filepath.Join(h, "gone", "App.xcodeproj") + `</string></dict></plist>`
	if err := os.WriteFile(filepath.Join(h, dd, "info.plist"), []byte(plist), 0o644); err != nil {
		t.Fatal(err)
	}
	if it := byName(t, scanDerivedData(idleProcs()))["App-abc"]; it.Verdict != Remove || it.ByIDOnly {
		t.Fatalf("%s %v", it.Verdict, it.ByIDOnly)
	}
	procs := idleProcs()
	procs.exes = []procCwd{{pid: "1", name: "App", cwd: filepath.Join(h, dd, "Build", "App")}}
	if it := byName(t, scanDerivedData(procs))["App-abc"]; it.Verdict != Keep || it.ReasonCode != CodeCacheInUse {
		t.Fatalf("%s %s", it.Verdict, it.ReasonCode)
	}
}

func TestPlaywrightRunningKeepsItsBrowsers(t *testing.T) {
	cacheHome(t, "Library/Caches/ms-playwright/chromium-1200/a")
	procs := idleProcs()
	procs.commands = []string{"npm exec @playwright/mcp@latest"}
	if items := scanBuildCaches(procs, nil); len(items) != 1 || items[0].Verdict != Keep {
		t.Fatal("its browser must be kept")
	}
}

func TestAReadmeDoesNotMakeAGoCache(t *testing.T) {
	h := cacheHome(t, "work/README")
	t.Setenv("GOCACHE", filepath.Join(h, "work"))
	if items := scanBuildCaches(idleProcs(), nil); len(items) != 0 {
		t.Fatalf("listed %s", items[0].Name)
	}
}

func TestOldDeviceSupportWithNoModelIsNotListed(t *testing.T) {
	h := cacheHome(t, "Library/Developer/Xcode/iOS DeviceSupport/17.2 (21C62)/a")
	if items := scanDeviceSupport(filepath.Join(h, "Library", "Developer", "Xcode"), idleProcs()); len(items) != 0 {
		t.Fatalf("listed %s", items[0].Name)
	}
}

func TestOnlyTheRunningIDEVersionKeepsItsCache(t *testing.T) {
	const caches, app = "Library/Caches/JetBrains/", "Applications/IDEA.app/Contents/"
	h := cacheHome(t, caches+"IntelliJIdea2025.1/a", caches+"IntelliJIdea2026.2/a", app+"MacOS/idea", app+"Resources/product-info.json")
	info := filepath.Join(h, app, "Resources", "product-info.json")
	procs := idleProcs()
	procs.exes = []procCwd{{pid: "1", name: "idea", cwd: filepath.Join(h, app, "MacOS", "idea")}}
	verdicts := func() (old, current Verdict) {
		got := byName(t, scanBuildCaches(procs, nil))
		return got[caches+"IntelliJIdea2025.1"].Verdict, got[caches+"IntelliJIdea2026.2"].Verdict
	}
	// Until the app says which folder is its own, both are kept.
	if old, current := verdicts(); old != Keep || current != Keep {
		t.Fatal(old, current)
	}
	if err := os.WriteFile(info, []byte(`{"dataDirectoryName":"IntelliJIdea2026.2"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if old, current := verdicts(); old != Review || current != Keep {
		t.Fatal(old, current)
	}
	// A second one that can't be asked keeps them all again.
	procs.exes = append(procs.exes, procCwd{pid: "2", name: "idea", cwd: "/gone/IDEA.app/Contents/MacOS/idea"})
	if old, _ := verdicts(); old != Keep {
		t.Fatal(old)
	}
}
