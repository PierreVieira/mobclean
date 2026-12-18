package legal

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// Site is where the current texts are.
const Site = "https://mobclean.app"

// DefaultTimeout is how long the site has to answer: someone is waiting to read.
const DefaultTimeout = 3 * time.Second

// maxSize is far over any legal text (they are under 10 KB).
const maxSize = 1 << 20

// Where the copy Reader.Read returns came from.
const (
	// FromSite: the site answered now, with this text or that it didn't change.
	FromSite = "site"
	// FromSaved: the last text the site answered with.
	FromSaved = "saved"
	// FromRelease: the copy inside mobclean.
	FromRelease = "release"
)

// Sources are every value of a result's source.
var Sources = []string{FromSite, FromSaved, FromRelease}

// Reader finds the copy of a text to show.
type Reader struct {
	// Site is the address the texts are asked from, without a final slash.
	Site string
	// Dir is where the site's texts are saved; empty saves nothing.
	Dir string
	// Timeout is how long the site has to answer; 0 means DefaultTimeout.
	Timeout time.Duration
}

// saved is a text the site answered with, and its ETag. One file holds both, so
// the ETag is never another text's.
type saved struct {
	ETag     string `json:"etag"`
	Markdown string `json:"markdown"`
}

// Local returns the newest copy on this Mac, without using the network.
func (r Reader) Local(text Text, language string) (*Document, string, error) {
	doc, _ := r.load(text, language)
	return newest(doc, text, language)
}

// Read asks the site for the current text and returns it. When the site can't
// answer with a text this version reads, it returns Local's copy and why.
func (r Reader) Read(ctx context.Context, text Text, language string) (doc *Document, source string, siteErr, err error) {
	old, etag := r.load(text, language)
	answer, siteErr := r.fetch(ctx, text, language, etag)
	switch {
	case siteErr != nil:
		doc, source, err = newest(old, text, language)
		return doc, source, siteErr, err
	case answer == nil:
		return old, FromSite, nil, nil
	}
	doc, siteErr = Parse(answer.Markdown)
	if siteErr != nil {
		doc, source, err = newest(old, text, language)
		return doc, source, siteErr, err
	}
	// Why: a copy that can't be saved is only asked for again next time.
	_ = r.save(text, language, *answer)
	return doc, FromSite, nil, nil
}

// newest picks between the saved copy and the release's: an updated mobclean may
// come with a later text than the one saved before.
func newest(old *Document, text Text, language string) (*Document, string, error) {
	release, err := Bundled(text, language)
	if old != nil && (err != nil || old.Updated >= release.Updated) {
		return old, FromSaved, nil
	}
	return release, FromRelease, err
}

// fetch asks the site for a text. A nil answer means the one with this ETag is
// still the current one.
func (r Reader) fetch(ctx context.Context, text Text, language, etag string) (*saved, error) {
	timeout := r.Timeout
	if timeout <= 0 {
		timeout = DefaultTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, r.Site+"/legal/"+FileName(text, language), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "mobclean")
	if etag != "" {
		req.Header.Set("If-None-Match", etag)
	}
	// Why: the addresses never move, so a redirect is a network's sign-in page.
	client := http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	defer client.CloseIdleConnections()
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusNotModified && etag != "" {
		return nil, nil
	}
	if res.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("the site answered %s", res.Status)
	}
	body, err := io.ReadAll(io.LimitReader(res.Body, maxSize+1))
	if err != nil {
		return nil, err
	}
	if len(body) > maxSize {
		return nil, errors.New("the site's answer is too large")
	}
	return &saved{ETag: res.Header.Get("ETag"), Markdown: string(body)}, nil
}

func (r Reader) path(text Text, language string) string {
	return filepath.Join(r.Dir, string(text)+"."+language+".json")
}

// load reads the saved copy and its ETag: nothing when there is none, or when
// this version can't read it.
func (r Reader) load(text Text, language string) (*Document, string) {
	if r.Dir == "" {
		return nil, ""
	}
	b, err := os.ReadFile(r.path(text, language))
	if err != nil {
		return nil, ""
	}
	var s saved
	if json.Unmarshal(b, &s) != nil {
		return nil, ""
	}
	doc, err := Parse(s.Markdown)
	if err != nil {
		return nil, ""
	}
	return doc, s.ETag
}

// save replaces the saved copy whole: a reader never sees half of it.
func (r Reader) save(text Text, language string, s saved) error {
	if r.Dir == "" {
		return nil
	}
	b, err := json.Marshal(s)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(r.Dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(r.Dir, ".legal-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err = tmp.Write(b); err == nil {
		err = tmp.Close()
	} else {
		tmp.Close()
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp.Name(), r.path(text, language))
}
