// Package legal reads mobclean's privacy policy and terms of use: the copy that
// comes with the release, the copy saved from mobclean.app, and the current one.
// docs/legal.md says how the pieces fit.
package legal

import (
	"embed"
	"fmt"
	"strings"
)

// Text is one of the legal texts, by the name it has in its address.
type Text string

const (
	Privacy Text = "privacy"
	Terms   Text = "terms"
)

// Texts are every legal text.
var Texts = []Text{Privacy, Terms}

// Languages are the ones every text is written in, English (the fallback) first.
var Languages = []string{"en", "pt-BR", "es"}

// bundled is the release's copy, refreshed from the site's repository (docs/legal.md).
//
//go:embed texts/*.md
var bundled embed.FS

// Bundled reads the copy that came with this build.
func Bundled(text Text, language string) (*Document, error) {
	name := FileName(text, language)
	b, err := bundled.ReadFile("texts/" + name)
	if err != nil {
		return nil, fmt.Errorf("this mobclean has no %s", name)
	}
	doc, err := Parse(string(b))
	if err != nil {
		return nil, fmt.Errorf("%s: %w", name, err)
	}
	return doc, nil
}

// FileName is a text's file, in the repository and on the site.
func FileName(text Text, language string) string {
	return string(text) + "." + language + ".md"
}

// MatchLanguage finds the language of Languages a tag means: "pt_BR.UTF-8",
// "pt" and "pt-PT" are all pt-BR.
func MatchLanguage(tag string) (string, bool) {
	tag, _, _ = strings.Cut(tag, ".")
	tag, _, _ = strings.Cut(tag, "@")
	want, _, _ := strings.Cut(strings.ReplaceAll(tag, "_", "-"), "-")
	for _, l := range Languages {
		if base, _, _ := strings.Cut(l, "-"); strings.EqualFold(base, want) {
			return l, true
		}
	}
	return "", false
}

// SystemLanguage is the language to read in when none is asked for: the
// terminal's locale, or macOS's languages when the terminal sets none.
func SystemLanguage(getenv func(string) string, macOS func() []string) string {
	for _, name := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if v := getenv(name); v != "" {
			if l, ok := MatchLanguage(v); ok {
				return l
			}
			return Languages[0]
		}
	}
	for _, tag := range macOS() {
		if l, ok := MatchLanguage(tag); ok {
			return l
		}
	}
	return Languages[0]
}
