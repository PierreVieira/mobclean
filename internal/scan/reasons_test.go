package scan

import (
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"strings"
	"testing"
)

// packageFiles parses the package's non-test files.
func packageFiles(t *testing.T) []*ast.File {
	t.Helper()
	pkgs, err := parser.ParseDir(token.NewFileSet(), ".", func(fi fs.FileInfo) bool {
		return !strings.HasSuffix(fi.Name(), "_test.go")
	}, 0)
	if err != nil {
		t.Fatal(err)
	}
	var files []*ast.File
	for _, p := range pkgs {
		for _, f := range p.Files {
			files = append(files, f)
		}
	}
	return files
}

// TestEveryReasonCodeListed fails when a ReasonCode constant, in any file of
// the package, is missing from the lists the docs test reads.
func TestEveryReasonCodeListed(t *testing.T) {
	listed := map[ReasonCode]bool{}
	for _, list := range [][]ReasonCode{ReasonCodes, SkipCodes, Downgrades} {
		for _, c := range list {
			// checked_out is both why a branch is kept and why clean skipped it.
			if listed[c] && c != CodeCheckedOut {
				t.Errorf("%s listed twice", c)
			}
			listed[c] = true
		}
	}
	n := 0
	for _, f := range packageFiles(t) {
		ast.Inspect(f, func(node ast.Node) bool {
			spec, ok := node.(*ast.ValueSpec)
			if !ok {
				return true
			}
			if id, ok := spec.Type.(*ast.Ident); !ok || id.Name != "ReasonCode" {
				return true
			}
			for _, v := range spec.Values {
				if lit, ok := v.(*ast.BasicLit); ok {
					n++
					if code := ReasonCode(strings.Trim(lit.Value, `"`)); !listed[code] {
						t.Errorf("%s is declared but not listed", code)
					}
				}
			}
			return true
		})
	}
	if n != len(listed) {
		t.Errorf("%d codes declared, %d listed", n, len(listed))
	}
}

// TestEveryItemHasAReasonCode fails when an Item is built with a verdict but
// no reason code, which scan --json would print as "".
func TestEveryItemHasAReasonCode(t *testing.T) {
	for _, f := range packageFiles(t) {
		ast.Inspect(f, func(node ast.Node) bool {
			lit, ok := node.(*ast.CompositeLit)
			if !ok {
				return true
			}
			if id, ok := lit.Type.(*ast.Ident); !ok || id.Name != "Item" {
				return true
			}
			keys := map[string]bool{}
			for _, el := range lit.Elts {
				if kv, ok := el.(*ast.KeyValueExpr); ok {
					if k, ok := kv.Key.(*ast.Ident); ok {
						keys[k.Name] = true
					}
				}
			}
			if keys["Verdict"] && !keys["ReasonCode"] {
				t.Errorf("%s: an Item with a Verdict and no ReasonCode", f.Name.Name)
			}
			return true
		})
	}
}

// checkCodeVerdict fails when a decision pairs a code with another verdict
// than the one docs/cli-json.md gives it.
func checkCodeVerdict(t *testing.T, v Verdict, code ReasonCode) {
	t.Helper()
	want, ok := VerdictOf(code)
	if !ok {
		t.Errorf("unknown code %q", code)
	} else if v != want {
		t.Errorf("%s comes with %s, but the table says %s", code, v, want)
	}
}
