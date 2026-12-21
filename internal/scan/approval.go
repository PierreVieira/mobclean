package scan

import (
	"errors"
	"fmt"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Approval is the decision an item had when the user approved its removal.
// It holds the reason's code, never its text: the text counts days and
// commits, so it changes while the decision does not.
type Approval struct {
	// Verdict is REMOVE, REVIEW or KEEP (a device the user recreated); one this
	// version doesn't know matches no item.
	Verdict    string     `json:"verdict"`
	ReasonCode ReasonCode `json:"reason_code"`
}

// Target is an item clean --id names: ID[@COMMIT][=VERDICT:REASON_CODE].
type Target struct {
	ID string
	// Commit is where the caller saw a branch; empty when not given.
	Commit string
	// Approved is the decision the caller saw; nil when not given.
	Approved *Approval
}

// Why: any verdict and code of this shape are taken, known or not. One of
// another version matches no item, so its item is skipped, and the rest of the
// clean goes on.
var approvalFormat = regexp.MustCompile(`^([A-Z]+(?:_[A-Z]+)*):([a-z0-9]+(?:_[a-z0-9]+)*)$`)

// ParseTarget reads one value of --id.
func ParseTarget(arg string) (Target, error) {
	name, approval, approved := strings.Cut(arg, "=")
	id, commit, at := strings.Cut(name, "@")
	t := Target{ID: id, Commit: strings.ToLower(commit)}
	if at && !isCommit(commit) {
		return t, fmt.Errorf("--id %s: what follows @ must be a commit hash, at least 7 characters of it", arg)
	}
	if !approved {
		return t, nil
	}
	parts := approvalFormat.FindStringSubmatch(approval)
	if id == "" || parts == nil {
		return t, fmt.Errorf("--id %s: what follows = must be the verdict and reason_code the scan printed, such as REMOVE:pr_merged", arg)
	}
	t.Approved = &Approval{Verdict: parts[1], ReasonCode: ReasonCode(parts[2])}
	return t, nil
}

// isCommit tells whether s is a commit hash, whole or at least 7 of its characters.
func isCommit(s string) bool {
	if len(s) < 7 || len(s) > 64 {
		return false
	}
	return strings.Trim(strings.ToLower(s), "0123456789abcdef") == ""
}

// same tells whether both name one item, at one commit, with one approval.
func (t Target) same(o Target) bool {
	if t.ID != o.ID || t.Commit != o.Commit || (t.Approved == nil) != (o.Approved == nil) {
		return false
	}
	return t.Approved == nil || *t.Approved == *o.Approved
}

// skip completes the skip of the item t names. When t states an approval, it
// says the item's decision now too.
func (t Target) skip(it *Item, s Skip) Skip {
	s.ID, s.Name = t.ID, it.Name
	if t.Approved != nil {
		s.ItemVerdict, s.ItemReason, s.ItemReasonCode, s.ItemDowngrade = it.Verdict.String(), it.Reason, it.ReasonCode, it.Downgrade
	}
	return s
}

// ParseTargets reads the values of clean's --id, and checks them and --agent.
// agent is nil when --agent was not given. An error is a usage error.
func ParseTargets(args []string, agent *string) ([]Target, error) {
	var targets []Target
	type given struct {
		Target
		arg string
	}
	seen := map[string]given{}
	for _, arg := range args {
		t, err := ParseTarget(arg)
		if err != nil {
			return nil, err
		}
		// Why: Select takes the first of a repeated id; an approval in the
		// other one must not be lost.
		if first, ok := seen[t.ID]; ok && !first.same(t) && (first.Approved != nil || t.Approved != nil) {
			return nil, fmt.Errorf("--id %s is given twice, as %s and as %s", t.ID, first.arg, arg)
		}
		seen[t.ID] = given{t, arg}
		if agent != nil && t.Approved == nil {
			return nil, fmt.Errorf("--id %s: with --agent, every id needs what was approved: ID=VERDICT:REASON_CODE", arg)
		}
		targets = append(targets, t)
	}
	if agent == nil {
		return targets, nil
	}
	if len(args) == 0 {
		return nil, errors.New("--agent needs --id: an agent's clean removes only the items approved")
	}
	if !isAgentName(*agent) {
		return nil, errors.New("--agent must be a connection's name, such as claude-code: up to 100 bytes, with no control characters")
	}
	return targets, nil
}

// isAgentName tells whether s can be recorded as an agent's connection.
func isAgentName(s string) bool {
	// Why: the name is printed on terminals, one record per line.
	return s != "" && len(s) <= 100 && utf8.ValidString(s) && strings.TrimSpace(s) == s &&
		!strings.ContainsFunc(s, func(r rune) bool { return !unicode.IsPrint(r) })
}

// SetAgent notes which agent connection asked for the items, and in which
// request (nil when the caller didn't say), for the history.
func SetAgent(items []*Item, agent string, req *AgentRequest) {
	for _, it := range items {
		it.agent, it.request = agent, req
	}
}

// changed tells whether the item's decision is no longer the one approved.
func (a *Approval) changed(it *Item) bool {
	return a != nil && (a.Verdict != it.Verdict.String() || a.ReasonCode != it.ReasonCode)
}
