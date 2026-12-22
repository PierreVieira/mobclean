package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/PierreVieira/mobclean/internal/legal"
	"github.com/PierreVieira/mobclean/internal/report"
)

// runLegal runs mobclean privacy or terms against a local site that answers with body.
func runLegal(t *testing.T, home, body string, text legal.Text, args ...string) (code int, stdout, stderr string, asked []string) {
	t.Helper()
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked = append(asked, r.URL.Path)
		_, _ = w.Write([]byte(body))
	}))
	defer s.Close()
	t.Setenv("MOBCLEAN_SITE", s.URL+"/")
	t.Setenv("MOBCLEAN_HOME", home)
	t.Setenv("LC_ALL", "pt_BR.UTF-8")
	out, err := os.Create(filepath.Join(t.TempDir(), "stdout"))
	if err != nil {
		t.Fatal(err)
	}
	defer out.Close()
	var errs bytes.Buffer
	code = legalText(text, args, out, &errs)
	b, err := os.ReadFile(out.Name())
	if err != nil {
		t.Fatal(err)
	}
	return code, string(b), errs.String(), asked
}

func TestLegalTextPrintsTheSitesTextAndKeepsIt(t *testing.T) {
	home := t.TempDir()
	body := "---\ntitle: Novo\nupdated: 2099-01-02\n---\n\nTexto.\n"
	code, out, errs, asked := runLegal(t, home, body, legal.Terms)
	if want := "Novo\nAtualizado em 2 de janeiro de 2099\n\nTexto.\n"; code != 0 || out != want || errs != "" {
		t.Errorf("exit %d, %q, %q", code, out, errs)
	}
	if len(asked) != 1 || asked[0] != "/legal/terms.pt-BR.md" {
		t.Errorf("asked %v", asked)
	}
	code, out, _, asked = runLegal(t, home, body, legal.Terms, "--offline")
	if code != 0 || !strings.HasPrefix(out, "Novo\n") || len(asked) != 0 {
		t.Errorf("--offline: exit %d, %q, asked %v", code, out, asked)
	}
}

func TestLegalTextSaysWhenItIsACopy(t *testing.T) {
	code, out, errs, _ := runLegal(t, t.TempDir(), "<html>", legal.Privacy, "--lang", "es")
	if code != 0 || !strings.HasPrefix(out, "Política de privacidad\n") || !strings.Contains(errs, "note: ") {
		t.Errorf("exit %d, %.40q, %q", code, out, errs)
	}
}

func TestLegalTextJSON(t *testing.T) {
	read := func(args ...string) (int, report.LegalResult, string) {
		t.Helper()
		code, out, errs, _ := runLegal(t, t.TempDir(), "<html>", legal.Privacy, append(args, "--json")...)
		var r report.LegalResult
		if err := json.Unmarshal([]byte(out), &r); err != nil {
			t.Fatalf("%v in %q", err, out)
		}
		return code, r, errs
	}
	code, r, errs := read()
	if code != 0 || r.Text != legal.Privacy || r.Language != "pt-BR" || r.Source != legal.FromRelease || len(r.Blocks) == 0 || errs != "" {
		t.Errorf("exit %d, %+v, %q", code, r, errs)
	}
	for _, args := range [][]string{{"--lang", "fr"}, {"--nope"}, {"extra"}} {
		if code, r, _ := read(args...); code != 2 || r.Error == "" || r.Document != nil {
			t.Errorf("%v: exit %d, %+v", args, code, r)
		}
	}
}
