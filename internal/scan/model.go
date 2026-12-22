package scan

// Verdict is what mobclean decided for one item.
type Verdict int

const (
	// Keep means the item is in use or still needed; it is never removed.
	Keep Verdict = iota
	// Review means removing it may lose something; only removed with --include-review or
	// by its ID (ByIDOnly ones only by ID).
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
	CatBranch      Category = "Git branches"
	CatAVD         Category = "Android emulators"
	CatSimulator   Category = "iOS simulators"
	CatDerivedData Category = "Xcode DerivedData"
	CatXcode       Category = "Xcode leftovers"
	CatToolchain   Category = "Old toolchain versions"
	CatAgentData   Category = "Agent data"
	CatBuildCache  Category = "Build caches"
)

// CategoryOrder is the order of the report.
var CategoryOrder = []Category{CatWorktree, CatLeftover, CatBranch, CatAVD, CatSimulator, CatDerivedData, CatXcode, CatToolchain, CatBuildCache, CatAgentData}

// Item is one thing mobclean can remove.
type Item struct {
	// ID is stable across scans: pass it to clean --id.
	ID       string   `json:"id"`
	Category Category `json:"category"`
	Name     string   `json:"name"`
	Path     string   `json:"path"`
	Bytes    int64    `json:"bytes"`
	Verdict  Verdict  `json:"-"`
	Reason   string   `json:"reason"`
	// ReasonCode is Reason as a stable code, for programs to translate and group.
	ReasonCode ReasonCode `json:"reason_code"`
	// Downgrade says why a REMOVE decision was lowered to REVIEW; empty when it was not.
	Downgrade ReasonCode `json:"downgrade,omitempty"`
	// ByIDOnly marks a REVIEW item --include-review leaves: a cache in use day to
	// day, which only naming it removes.
	ByIDOnly bool `json:"by_id_only,omitempty"`
	// BackupRef is where clean saved a worktree's uncommitted work, or a
	// deleted branch's commit.
	BackupRef string `json:"backup_ref,omitempty"`
	// Device is how to make a removed emulator or simulator again. Left out
	// of scan output (an emulator's whole config.ini); clean and history carry it.
	Device *DeviceConfig `json:"-"`
	// Details are the facts behind the verdict, by category.
	Details Details `json:"details"`

	// repo is a worktree's or branch's repository, kept in the history so restore finds it.
	repo string
	// head is a worktree's or branch's commit, kept in the history so restore
	// can make the branch again.
	head string
	// gitConfig is a deleted branch's settings, kept in the history.
	gitConfig []string
	// taskKey groups the items of one task, for Details.Linked.
	taskKey string
	// remove deletes the item. Nil for items that are only reported.
	remove func() error
	// recreated marks a KEEP that an explicit --id may still remove: the user
	// asked for the device or worktree back, and can let it go again.
	recreated bool
	// approved is the decision the user approved, and agent the connection that
	// asked, both kept in the history. Empty when clean was not told.
	approved *Approval
	agent    string
	request  *AgentRequest
	// spare is a folder inside Path that removal leaves, and Bytes leaves out.
	spare string
	// usage is what removing it frees, kept to add up items that share APFS
	// clones. Nil when the size came from elsewhere (simctl).
	usage *usage
}

// TotalBytes is what removing all the items frees. It can be more than the
// sum of their sizes: blocks cloned between two items are freed only when
// both go, so neither item's own size counts them.
func TotalBytes(items []*Item) int64 {
	var sets []*usage
	var other int64
	for _, it := range items {
		if it.usage != nil {
			sets = append(sets, it.usage)
		} else {
			other += it.Bytes
		}
	}
	return other + freedTogether(sets...)
}

// CanRemove tells whether mobclean knows how to delete the item.
func (it *Item) CanRemove() bool { return it.remove != nil }

// Delete removes the item from the disk.
func (it *Item) Delete() error { return it.remove() }

// NewItem makes an item that remove deletes, for tests of code that removes
// items outside this package.
func NewItem(id, name, path string, verdict Verdict, code ReasonCode, remove func() error) *Item {
	return &Item{ID: id, Name: name, Path: path, Verdict: verdict, ReasonCode: code, remove: remove}
}
