package scan

import "strings"

// slug normalizes a task name so "BiblePlanner_watch_page", "watch-page" and
// "feature/watch-page" compare equal.
func slug(s string) string {
	var b strings.Builder
	lastDash := true
	for _, r := range strings.ToLower(s) {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			b.WriteRune(r)
			lastDash = false
		default:
			if !lastDash {
				b.WriteByte('-')
				lastDash = true
			}
		}
	}
	return strings.TrimSuffix(b.String(), "-")
}

// branchSlug is the slug of a branch's last path segment: feature/foo-bar -> foo-bar.
func branchSlug(branch string) string {
	if i := strings.LastIndex(branch, "/"); i >= 0 {
		branch = branch[i+1:]
	}
	return slug(branch)
}

// deviceSlugCandidates lists the task slugs a device name could stand for,
// longest first: "BiblePlanner_watch_page" -> "bibleplanner-watch-page", "watch-page".
// A one-word suffix ("page") is left out: it would match unrelated branches.
func deviceSlugCandidates(name string) []string {
	var out []string
	seen := map[string]bool{}
	add := func(s string, needsDash bool) {
		s = slug(s)
		if s == "" || seen[s] || (needsDash && !strings.Contains(s, "-")) {
			return
		}
		seen[s] = true
		out = append(out, s)
	}
	add(name, false)
	for i, r := range name {
		if r == '_' || r == '-' || r == ' ' {
			add(name[i+1:], true)
		}
	}
	return out
}

// deviceTaskSlug returns the slug a device stands for: with prefixes given, only a
// name starting with one of them counts, and the rest of the name is the task.
func deviceTaskSlugs(name string, prefixes []string) []string {
	if len(prefixes) == 0 {
		return deviceSlugCandidates(name)
	}
	for _, p := range prefixes {
		if strings.HasPrefix(name, p) && len(name) > len(p) {
			return []string{slug(name[len(p):])}
		}
	}
	return nil
}
