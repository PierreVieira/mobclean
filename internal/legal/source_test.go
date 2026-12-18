package legal

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

func markdown(title, updated string) string {
	return "---\ntitle: " + title + "\nupdated: " + updated + "\n---\n\nText.\n"
}

// site is a local server in mobclean.app's place, with what it was asked.
type site struct {
	*httptest.Server
	body, etag string
	status     int
	asked      []*http.Request
}

func newSite(t *testing.T) (*site, Reader) {
	t.Helper()
	s := &site{status: http.StatusOK}
	s.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.asked = append(s.asked, r)
		if s.etag != "" {
			w.Header().Set("ETag", s.etag)
			if r.Header.Get("If-None-Match") == s.etag {
				w.WriteHeader(http.StatusNotModified)
				return
			}
		}
		if s.status >= 300 && s.status < 400 && s.status != http.StatusNotModified {
			w.Header().Set("Location", "/login")
		}
		w.WriteHeader(s.status)
		_, _ = w.Write([]byte(s.body))
	}))
	t.Cleanup(s.Close)
	return s, Reader{Site: s.URL, Dir: t.TempDir() + "/legal", Timeout: 5 * time.Second}
}

// read reads the English terms, and checks the title and the source.
func read(t *testing.T, r Reader, title, source string, siteFails bool) {
	t.Helper()
	doc, from, siteErr, err := r.Read(context.Background(), Terms, "en")
	if err != nil {
		t.Fatal(err)
	}
	if doc.Title != title || from != source || (siteErr != nil) != siteFails {
		t.Errorf("got %q from %s (%v), want %q from %s", doc.Title, from, siteErr, title, source)
	}
}

const released = "Terms of use"

func TestReadSavesAndRevalidates(t *testing.T) {
	s, r := newSite(t)
	s.body, s.etag = markdown("First", "2099-01-01"), `"one"`
	read(t, r, "First", FromSite, false)
	if q := s.asked[0]; q.URL.Path != "/legal/terms.en.md" || q.Header.Get("If-None-Match") != "" || q.UserAgent() != "mobclean" {
		t.Errorf("asked %s with %v", q.URL, q.Header)
	}
	read(t, r, "First", FromSite, false)
	if got := s.asked[1].Header.Get("If-None-Match"); got != `"one"` {
		t.Errorf("If-None-Match %q", got)
	}
	s.body, s.etag = markdown("Second", "2099-01-02"), `"two"`
	read(t, r, "Second", FromSite, false)
	s.Close()
	read(t, r, "Second", FromSaved, true)
	if doc, from, err := r.Local(Privacy, "en"); err != nil || from != FromRelease || doc.Title != "Privacy policy" {
		t.Errorf("a text never asked for: %v from %s (%v)", doc, from, err)
	}
}

func TestReadFallsBackToTheCopy(t *testing.T) {
	for name, set := range map[string]func(*site){
		"an error":      func(s *site) { s.status = http.StatusInternalServerError },
		"a redirect":    func(s *site) { s.status, s.body = http.StatusFound, markdown("Login", "2099-01-01") },
		"an HTML page":  func(s *site) { s.body = "<html>Sign in</html>" },
		"a newer shape": func(s *site) { s.body = markdown("A", "2099-01-01") + "\n### Small {#small}\n" },
		"too much":      func(s *site) { s.body = markdown("A", "2099-01-01") + strings.Repeat("x", maxSize) },
		"a stray 304":   func(s *site) { s.status = http.StatusNotModified },
	} {
		t.Run(name, func(t *testing.T) {
			s, r := newSite(t)
			s.etag = `"bad"`
			set(s)
			read(t, r, released, FromRelease, true)
			if _, err := os.Stat(r.path(Terms, "en")); err == nil {
				t.Error("it was saved")
			}
		})
	}
}

func TestABadAnswerKeepsTheSavedText(t *testing.T) {
	s, r := newSite(t)
	s.body, s.etag = markdown("Good", "2099-01-01"), `"good"`
	read(t, r, "Good", FromSite, false)
	s.body, s.etag = "<html>", `"bad"`
	read(t, r, "Good", FromSaved, true)
	s.etag = `"good"`
	read(t, r, "Good", FromSite, false)
}

func TestReadGivesUpOnASlowSite(t *testing.T) {
	stop := make(chan struct{})
	s := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { <-stop }))
	defer s.Close()
	defer close(stop)
	read(t, Reader{Site: s.URL, Dir: t.TempDir(), Timeout: 50 * time.Millisecond}, released, FromRelease, true)
}

func TestLocalPicksTheNewestCopy(t *testing.T) {
	_, r := newSite(t)
	local := func(want, source string) {
		t.Helper()
		doc, from, err := r.Local(Terms, "en")
		if err != nil || doc.Title != want || from != source {
			t.Errorf("got %v from %s (%v), want %q from %s", doc, from, err, want, source)
		}
	}
	local(released, FromRelease)
	save := func(updated string) {
		t.Helper()
		if err := r.save(Terms, "en", saved{ETag: `"x"`, Markdown: markdown("Saved", updated)}); err != nil {
			t.Fatal(err)
		}
	}
	save("2099-01-01")
	local("Saved", FromSaved)
	save("2020-01-01") // mobclean was updated since, with a later text
	local(released, FromRelease)
	if err := os.WriteFile(r.path(Terms, "en"), []byte(`{"etag":"x","markdown":"brok`), 0o644); err != nil {
		t.Fatal(err)
	}
	local(released, FromRelease)
}

func TestLocalNeverAsksTheSite(t *testing.T) {
	s, r := newSite(t)
	if _, _, err := r.Local(Terms, "en"); err != nil || len(s.asked) != 0 {
		t.Errorf("asked %d times (%v)", len(s.asked), err)
	}
}

func TestReadWorksWithNowhereToSave(t *testing.T) {
	s, r := newSite(t)
	r.Dir, r.Timeout = "", 0 // and the default timeout
	s.body, s.etag = markdown("First", "2099-01-01"), `"one"`
	read(t, r, "First", FromSite, false)
	read(t, r, "First", FromSite, false)
}
