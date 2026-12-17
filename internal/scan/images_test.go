package scan

import (
	"os"
	"path/filepath"
	"testing"
)

// imageWorld makes an SDK with two system images, a home folder and an
// empty AVD folder set by ANDROID_AVD_HOME.
func imageWorld(t *testing.T) (root, homeAVDs string) {
	t.Helper()
	root = t.TempDir()
	sdk := filepath.Join(root, "sdk")
	for _, img := range []string{"android-36/google_apis/arm64-v8a", "android-35/google_apis/arm64-v8a"} {
		if err := os.MkdirAll(filepath.Join(sdk, "system-images", img), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", filepath.Join(root, "home"))
	t.Setenv("ANDROID_HOME", sdk)
	t.Setenv("ANDROID_USER_HOME", "")
	t.Setenv("ANDROID_AVD_HOME", filepath.Join(root, "empty-avd"))
	return root, filepath.Join(root, "home", ".android", "avd")
}

// addAVD makes an emulator as avdmanager does: <dir>/<name>.ini pointing at
// its folder, which may be elsewhere, with config.ini (no image when sysdir
// is empty).
func addAVD(t *testing.T, dir, name, folder, sysdir string) {
	t.Helper()
	if err := os.MkdirAll(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	config := "hw.ramSize=2048\n"
	if sysdir != "" {
		config += "image.sysdir.1=" + sysdir + "\n"
	}
	writeFile(t, filepath.Join(folder, "config.ini"), config)
	writeFile(t, filepath.Join(dir, name+".ini"), "path="+folder+"\n")
}

func collect(list *[]Problem) func(Problem) { return func(p Problem) { *list = append(*list, p) } }

func TestNoImageIsUnusedWhenNoEmulatorIsFound(t *testing.T) {
	imageWorld(t)
	var probs []Problem
	// ANDROID_AVD_HOME points at an empty folder: every image would look
	// unused, so none is listed, and the scan says why.
	if items := scanSystemImages(collect(&probs)); len(items) != 0 {
		t.Fatalf("listed %d images with no emulator found", len(items))
	}
	if len(probs) != 1 || probs[0].Code != ProblemAVDsNotFound {
		t.Fatalf("problems %+v", probs)
	}
}

func TestAnEmulatorWhoseImageCantBeReadDoesNotCount(t *testing.T) {
	root, homeAVDs := imageWorld(t)
	addAVD(t, homeAVDs, "Broken", filepath.Join(root, "broken.avd"), "")
	var probs []Problem
	if items := scanSystemImages(collect(&probs)); len(items) != 0 || len(probs) != 1 {
		t.Fatalf("items %d, problems %+v", len(items), probs)
	}
}

func TestImagesOfEmulatorsElsewhereAreUsed(t *testing.T) {
	root, homeAVDs := imageWorld(t)
	// One emulator in ~/.android/avd (not ANDROID_AVD_HOME), its folder on
	// another disk, as avdmanager create avd -p makes it.
	addAVD(t, homeAVDs, "Pixel", filepath.Join(root, "Volumes", "Ext", "Pixel.avd"), "system-images/android-36/google_apis/arm64-v8a/")
	items := scanSystemImages(func(p Problem) { t.Errorf("unexpected problem %+v", p) })
	if len(items) != 1 || items[0].Name != filepath.Join("system-images", "android-35", "google_apis", "arm64-v8a") || items[0].Verdict != Review {
		t.Fatalf("items %+v, want only the image no emulator uses, for review", items)
	}
	if avds := listAVDs(); len(avds) != 1 || avds[0].name != "Pixel" {
		t.Fatalf("emulators %+v: scanAVDs must list it too", avds)
	}
}

func TestAVDFoldersWithGlobCharacters(t *testing.T) {
	root, _ := imageWorld(t)
	dir := filepath.Join(root, "[work]", "avd")
	t.Setenv("ANDROID_AVD_HOME", dir)
	addAVD(t, dir, "Tablet", filepath.Join(dir, "Tablet.avd"), "system-images/android-35/google_apis/arm64-v8a/")
	if items := scanSystemImages(func(Problem) {}); len(items) != 1 {
		t.Fatalf("items %+v", items)
	}
}
