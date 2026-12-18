package legal

import (
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"
	"unicode"
)

// Document is a legal text, read from its Markdown.
type Document struct {
	Title string `json:"title"`
	// Updated is the day the text last changed, YYYY-MM-DD.
	Updated string  `json:"updated"`
	Blocks  []Block `json:"blocks"`
}

// The kinds of Block.
const (
	Section   = "section"
	Paragraph = "paragraph"
	List      = "list"
	Callout   = "callout"
)

// BlockTypes are every kind of Block.
var BlockTypes = []string{Section, Paragraph, List, Callout}

// Block is one piece of a text, top to bottom.
type Block struct {
	Type string `json:"type"`
	// Anchor is a section's name in links: /terms#license.
	Anchor string `json:"anchor,omitempty"`
	// Title is a section's or a callout's.
	Title []Span `json:"title,omitempty"`
	// Content is a paragraph, or the one a callout holds.
	Content []Span `json:"content,omitempty"`
	// Items are a list's, or those of the list a callout holds.
	Items [][]Span `json:"items,omitempty"`
}

// Span is a run of text in one style.
type Span struct {
	Text string `json:"text"`
	Bold bool   `json:"bold,omitempty"`
	Code bool   `json:"code,omitempty"`
	// Link is https://..., mailto:..., or another legal text: /privacy or /terms,
	// with or without a section's #anchor.
	Link string `json:"link,omitempty"`
}

var (
	frontMatter = regexp.MustCompile(`^---\ntitle: (.+)\nupdated: (\d{4}-\d{2}-\d{2})\n---\n\n`)
	sectionLine = regexp.MustCompile(`^## (.+) \{#([a-z]+)\}$`)
	calloutLine = regexp.MustCompile(`^\*\*(.+)\*\*$`)
	blankLines  = regexp.MustCompile(`\n\n+`)
	otherBlock  = regexp.MustCompile(`^(#|>|\||\d+\.|\s|<|!|- )`)
	inlineMark  = regexp.MustCompile("`([^`]+)`" + `|\*\*([^*]+)\*\*|\[([^\]]+)\]\(([^)\s]+)\)`)
	address     = regexp.MustCompile(`^(/(privacy|terms)(#[a-z]+)?|https://\S+|mailto:\S+)$`)
)

// Parse reads the Markdown docs/legal.md of the site's repository allows, and
// nothing else: an error page, or a text written for a later mobclean, is an
// error, and the caller shows the copy it has.
func Parse(source string) (*Document, error) {
	source = strings.ReplaceAll(source, "\r\n", "\n")
	for _, r := range source {
		// Why: the text goes to a terminal, where an escape sequence is a command.
		if r == unicode.ReplacementChar || (unicode.IsControl(r) && r != '\n') {
			return nil, errors.New("not a plain text")
		}
	}
	front := frontMatter.FindStringSubmatch(source)
	if front == nil {
		return nil, errors.New("no title and updated date")
	}
	if _, err := time.Parse(time.DateOnly, front[2]); err != nil {
		return nil, fmt.Errorf("updated: %w", err)
	}
	body := strings.TrimSpace(source[len(front[0]):])
	if body == "" {
		return nil, errors.New("no text")
	}
	doc := &Document{Title: front[1], Updated: front[2]}
	for _, block := range blankLines.Split(body, -1) {
		b, err := parseBlock(block)
		if err != nil {
			return nil, err
		}
		doc.Blocks = append(doc.Blocks, b)
	}
	return doc, nil
}

func parseBlock(block string) (Block, error) {
	lines := strings.Split(block, "\n")
	if m := sectionLine.FindStringSubmatch(block); m != nil {
		title, err := parseInline(m[1])
		return Block{Type: Section, Anchor: m[2], Title: title}, err
	}
	if isList(lines) {
		items, err := parseItems(lines)
		return Block{Type: List, Items: items}, err
	}
	if strings.HasPrefix(block, "> ") {
		return parseCallout(lines)
	}
	if len(lines) > 1 || otherBlock.MatchString(block) {
		return Block{}, fmt.Errorf("can't read %q", lines[0])
	}
	content, err := parseInline(block)
	return Block{Type: Paragraph, Content: content}, err
}

// parseCallout reads a bold title, an empty line, then one paragraph or a list.
func parseCallout(lines []string) (Block, error) {
	inner := make([]string, len(lines))
	for i, l := range lines {
		rest, ok := strings.CutPrefix(l, ">")
		if !ok {
			return Block{}, fmt.Errorf("can't read %q", l)
		}
		inner[i] = strings.TrimPrefix(rest, " ")
	}
	title := calloutLine.FindStringSubmatch(inner[0])
	if title == nil || len(inner) < 3 || inner[1] != "" {
		return Block{}, fmt.Errorf("can't read the callout %q", lines[0])
	}
	b := Block{Type: Callout}
	var err error
	if b.Title, err = parseInline(title[1]); err != nil {
		return b, err
	}
	switch rest := inner[2:]; {
	case isList(rest):
		b.Items, err = parseItems(rest)
	case len(rest) == 1 && rest[0] != "" && !otherBlock.MatchString(rest[0]):
		b.Content, err = parseInline(rest[0])
	default:
		err = fmt.Errorf("can't read the callout %q", lines[0])
	}
	return b, err
}

func isList(lines []string) bool {
	for _, l := range lines {
		if !strings.HasPrefix(l, "- ") {
			return false
		}
	}
	return true
}

func parseItems(lines []string) ([][]Span, error) {
	items := make([][]Span, 0, len(lines))
	for _, l := range lines {
		item, err := parseInline(l[len("- "):])
		if err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, nil
}

func parseInline(text string) ([]Span, error) { return appendInline(nil, text, Span{}) }

// appendInline adds the runs of text to spans, each in style and its own marks:
// a link may hold bold text, and bold text may hold code.
func appendInline(spans []Span, text string, style Span) ([]Span, error) {
	plain := func(s string) error {
		if strings.ContainsAny(s, "`*[]") {
			return fmt.Errorf("can't read %q", text)
		}
		if s != "" {
			run := style
			run.Text = s
			spans = append(spans, run)
		}
		return nil
	}
	end := 0
	for _, m := range inlineMark.FindAllStringSubmatchIndex(text, -1) {
		if err := plain(text[end:m[0]]); err != nil {
			return nil, err
		}
		end = m[1]
		run := style
		var err error
		switch {
		case m[2] >= 0:
			run.Text, run.Code = text[m[2]:m[3]], true
			spans = append(spans, run)
		case m[4] >= 0:
			run.Bold = true
			spans, err = appendInline(spans, text[m[4]:m[5]], run)
		default:
			run.Link = text[m[8]:m[9]]
			if style.Link != "" || !address.MatchString(run.Link) {
				return nil, fmt.Errorf("the address %s isn't allowed", run.Link)
			}
			spans, err = appendInline(spans, text[m[6]:m[7]], run)
		}
		if err != nil {
			return nil, err
		}
	}
	return spans, plain(text[end:])
}
