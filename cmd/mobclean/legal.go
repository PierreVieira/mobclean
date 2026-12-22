package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"github.com/PierreVieira/mobclean/internal/legal"
	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

const legalUsage = `Usage: mobclean %s [--lang LANGUAGE] [--offline] [--json]

Prints mobclean's %s. It asks mobclean.app for the current text and
shows the copy it has when the site doesn't answer.

`

// maxTextWidth keeps lines readable in a wide terminal.
const maxTextWidth = 80

// legalText prints the privacy policy or the terms of use.
func legalText(text legal.Text, args []string, stdout *os.File, stderr io.Writer) int {
	wantsJSON := flagOn(args, "json")
	fail := func(msg string, code int) int {
		if wantsJSON {
			_ = report.WriteJSON(stdout, report.LegalResult{Error: msg})
		} else {
			fmt.Fprintln(stderr, "mobclean:", msg)
		}
		return code
	}
	languages := strings.Join(legal.Languages, ", ")
	fs := flag.NewFlagSet("mobclean "+string(text), flag.ContinueOnError)
	fs.SetOutput(stderr)
	lang := fs.String("lang", "", "`language` to read in: "+languages+" (default: the system's, or en)")
	offline := fs.Bool("offline", false, "show the copy on this Mac without asking mobclean.app")
	asJSON := fs.Bool("json", false, "print the text as JSON")
	fs.Usage = func() {
		name := "privacy policy"
		if text == legal.Terms {
			name = "terms of use"
		}
		fmt.Fprintf(stderr, legalUsage, text, name)
		fs.PrintDefaults()
	}
	if wantsJSON {
		fs.SetOutput(io.Discard)
	}
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return fail(err.Error(), 2)
	}
	if fs.NArg() > 0 {
		return fail(string(text)+" takes no arguments", 2)
	}
	language, ok := legal.MatchLanguage(*lang)
	switch {
	case *lang == "":
		language = legal.SystemLanguage(os.Getenv, macOSLanguages)
	case !ok:
		return fail(fmt.Sprintf("no text in %q: --lang takes %s", *lang, languages), 2)
	}

	reader := legalReader()
	var doc *legal.Document
	var source string
	var siteErr, err error
	if *offline {
		doc, source, err = reader.Local(text, language)
	} else {
		doc, source, siteErr, err = reader.Read(context.Background(), text, language)
	}
	if err != nil {
		return fail(err.Error(), 1)
	}
	if *asJSON {
		err = report.WriteJSON(stdout, report.LegalResult{Text: text, Language: language, Source: source, Document: doc})
	} else {
		err = legal.Print(stdout, doc, language, terminalStyle(stdout))
		if siteErr != nil {
			fmt.Fprintf(stderr, "\nnote: couldn't get the current text from mobclean.app; this is the copy on this Mac\n")
		}
	}
	if err != nil {
		return fail(err.Error(), 1)
	}
	return 0
}

// legalReader asks mobclean.app, and saves its texts next to the history.
// MOBCLEAN_SITE names another site, to try the download against a local server.
func legalReader() legal.Reader {
	r := legal.Reader{Site: legal.Site, Timeout: legal.DefaultTimeout}
	if s := os.Getenv("MOBCLEAN_SITE"); s != "" {
		r.Site = strings.TrimRight(s, "/")
	}
	if history, err := scan.HistoryPath(); err == nil {
		r.Dir = filepath.Join(filepath.Dir(history), "legal")
	}
	return r
}

// macOSLanguages are the languages of System Settings, the preferred one first.
func macOSLanguages() []string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	// Prints a property list: ("pt-BR", "en-US"), one language per line.
	out, err := exec.CommandContext(ctx, "/usr/bin/defaults", "read", "-g", "AppleLanguages").Output()
	if err != nil {
		return nil
	}
	return strings.FieldsFunc(string(out), func(r rune) bool { return strings.ContainsRune("()\", \n", r) })
}

// terminalStyle wraps and styles text in a terminal, and leaves it plain in a pipe.
func terminalStyle(f *os.File) legal.Style {
	var size struct{ rows, cols, x, y uint16 }
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), syscall.TIOCGWINSZ, uintptr(unsafe.Pointer(&size)))
	if errno != 0 {
		return legal.Style{}
	}
	style := legal.Style{Width: maxTextWidth, Color: os.Getenv("NO_COLOR") == "" && os.Getenv("TERM") != "dumb"}
	if size.cols > 0 && int(size.cols) < style.Width {
		style.Width = int(size.cols)
	}
	return style
}
