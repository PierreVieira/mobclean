package scan

import (
	"go/ast"
	"go/parser"
	"go/token"
	"testing"
)

// TestEveryReasonCodeListed fails when a ReasonCode constant is declared but
// missing from ReasonCodes or SkipCodes, which the docs test reads.
func TestEveryReasonCodeListed(t *testing.T) {
	f, err := parser.ParseFile(token.NewFileSet(), "reasons.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	listed := map[ReasonCode]bool{}
	for _, c := range append(append([]ReasonCode{}, ReasonCodes...), SkipCodes...) {
		listed[c] = true
	}
	n := 0
	ast.Inspect(f, func(node ast.Node) bool {
		spec, ok := node.(*ast.ValueSpec)
		if !ok {
			return true
		}
		if id, ok := spec.Type.(*ast.Ident); !ok || id.Name != "ReasonCode" {
			return true
		}
		for _, v := range spec.Values {
			lit, ok := v.(*ast.BasicLit)
			if !ok {
				continue
			}
			n++
			if code := ReasonCode(lit.Value[1 : len(lit.Value)-1]); !listed[code] {
				t.Errorf("%s is declared but not in ReasonCodes or SkipCodes", code)
			}
		}
		return true
	})
	if n != len(listed) {
		t.Errorf("%d codes declared, %d listed", n, len(listed))
	}
}
