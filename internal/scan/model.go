package scan

// Verdict is what mobclean decided for one item.
type Verdict int

const (
	// Keep means the item is in use or still needed; it is never removed.
	Keep Verdict = iota
	// Review means removing it may lose something; only removed with --include-review.
	Review
	// Remove means everything in it is safe somewhere else (merged, pushed or regenerable).
	Remove
)

func (v Verdict) String() string {
	switch v {
	case Remove:
		return "REMOVE"
	case Review:
		return "REVIEW"
	default:
		return "KEEP"
	}
}

// Category groups items in the report.
type Category string

const (
	CatWorktree    Category = "Git worktrees"
	CatLeftover    Category = "Leftover worktree folders"
	CatAVD         Category = "Android emulators"
	CatSimulator   Category = "iOS simulators"
	CatDerivedData Category = "Xcode DerivedData"
	CatXcode       Category = "Xcode leftovers"
	CatToolchain   Category = "Old toolchain versions"
	CatAgentData   Category = "Agent data"
)

// CategoryOrder is the order of the report.
var CategoryOrder = []Category{CatWorktree, CatLeftover, CatAVD, CatSimulator, CatDerivedData, CatXcode, CatToolchain, CatAgentData}

// Item is one thing mobclean can remove.
type Item struct {
	Category Category `json:"category"`
	Name     string   `json:"name"`
	Path     string   `json:"path"`
	Bytes    int64    `json:"bytes"`
	Verdict  Verdict  `json:"-"`
	Reason   string   `json:"reason"`

	// remove deletes the item. Nil for items that are only reported.
	remove func() error
}

// CanRemove tells whether mobclean knows how to delete the item.
func (it *Item) CanRemove() bool { return it.remove != nil }

// Delete removes the item from the disk.
func (it *Item) Delete() error { return it.remove() }
