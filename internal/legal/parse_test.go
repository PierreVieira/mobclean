package legal

import (
	"reflect"
	"strings"
	"testing"
)

const front = "---\ntitle: A text\nupdated: 2026-12-18\n---\n\n"

const everything = front + `> **In short**
>
> - One
> - **Two**

## The ` + "`mobclean`" + ` part {#part}

Plain, **bold ` + "`code`" + `** and a [link **to** it](/terms#anchor).

- [mail](mailto:a@b.c): x
- [site](https://example.com/a?b=c_d)

> **Note**
>
> One paragraph.
`

func TestParseEverything(t *testing.T) {
	doc, err := Parse(everything)
	if err != nil {
		t.Fatal(err)
	}
	want := &Document{Title: "A text", Updated: "2026-12-18", Blocks: []Block{
		{Type: Callout, Title: []Span{{Text: "In short"}}, Items: [][]Span{{{Text: "One"}}, {{Text: "Two", Bold: true}}}},
		{Type: Section, Anchor: "part", Title: []Span{{Text: "The "}, {Text: "mobclean", Code: true}, {Text: " part"}}},
		{Type: Paragraph, Content: []Span{{Text: "Plain, "}, {Text: "bold ", Bold: true}, {Text: "code", Bold: true, Code: true},
			{Text: " and a "}, {Text: "link ", Link: "/terms#anchor"}, {Text: "to", Bold: true, Link: "/terms#anchor"},
			{Text: " it", Link: "/terms#anchor"}, {Text: "."}}},
		{Type: List, Items: [][]Span{{{Text: "mail", Link: "mailto:a@b.c"}, {Text: ": x"}}, {{Text: "site", Link: "https://example.com/a?b=c_d"}}}},
		{Type: Callout, Title: []Span{{Text: "Note"}}, Content: []Span{{Text: "One paragraph."}}},
	}}
	if !reflect.DeepEqual(doc, want) {
		t.Errorf("got  %+v\nwant %+v", doc, want)
	}
	crlf, err := Parse(strings.ReplaceAll(everything, "\n", "\r\n"))
	if err != nil || !reflect.DeepEqual(crlf, want) {
		t.Errorf("with CRLF: %v", err)
	}
}

func TestParseRefusesTheRest(t *testing.T) {
	for name, source := range map[string]string{
		"an error page":          "<!DOCTYPE html><html><body>Sign in</body></html>",
		"empty":                  "",
		"no front matter":        "## A {#a}\n\nText.",
		"no title":               "---\nupdated: 2026-12-18\n---\n\nText.",
		"no such day":            "---\ntitle: A\nupdated: 2026-13-40\n---\n\nText.",
		"no body":                front,
		"HTML":                   front + "<b>x</b>",
		"a section with no name": front + "## A",
		"a smaller heading":      front + "### A {#a}",
		"a numbered list":        front + "1. One",
		"a nested list":          front + "- One\n  - Two",
		"a table":                front + "| a | b |",
		"an image":               front + "![x](https://a.b/c.png)",
		"two lines":              front + "One\ntwo",
		"italics":                front + "An *odd* word",
		"a lone mark":            front + "Some **bold",
		"another page":           front + "[x](/download)",
		"http":                   front + "[x](http://a.b)",
		"a script":               front + "[x](javascript:alert)",
		"a callout, no title":    front + "> Text",
		"a callout, two texts":   front + "> **A**\n>\n> One\n> two",
		"a callout, no text":     front + "> **A**\n>",
		"a callout cut short":    front + "> **A**\n>\n- One",
		"an escape sequence":     front + "A \x1b[31mred\x1b[0m word",
		"not UTF-8":              front + "A \xff",
	} {
		if doc, err := Parse(source); err == nil {
			t.Errorf("%s: read as %+v", name, doc)
		}
	}
}
