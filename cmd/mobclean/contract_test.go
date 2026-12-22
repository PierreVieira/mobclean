package main

import (
	"encoding/json"
	"os"
	"reflect"
	"regexp"
	"strings"
	"testing"

	"github.com/PierreVieira/mobclean/internal/legal"
	"github.com/PierreVieira/mobclean/internal/progress"
	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

// docSections splits docs/cli-json.md on its "## " headings.
func docSections(t *testing.T) map[string]string {
	t.Helper()
	doc, err := os.ReadFile(repoFile(t, "docs/cli-json.md"))
	if err != nil {
		t.Fatal(err)
	}
	sections := map[string]string{}
	for _, part := range strings.Split("\n"+string(doc), "\n## ")[1:] {
		title, body, _ := strings.Cut(part, "\n")
		sections[title] = body
	}
	return sections
}

// documented tells whether a section names the field, alone (`id`) or after
// its parent (`pr.number`, `removed[].id`).
func documented(section, key string) bool {
	return strings.Contains(section, "`"+key+"`") || strings.Contains(section, "."+key+"`")
}

var marshaler = reflect.TypeFor[json.Marshaler]()

// checkFields walks a printed type's JSON fields, nested ones too, and fails
// for each one its section of the doc does not describe. Types in own are
// described in a section of their own.
func checkFields(t *testing.T, sections map[string]string, typ reflect.Type, section string, own map[reflect.Type]string, path string) {
	t.Helper()
	for typ.Kind() == reflect.Pointer || typ.Kind() == reflect.Slice || typ.Kind() == reflect.Array {
		typ = typ.Elem()
	}
	if typ.Kind() != reflect.Struct || typ.Implements(marshaler) || reflect.PointerTo(typ).Implements(marshaler) {
		return
	}
	if s, ok := own[typ]; ok {
		section = s
	}
	body, ok := sections[section]
	if !ok {
		t.Fatalf("docs/cli-json.md has no section %q", section)
	}
	for i := 0; i < typ.NumField(); i++ {
		f := typ.Field(i)
		if !f.IsExported() {
			continue
		}
		name, _, _ := strings.Cut(f.Tag.Get("json"), ",")
		if name == "-" {
			continue
		}
		if f.Anonymous && name == "" {
			checkFields(t, sections, f.Type, section, own, path)
			continue
		}
		if name == "" {
			name = f.Name
		}
		if !documented(body, name) {
			t.Errorf("%s%s is printed but not described in section %q of docs/cli-json.md", path, name, section)
		}
		checkFields(t, sections, f.Type, section, own, path+name+".")
	}
}

// TestJSONContractDocumented fails when a JSON output has a field its section
// of docs/cli-json.md does not describe: the Mac app codes against that file.
// It reads the types the commands print, so empty optional fields count too.
func TestJSONContractDocumented(t *testing.T) {
	sections := docSections(t)
	own := map[reflect.Type]string{reflect.TypeFor[scan.DeviceConfig](): "device", reflect.TypeFor[scan.Problem](): "problems",
		reflect.TypeFor[scan.Details](): "scan --json"}
	for section, typ := range map[string]reflect.Type{
		"scan --json":             reflect.TypeFor[report.ScanResult](),
		"clean --yes --json":      reflect.TypeFor[report.CleanResult](),
		"history --json":          reflect.TypeFor[[]scan.HistoryRecord](),
		"recreate ID|NAME --json": reflect.TypeFor[report.RecreateResult](),
		"restore ID|NAME --json":  reflect.TypeFor[report.RestoreResult](),
		"delete-copies --json":    reflect.TypeFor[report.CopiesResult](),
		"privacy|terms --json":    reflect.TypeFor[report.LegalResult](),
		"progress":                reflect.TypeFor[progress.Event](),
	} {
		checkFields(t, sections, typ, section, own, "")
	}
}

// tableRows reads the rows of the markdown table that follows heading in
// section: first cell (without backticks) to the second.
func tableRows(t *testing.T, section, heading string) map[string]string {
	t.Helper()
	_, rest, ok := strings.Cut(section, heading+"\n")
	if !ok {
		t.Fatalf("no %q in the doc", heading)
	}
	rows := map[string]string{}
	n := 0 // lines of the table so far
	for _, line := range strings.Split(rest, "\n") {
		if !strings.HasPrefix(line, "|") {
			if n > 0 {
				break
			}
			continue
		}
		if n++; n <= 2 {
			continue // header and separator
		}
		cells := strings.Split(line, "|")
		first := strings.TrimSpace(cells[1])
		rows[strings.Trim(first, "`")] = strings.TrimSpace(cells[2])
	}
	return rows
}

// TestReasonCodesDocumented fails unless the Reason codes table has exactly
// one row per code, with the code's verdict, and the downgrade and skip
// codes are documented too.
func TestReasonCodesDocumented(t *testing.T) {
	sections := docSections(t)
	snake := regexp.MustCompile(`^[a-z]+(_[a-z]+)*$`)
	rows := tableRows(t, sections["scan --json"], "### Reason codes")
	for _, c := range scan.ReasonCodes {
		if !snake.MatchString(string(c)) {
			t.Errorf("code %q is not snake_case", c)
		}
		want, _ := scan.VerdictOf(c)
		got, ok := rows[string(c)]
		switch {
		case !ok:
			t.Errorf("reason code %q has no row in the Reason codes table", c)
		case got != want.String():
			t.Errorf("reason code %q: the table says %s, the code comes with %s", c, got, want)
		}
		delete(rows, string(c))
	}
	for code := range rows {
		t.Errorf("the Reason codes table has a row for %q, which is no code", code)
	}
	downgrades := tableRows(t, sections["scan --json"], "### Downgrades")
	for _, c := range scan.Downgrades {
		if _, ok := downgrades[string(c)]; !ok {
			t.Errorf("downgrade %q has no row in the Downgrades table", c)
		}
	}
	if len(downgrades) != len(scan.Downgrades) {
		t.Errorf("the Downgrades table has %d rows, there are %d downgrades", len(downgrades), len(scan.Downgrades))
	}
	for _, c := range scan.SkipCodes {
		if !documented(sections["clean --yes --json"], string(c)) {
			t.Errorf("skip code %q is not documented in the clean section of docs/cli-json.md", c)
		}
	}
}

// TestProgressEventsDocumented fails when an event kind is not in the
// progress section, or the phases table and the phases differ.
func TestProgressEventsDocumented(t *testing.T) {
	section := docSections(t)["progress"]
	for _, k := range progress.Kinds {
		if !documented(section, k) {
			t.Errorf("event %q is not documented", k)
		}
	}
	rows := tableRows(t, section, "once per repository, with `repo`; `fetch` is skipped with `--no-fetch`):")
	for _, p := range scan.Phases {
		if _, ok := rows[p]; !ok {
			t.Errorf("phase %q has no row in the phases table", p)
		}
		delete(rows, p)
	}
	for p := range rows {
		t.Errorf("the phases table has a row for %q, which is no phase", p)
	}
}

// TestLegalValuesDocumented fails when a kind of block or a source of a legal
// text is not in its section of docs/cli-json.md.
func TestLegalValuesDocumented(t *testing.T) {
	section := docSections(t)["privacy|terms --json"]
	for _, v := range append(legal.Sources, legal.BlockTypes...) {
		if !documented(section, v) {
			t.Errorf("%q is not documented", v)
		}
	}
}

// TestRestoreErrorCodesDocumented fails when a code of a refused restore is
// not in its section of docs/cli-json.md.
func TestRestoreErrorCodesDocumented(t *testing.T) {
	section := docSections(t)["restore ID|NAME --json"]
	for _, c := range scan.RestoreErrorCodes {
		if !documented(section, c) {
			t.Errorf("%q is not documented", c)
		}
	}
}

// TestProblemCodesDocumented fails when a problem code has no row in the
// problems section of docs/cli-json.md.
func TestProblemCodesDocumented(t *testing.T) {
	rows := tableRows(t, docSections(t)["problems"], "Problem codes:")
	for _, c := range scan.ProblemCodes {
		if _, ok := rows[c]; !ok {
			t.Errorf("problem %q has no row", c)
		}
		delete(rows, c)
	}
	for c := range rows {
		t.Errorf("the problems table has a row for %q, which is no problem code", c)
	}
}
