package legal

import (
	"fmt"
	"io"
	"strings"
	"time"
	"unicode/utf8"
)

// Style is how Print draws a text.
type Style struct {
	// Color writes bold, dim and underlined text with ANSI sequences.
	Color bool
	// Width wraps lines at this many columns; 0 leaves each paragraph on one line.
	Width int
}

const (
	ansiBold      = "1"
	ansiDim       = "2"
	ansiUnderline = "4"
	ansiCode      = "36"
)

// Print writes a text for reading in a terminal.
func Print(w io.Writer, doc *Document, language string, style Style) error {
	p := printer{style: style}
	p.lines("", "", p.styled(doc.Title, ansiBold))
	p.lines("", "", p.styled(updatedLine(doc.Updated, language), ansiDim))
	for _, b := range doc.Blocks {
		p.out.WriteByte('\n')
		switch b.Type {
		case Section:
			p.lines("", "", p.inline(b.Title, ansiBold))
		case Paragraph:
			p.lines("", "", p.inline(b.Content))
		case List:
			p.items("", b.Items)
		case Callout:
			bar := p.styled("│", ansiDim) + " "
			p.lines(bar, bar, p.inline(b.Title, ansiBold))
			p.lines(bar, bar, "")
			if len(b.Items) > 0 {
				p.items(bar, b.Items)
			} else {
				p.lines(bar, bar, p.inline(b.Content))
			}
		}
	}
	_, err := io.WriteString(w, p.out.String())
	return err
}

type printer struct {
	out   strings.Builder
	style Style
}

func (p *printer) styled(s string, codes ...string) string {
	if !p.style.Color || len(codes) == 0 {
		return s
	}
	// Why: a line can break at any space, so each word carries its own style.
	words := strings.Split(s, " ")
	for i, word := range words {
		if word != "" {
			words[i] = "\x1b[" + strings.Join(codes, ";") + "m" + word + "\x1b[0m"
		}
	}
	return strings.Join(words, " ")
}

func (p *printer) items(indent string, items [][]Span) {
	for _, item := range items {
		p.lines(indent+"- ", indent+"  ", p.inline(item))
	}
}

// inline writes runs of text; a link's address follows its last run.
func (p *printer) inline(spans []Span, base ...string) string {
	var b strings.Builder
	label := ""
	for i, s := range spans {
		codes := append([]string{}, base...)
		if s.Bold && len(base) == 0 {
			codes = append(codes, ansiBold)
		}
		text := s.Text
		switch {
		case s.Code && p.style.Color:
			codes = append(codes, ansiCode)
		case s.Code:
			text = "`" + text + "`"
		}
		if s.Link == "" {
			b.WriteString(p.styled(text, codes...))
			continue
		}
		b.WriteString(p.styled(text, append(codes, ansiUnderline)...))
		label += s.Text
		if i+1 < len(spans) && spans[i+1].Link == s.Link {
			continue
		}
		if to := destination(s.Link); to != label {
			b.WriteString(" (" + to + ")")
		}
		label = ""
	}
	return b.String()
}

// destination is where a link goes, for someone in a terminal: another legal text
// is the command that prints it.
func destination(link string) string {
	if text, ok := strings.CutPrefix(link, "/"); ok {
		text, _, _ = strings.Cut(text, "#")
		return "mobclean " + text
	}
	return strings.TrimPrefix(link, "mailto:")
}

// lines writes text, wrapped: first starts its first line, rest the others.
func (p *printer) lines(first, rest, text string) {
	line, empty := first, true
	flush := func() { p.out.WriteString(strings.TrimRight(line, " ") + "\n") }
	for _, word := range strings.Split(text, " ") {
		if !empty && p.style.Width > 0 && visible(line)+1+visible(word) > p.style.Width {
			flush()
			line, empty = rest, true
		}
		if !empty {
			line += " "
		}
		line += word
		empty = false
	}
	flush()
}

// visible counts the columns a string takes, ANSI sequences left out.
func visible(s string) int {
	n := 0
	for {
		before, after, found := strings.Cut(s, "\x1b[")
		n += utf8.RuneCountInString(before)
		if !found {
			return n
		}
		_, s, _ = strings.Cut(after, "m")
	}
}

var months = map[string][12]string{
	"pt-BR": {"janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"},
	"es":    {"enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"},
}

// updatedLine says when a text last changed, as the site does.
func updatedLine(day, language string) string {
	d, err := time.Parse(time.DateOnly, day)
	if err != nil {
		return day
	}
	switch language {
	case "pt-BR":
		return fmt.Sprintf("Atualizado em %d de %s de %d", d.Day(), months[language][d.Month()-1], d.Year())
	case "es":
		return fmt.Sprintf("Actualizado el %d de %s de %d", d.Day(), months[language][d.Month()-1], d.Year())
	}
	return "Updated on " + d.Format("January 2, 2006")
}
