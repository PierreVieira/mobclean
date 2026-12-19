package scan

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestFetchTimesOutAndKeepsGoing(t *testing.T) {
	repo := newRepo(t)
	// A remote that never answers: git runs "sleep" as the transport.
	mustGit(t, repo, "config", "protocol.ext.allow", "always")
	mustGit(t, repo, "remote", "set-url", "origin", "ext::sleep 30")
	start := time.Now()
	p := fetch(nil, repo, 500*time.Millisecond)
	if p == nil || p.Code != ProblemFetchTimeout || p.Repo != repo || len(p.Categories) != 1 || p.Categories[0] != CatWorktree {
		t.Fatalf("problem %+v, want a fetch_timeout for the repository", p)
	}
	if took := time.Since(start); took > 5*time.Second {
		t.Fatalf("the fetch was not stopped: %s", took)
	}
}

func TestFetchThatFailsIsAProblemToo(t *testing.T) {
	repo := newRepo(t)
	mustGit(t, repo, "remote", "set-url", "origin", t.TempDir()+"/no-such-remote.git")
	if p := fetch(nil, repo, time.Minute); p == nil || p.Code != ProblemFetchFailed {
		t.Fatalf("problem %+v, want fetch_failed", p)
	}
	if p := fetch(nil, newRepo(t), time.Minute); p != nil {
		t.Fatalf("a working fetch is no problem: %+v", p)
	}
}

// A repository with no origin (only local branches, or remotes by other names) has
// nothing to fetch: no git fetch, so no "'origin' does not appear to be a git
// repository" problem.
func TestFetchSkipsARepositoryWithoutOrigin(t *testing.T) {
	repo := newRepo(t)
	mustGit(t, repo, "remote", "remove", "origin")
	if p := fetch(nil, repo, time.Minute); p != nil {
		t.Fatalf("problem %+v, want none: there is no origin to fetch", p)
	}
	mustGit(t, repo, "remote", "add", "upstream", t.TempDir()+"/no-such-remote.git")
	if p := fetch(nil, repo, time.Minute); p != nil {
		t.Fatalf("problem %+v, want none: only origin is fetched", p)
	}
	if probs := fetchAll([]string{repo}, Options{FetchTimeout: time.Minute}); len(probs) != 0 {
		t.Fatalf("problems %+v, want none", probs)
	}
}

// When git can't even list the remotes, the fetch's failure is still reported.
func TestFetchOfABrokenRepositoryIsStillAProblem(t *testing.T) {
	repo := newRepo(t)
	if err := os.WriteFile(filepath.Join(repo, ".git", "config"), []byte("[broken"), 0o644); err != nil {
		t.Fatal(err)
	}
	if p := fetch(nil, repo, time.Minute); p == nil || p.Code != ProblemFetchFailed {
		t.Fatalf("problem %+v, want fetch_failed", p)
	}
}

func TestFirstLineDropsTheCommand(t *testing.T) {
	err := errors.New("gh pr list --state all: exit status 4: To get started with GitHub CLI, please run:  gh auth login\nmore")
	if got := firstLine(err); got != "To get started with GitHub CLI, please run:  gh auth login" {
		t.Fatalf("%q", got)
	}
	if got := firstLine(errors.New("plain")); got != "plain" {
		t.Fatalf("%q", got)
	}
}

func TestFetchAllRunsTogetherAndKeepsTheOrder(t *testing.T) {
	var repos []string
	for i := 0; i < 3; i++ {
		repo := newRepo(t)
		mustGit(t, repo, "config", "protocol.ext.allow", "always")
		mustGit(t, repo, "remote", "set-url", "origin", "ext::sleep 30")
		repos = append(repos, repo)
	}
	start := time.Now()
	probs := fetchAll(repos, Options{FetchTimeout: time.Second})
	if took := time.Since(start); took > 2500*time.Millisecond {
		t.Fatalf("took %s: three timeouts one after the other, not together", took)
	}
	if len(probs) != 3 {
		t.Fatalf("problems %+v", probs)
	}
	for i, p := range probs {
		if p.Code != ProblemFetchTimeout || p.Repo != repos[i] {
			t.Errorf("problem %d: %+v", i, p)
		}
	}
}
