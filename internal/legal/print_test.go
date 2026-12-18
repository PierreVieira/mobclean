package legal

import (
	"strings"
	"testing"
)

func printed(t *testing.T, style Style, language string) string {
	t.Helper()
	doc, err := Parse(everything)
	if err != nil {
		t.Fatal(err)
	}
	var b strings.Builder
	if err := Print(&b, doc, language, style); err != nil {
		t.Fatal(err)
	}
	return b.String()
}

func TestPrintPlain(t *testing.T) {
	want := `A text
Updated on December 18, 2026

│ In short
│
│ - One
│ - Two

The ` + "`mobclean`" + ` part

Plain, bold ` + "`code`" + ` and a link to it (mobclean terms).

- mail (a@b.c): x
- site (https://example.com/a?b=c_d)

│ Note
│
│ One paragraph.
`
	if got := printed(t, Style{}, "en"); got != want {
		t.Errorf("got:\n%s\nwant:\n%s", got, want)
	}
}

func TestPrintDates(t *testing.T) {
	for language, want := range map[string]string{"pt-BR": "Atualizado em 18 de dezembro de 2026", "es": "Actualizado el 18 de diciembre de 2026"} {
		if got := printed(t, Style{}, language); !strings.Contains(got, "\n"+want+"\n") {
			t.Errorf("%s: no %q in %s", language, want, got)
		}
	}
}

func TestPrintWrapsAndStyles(t *testing.T) {
	for _, text := range Texts {
		for _, language := range Languages {
			doc, err := Bundled(text, language)
			if err != nil {
				t.Fatal(err)
			}
			var plain, styled strings.Builder
			_ = Print(&plain, doc, language, Style{Width: 60})
			_ = Print(&styled, doc, language, Style{Width: 60, Color: true})
			if strings.Contains(plain.String(), "\x1b") {
				t.Error("plain text has escape sequences")
			}
			if !strings.Contains(styled.String(), "\x1b[1m") {
				t.Error("no bold text")
			}
			for _, out := range []string{plain.String(), styled.String()} {
				for _, line := range strings.Split(out, "\n") {
					// A single long word (an address) may pass the width.
					if visible(line) > 60 && strings.Contains(strings.TrimLeft(line, "- │"), " ") {
						t.Errorf("%s.%s: %d columns: %q", text, language, visible(line), line)
					}
				}
			}
		}
	}
}
