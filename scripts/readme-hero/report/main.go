// Command report prints, for the README's opening image, what `mobclean scan` prints for the app's
// example data: the real table, on items that are nobody's.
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

// shown are the categories that fit the picture.
var shown = map[scan.Category]bool{"Git worktrees": true, "Android emulators": true, "Old toolchain versions": true}

func main() {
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
		for _, v := range []scan.Verdict{scan.Keep, scan.Review, scan.Remove} {
			if v.String() == row.Verdict {
				row.Item.Verdict = v
			}
		}
		// A scan lists the devices and toolchains it keeps only with --all.
		kept := row.Item.Verdict == scan.Keep && row.Item.Category != "Git worktrees"
		if shown[row.Item.Category] && !kept {
			items = append(items, row.Item)
		}
	}
	report.Table(os.Stdout, items, fixture.Repos)
	return nil
}
