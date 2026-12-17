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
	for file, want := range map[string]string{
		"/Users/me/StudioProjects/app/gradle/wrapper/gradle-wrapper.properties":                                                 "/Users/me/StudioProjects/app",
		"/Volumes/Work/lib/android/gradle/wrapper/gradle-wrapper.properties":                                                    "/Volumes/Work/lib/android",
		"/Users/me/Library/Application Support/Google/AndroidStudio2026.2.3/plugins/x/gradle/wrapper/gradle-wrapper.properties": "",
		"/Users/me/Applications/PyCharm.app/Contents/plugins/x/gradle/wrapper/gradle-wrapper.properties":                        "",
		"/Users/me/web/build/ios/checkouts/sdk/android/gradle/wrapper/gradle-wrapper.properties":                                "",
		"/Users/me/web/node_modules/pkg/android/gradle/wrapper/gradle-wrapper.properties":                                       "",
		"/Users/me/app/gradle-wrapper.properties":                                                                               "",
	} {
		if got := projectOfWrapper(file, home); got != want {
			t.Errorf("%s -> %q, want %q", file, got, want)
		}
	}
}

func TestDecideGradleVersion(t *testing.T) {
	recent, old := 3*24*time.Hour, 60*24*time.Hour
	cases := []struct {
		name                string
		discovered, running bool
		sinceUse            time.Duration
		verdict             Verdict
		reason              string
	}{
		{"a running Gradle of that version is kept", true, true, old, Keep, "process is running"},
		{"with every project known, a recent run does not hold it", true, false, recent, Remove, "no project on this Mac"},
		{"without discovery a recent run asks for review", false, false, recent, Review, "last two weeks"},
		{"without discovery an old version goes", false, false, old, Remove, "no scanned repository"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v, reason := decideGradleVersion("9.8.2", "caches", c.discovered, c.running, c.sinceUse)
			if v != c.verdict || !strings.Contains(reason, c.reason) {
				t.Fatalf("got %s %q, want %s containing %q", v, reason, c.verdict, c.reason)
			}
		})
	}
}

func TestGradleRunning(t *testing.T) {
	p := ProcessIndex{commands: []string{
		"/usr/bin/java -cp /Users/me/.gradle/wrapper/dists/gradle-9.9.3-bin/abc/gradle-9.9.3/lib/gradle-daemon-main-9.9.3.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 9.9.3",
	}}
	if !p.gradleRunning("9.9.3") || p.gradleRunning("9.9") || p.gradleRunning("9.8.2") {
		t.Fatal("only the exact running version counts")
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

func TestGradleVersionsInUseCountsDiscoveredProjectsAndTheirWorktrees(t *testing.T) {
	scanned := t.TempDir()
	writeWrapper(t, scanned, "9.9.3")

	// A discovered repository whose worktree, on an older branch, pins another version.
	other := newRepo(t)
	writeWrapper(t, other, "9.9.0")
	mustGit(t, other, "add", ".")
	mustGit(t, other, "commit", "-q", "-m", "wrapper")
	wt := filepath.Join(filepath.Dir(other), "wt")
	mustGit(t, other, "worktree", "add", "-q", "-b", "old", wt)
	writeWrapper(t, wt, "9.8.0")

	used := gradleVersionsInUse([]string{scanned}, []string{other})
	want := map[string]bool{"9.9.3": true, "9.9.0": true, "9.8.0": true}
	if !reflect.DeepEqual(used, want) {
		t.Fatalf("got %v, want %v", used, want)
	}
}
