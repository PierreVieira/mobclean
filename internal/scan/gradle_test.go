package scan

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestProjectOfWrapper(t *testing.T) {
	const home = "/Users/me"
	const w = "/gradle/wrapper/gradle-wrapper.properties"
	// Only the Flutter app below has a build file next to its build output.
	exists := func(p string) bool { return p == "/Users/me/web/pubspec.yaml" }
	for file, want := range map[string]string{
		"/Users/me/StudioProjects/app" + w:                               "/Users/me/StudioProjects/app",
		"/Volumes/Work/lib/android" + w:                                  "/Volumes/Work/lib/android",
		"/Users/me/build/myapp" + w:                                      "/Users/me/build/myapp",
		"/Users/me/code/com.example.app" + w:                             "/Users/me/code/com.example.app",
		"/Users/me/Library/Mobile Documents/com~apple~CloudDocs/app" + w: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/app",
		"/Users/me/Library/CloudStorage/Dropbox/app" + w:                 "/Users/me/Library/CloudStorage/Dropbox/app",
		"/Users/me/Library/Application Support/Google/AS/plugins/x" + w:  "",
		"/Users/me/Applications/PyCharm.app/Contents/plugins/x" + w:      "",
		"/Users/me/web/build/ios/checkouts/sdk/android" + w:              "",
		"/Users/me/web/node_modules/pkg/android" + w:                     "",
		"/Users/me/app/gradle-wrapper.properties":                        "",
	} {
		if got := projectOfWrapper(file, home, exists); got != want {
			t.Errorf("%s -> %q, want %q", file, got, want)
		}
	}
}

func TestDecideGradleVersion(t *testing.T) {
	day := 24 * time.Hour
	cases := []struct {
		name                       string
		discovered, running, known bool
		sinceUse                   time.Duration
		verdict                    Verdict
		reason                     string
		code                       ReasonCode
	}{
		{"a running Gradle of that version is kept", true, true, true, 60 * day, Keep, "process is running", CodeGradleRunning},
		{"unknown processes are not taken as none running", true, false, false, 60 * day, Review, "could not be listed", CodeGradleProcsUnread},
		{"with every indexed project known, a run days ago does not hold it", true, false, true, 5 * day, Remove, "no project on this Mac", CodeGradleUnused},
		{"a run in the last days asks for review even with discovery (an unplugged disk?)", true, false, true, day, Review, "last three days", CodeGradleRecentRun},
		{"without discovery a run in two weeks asks for review", false, false, true, 5 * day, Review, "last two weeks", CodeGradleRecentRun},
		{"without discovery an old version goes", false, false, true, 60 * day, Remove, "no scanned repository", CodeGradleUnused},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v, code, reason := decideGradleVersion("9.8.2", "caches", c.discovered, c.running, c.known, c.sinceUse)
			checkCodeVerdict(t, v, code)
			if v != c.verdict || code != c.code || !strings.Contains(reason, c.reason) {
				t.Fatalf("got %s %s %q, want %s %s containing %q", v, code, reason, c.verdict, c.code, c.reason)
			}
		})
	}
}

func TestGradleRunning(t *testing.T) {
	p := ProcessIndex{psOK: true, commands: []string{
		"/usr/bin/java -cp /Users/me/.gradle/wrapper/dists/gradle-9.9.3-bin/abc/gradle-9.9.3/lib/gradle-daemon-main-9.9.3.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 9.9.3",
		"/usr/bin/java -cp /opt/homebrew/Cellar/gradle/8.5/libexec/lib/gradle-launcher-8.5.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.5",
	}}
	for version, want := range map[string]bool{"9.9.3": true, "8.5": true, "9.9": false, "8.5.1": false, "9.8.2": false} {
		if running, known := p.gradleRunning(version); running != want || !known {
			t.Errorf("%s: running=%v known=%v, want %v", version, running, known, want)
		}
	}
	if _, known := (ProcessIndex{}).gradleRunning("9.9.3"); known {
		t.Error("without a process list nothing is known")
	}
}

func writeWrapper(t *testing.T, dir, version string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(dir, "gradle", "wrapper"), 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(dir, "gradle", "wrapper", "gradle-wrapper.properties"),
		`distributionUrl=https\://services.gradle.org/distributions/gradle-`+version+`-bin.zip`)
}

func TestGradleVersionsInUseReadsEveryWorktree(t *testing.T) {
	plain := t.TempDir()
	writeWrapper(t, plain, "9.9.3")

	// A repository whose worktree, on an older branch, pins another version.
	repo := newRepo(t)
	writeWrapper(t, repo, "9.9.0")
	mustGit(t, repo, "add", ".")
	mustGit(t, repo, "commit", "-q", "-m", "wrapper")
	wt := filepath.Join(filepath.Dir(repo), "wt")
	mustGit(t, repo, "worktree", "add", "-q", "-b", "old", wt)
	writeWrapper(t, wt, "9.8.0")

	// A Flutter-style repository: the Gradle project is in android/, below the root.
	flutter := newRepo(t)
	writeWrapper(t, filepath.Join(flutter, "android"), "8.14")
	mustGit(t, flutter, "add", ".")
	mustGit(t, flutter, "commit", "-q", "-m", "android")
	fwt := filepath.Join(filepath.Dir(flutter), "fwt")
	mustGit(t, flutter, "worktree", "add", "-q", "-b", "old", fwt)
	writeWrapper(t, filepath.Join(fwt, "android"), "8.9")

	used := gradleVersionsInUse([]string{plain, repo, repo, filepath.Join(flutter, "android")})
	want := map[string]bool{"9.9.3": true, "9.9.0": true, "9.8.0": true, "8.14": true, "8.9": true}
	if !reflect.DeepEqual(used, want) {
		t.Fatalf("got %v, want %v", used, want)
	}
}
