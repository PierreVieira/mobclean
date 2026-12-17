package main

import (
	"encoding/json"
	"os"
	"reflect"
	"regexp"
	"strings"
	"testing"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

// docSections splits docs/cli-json.md on its "## " headings.
func docSections(t *testing.T) map[string]string {
	t.Helper()
	doc, err := os.ReadFile("docs/cli-json.md")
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
	own := map[reflect.Type]string{reflect.TypeFor[scan.DeviceConfig](): "device"}
	for section, typ := range map[string]reflect.Type{
		"scan --json":             reflect.TypeFor[[]report.ScanRow](),
		"clean --yes --json":      reflect.TypeFor[report.CleanResult](),
		"history --json":          reflect.TypeFor[[]scan.HistoryRecord](),
		"recreate ID|NAME --json": reflect.TypeFor[report.RecreateResult](),
	} {
		checkFields(t, sections, typ, section, own, "")
	}
}

// TestReasonCodesDocumented fails when a reason code is added without a row
// in docs/cli-json.md, or is not snake_case, or is listed twice.
func TestReasonCodesDocumented(t *testing.T) {
	sections := docSections(t)
	snake := regexp.MustCompile(`^[a-z]+(_[a-z]+)*$`)
	seen := map[scan.ReasonCode]bool{}
	for _, c := range scan.ReasonCodes {
		if seen[c] {
			t.Errorf("code %q listed twice", c)
		}
		seen[c] = true
		if !snake.MatchString(string(c)) {
			t.Errorf("code %q is not snake_case", c)
		}
		if !documented(sections["scan --json"], string(c)) {
			t.Errorf("reason code %q is not documented in the scan section of docs/cli-json.md", c)
		}
	}
	for _, c := range scan.SkipCodes {
		if !documented(sections["clean --yes --json"], string(c)) {
			t.Errorf("skip code %q is not documented in the clean section of docs/cli-json.md", c)
		}
	}
}
