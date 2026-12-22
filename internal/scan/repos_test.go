package scan

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// --scan-dir finds repositories at any depth, and not inside one, in hidden
// folders, in node_modules or behind a symlink to a folder.
func TestFindRepos(t *testing.T) {
	home := t.TempDir()
	mk := func(p string) string {
		d := filepath.Join(home, p)
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
		return d
	}
	for _, p := range []string{"code/a/.git", "code/group/sub/b/.git", "code/a/inner/.git", "code/.hidden/c/.git",
		"code/node_modules/d/.git", "Library/e/.git", "elsewhere/f/.git"} {
		mk(p)
	}
	// A linked worktree: what is under it is not searched.
	mk("code/worktree/build/dep/.git")
	if err := os.WriteFile(filepath.Join(home, "code/worktree/.git"), []byte("gitdir: x"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, link := range [][2]string{{"elsewhere", "code/folder-link"}, {"code", "code/group/loop"}, {"elsewhere/f", "code/repo-link"}} {
		if err := os.Symlink(filepath.Join(home, link[0]), filepath.Join(home, link[1])); err != nil {
			t.Fatal(err)
		}
	}
	found := func(dir string) []string {
		var got []string
		findRepos(dir, home, func(p string) {
			rel, _ := filepath.Rel(home, p)
			got = append(got, rel)
		})
		return got
	}
	if got, want := found(filepath.Join(home, "code")), []string{"code/a", "code/group/sub/b", "code/repo-link"}; !slices.Equal(got, want) {
		t.Errorf("under code: %v, want %v", got, want)
	}
	if got := found(filepath.Clean(home + "/")); slices.Contains(got, "Library/e") {
		t.Errorf("under home it searched Library: %v", got)
	}
}
