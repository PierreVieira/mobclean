package legal

import (
	"reflect"
	"strings"
	"testing"
)

// shape is what must match between the languages of a text.
func shape(d *Document) []string {
	out := []string{d.Updated}
	for _, b := range d.Blocks {
		out = append(out, b.Type+"#"+b.Anchor+strings.Repeat("-", len(b.Items)))
	}
	return out
}

// TestBundledTexts reads every copy in texts/, so a refresh from the site that this
// version can't read, or that misses a language, fails here and not in a release.
func TestBundledTexts(t *testing.T) {
	for _, text := range Texts {
		var english []string
		anchors := map[string]bool{}
		for _, language := range Languages {
			doc, err := Bundled(text, language)
			if err != nil {
				t.Fatal(err)
			}
			if english == nil {
				english = shape(doc)
			} else if got := shape(doc); !reflect.DeepEqual(got, english) {
				t.Errorf("%s: %s has %v, en has %v", text, language, got, english)
			}
			for _, b := range doc.Blocks {
				if b.Type == Section && anchors[language+b.Anchor] {
					t.Errorf("%s.%s: two sections are #%s", text, language, b.Anchor)
				}
				anchors[language+b.Anchor] = true
			}
		}
	}
	files, err := bundled.ReadDir("texts")
	if err != nil || len(files) != len(Texts)*len(Languages) {
		t.Errorf("texts/ holds %d files (%v)", len(files), err)
	}
	if _, err := Bundled(Privacy, "fr"); err == nil {
		t.Error("there is no French text")
	}
}

func TestMatchLanguage(t *testing.T) {
	for tag, want := range map[string]string{"en": "en", "en_GB.UTF-8": "en", "pt": "pt-BR", "pt_BR.UTF-8": "pt-BR", "pt-PT": "pt-BR",
		"PT-br": "pt-BR", "es-419": "es", "es_ES@euro": "es", "fr_FR.UTF-8": "", "C": "", "C.UTF-8": "", "": "", "esperanto": ""} {
		got, ok := MatchLanguage(tag)
		if got != want || ok != (want != "") {
			t.Errorf("%q: got %q %v, want %q", tag, got, ok, want)
		}
	}
}

func TestSystemLanguage(t *testing.T) {
	macOS := func() []string { return []string{"fr-FR", "es-MX", "en"} }
	for _, c := range []struct {
		env  map[string]string
		want string
	}{
		{map[string]string{"LANG": "pt_BR.UTF-8"}, "pt-BR"},
		{map[string]string{"LANG": "pt_BR.UTF-8", "LC_MESSAGES": "es_ES"}, "es"},
		{map[string]string{"LANG": "pt_BR.UTF-8", "LC_ALL": "C"}, "en"},
		{map[string]string{"LANG": "de_DE.UTF-8"}, "en"},
		{nil, "es"},
	} {
		if got := SystemLanguage(func(k string) string { return c.env[k] }, macOS); got != c.want {
			t.Errorf("%v: got %s, want %s", c.env, got, c.want)
		}
	}
	if got := SystemLanguage(func(string) string { return "" }, func() []string { return nil }); got != "en" {
		t.Errorf("nothing set: got %s", got)
	}
}
