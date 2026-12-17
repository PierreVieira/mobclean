//go:build !darwin

package scan

// readCloneInfo reports no clones off macOS: every block counts, as with du.
func readCloneInfo(string, *fileUsage) {}
