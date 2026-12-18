// Command report prints, for the README's opening image, the table `mobclean scan` prints, on part of
// the app's example data: the categories that fit the picture, so its totals are theirs alone.
//
//	go run ./scripts/readme-hero/report app/Fixtures/standard/scan.json
package main

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/PierreVieira/mobclean/internal/report"
	"github.com/PierreVieira/mobclean/internal/scan"
)

var shown = map[scan.Category]bool{scan.CatWorktree: true, scan.CatAVD: true, scan.CatToolchain: true}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: go run ./scripts/readme-hero/report <scan.json>")
		os.Exit(2)
	}
	if err := run(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var fixture report.ScanResult
	if err := json.Unmarshal(data, &fixture); err != nil {
		return err
	}
	var items []*scan.Item
	for _, row := range fixture.Items {
		known := false
		for _, v := range []scan.Verdict{scan.Keep, scan.Review, scan.Remove} {
			if v.String() == row.Verdict {
				row.Item.Verdict, known = v, true
			}
		}
		if !known {
			return fmt.Errorf("%s: unknown verdict %q", row.Item.ID, row.Verdict)
		}
		// A scan lists the devices of no task that it keeps only with --all: the example has no others.
		kept := row.Item.Verdict == scan.Keep && row.Item.Category == scan.CatAVD
		if shown[row.Item.Category] && !kept {
			items = append(items, row.Item)
		}
	}
	report.Table(os.Stdout, items, fixture.Repos)
	return nil
}
