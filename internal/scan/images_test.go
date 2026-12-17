package scan

import (
	"os"
	"path/filepath"
	"testing"
)

// imageWorld makes an SDK with two system images, a home folder and an
// empty AVD folder set by ANDROID_AVD_HOME.
func imageWorld(t *testing.T) (sdk, homeAVDs string) {
	t.Helper()
	root := t.TempDir()
	sdk = filepath.Join(root, "sdk")
	for _, img := range []string{"android-36/google_apis/arm64-v8a", "android-35/google_apis/arm64-v8a"} {
		if err := os.MkdirAll(filepath.Join(sdk, "system-images", img), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", filepath.Join(root, "home"))
	t.Setenv("ANDROID_HOME", sdk)
	t.Setenv("ANDROID_USER_HOME", "")
	t.Setenv("ANDROID_AVD_HOME", filepath.Join(root, "empty-avd"))
	return sdk, filepath.Join(root, "home", ".android", "avd")
}

func addAVD(t *testing.T, dir, name, sysdir string) {
	t.Helper()
	avd := filepath.Join(dir, name+".avd")
	if err := os.MkdirAll(avd, 0o755); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(avd, "config.ini"), "image.sysdir.1="+sysdir+"\n")
}

func TestNoImageIsUnusedWhenNoEmulatorIsFound(t *testing.T) {
	imageWorld(t)
	// ANDROID_AVD_HOME points at an empty folder: every image would look
	// unused, so none is listed.
	if items := scanSystemImages(); len(items) != 0 {
		t.Fatalf("listed %d images with no emulator found", len(items))
	}
}

func TestImagesOfEmulatorsInTheDefaultFolderAreUsed(t *testing.T) {
	_, homeAVDs := imageWorld(t)
	// The emulators are in ~/.android/avd, not in ANDROID_AVD_HOME.
	addAVD(t, homeAVDs, "Pixel", "system-images/android-36/google_apis/arm64-v8a/")
	items := scanSystemImages()
	if len(items) != 1 || items[0].Name != filepath.Join("system-images", "android-35", "google_apis", "arm64-v8a") || items[0].Verdict != Review {
		t.Fatalf("items %+v, want only the image no emulator uses, for review", items)
	}
}
