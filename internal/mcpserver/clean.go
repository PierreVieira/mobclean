package mcpserver

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/PierreVieira/mobclean/internal/applink"
)

// statusUnavailable is the one status the app doesn't give: it can't be reached.
const statusUnavailable = "app_unavailable"

// CleanInput is what clean takes: ids, and nothing that describes them. What the
// user reads in the app comes from the app's own scan.
type CleanInput struct {
	IDs []string `json:"ids" jsonschema:"the ids of the items, as a scan returned them, 200 at most"`
}

// CleanStatusInput is what clean_status takes.
type CleanStatusInput struct {
	RequestID string `json:"request_id" jsonschema:"the request_id clean returned"`
}

// CleanOutput is what clean and clean_status return.
type CleanOutput struct {
	// RequestID is missing when the app was never reached.
	RequestID string     `json:"request_id,omitempty"`
	Status    string     `json:"status" jsonschema:"checking, waiting (for the user) or removing: call clean_status. done: each item has its outcome. denied, expired, canceled, refused, app_unavailable: nothing was removed, unless hint says otherwise. failed: see reason"`
	Reason    string     `json:"reason,omitempty" jsonschema:"why it was refused, failed or unavailable"`
	Hint      string     `json:"hint" jsonschema:"what it means and what to do next"`
	ExpiresAt *time.Time `json:"expires_at,omitempty" jsonschema:"when the request closes by itself"`
	// Items are as the app's scan has them, which can differ from the agent's.
	Items      []applink.Item    `json:"items,omitempty"`
	UnknownIDs []string          `json:"unknown_ids,omitempty" jsonschema:"ids the app's scan doesn't list"`
	Problems   []applink.Problem `json:"problems,omitempty" jsonschema:"what the app's scan could not read, such as a failed git fetch"`
	FreedBytes int64             `json:"freed_bytes,omitempty"`
}

// addCleanTools lists the tools that ask the app. Each one waits for the user at
// most cfg.Wait, and the approval is never something a tool can give.
func (s *server) addCleanTools(srv *mcp.Server) {
	yes, no := true, false
	mcp.AddTool(srv, &mcp.Tool{Name: "clean", Title: "Ask to remove items",
		Annotations: &mcp.ToolAnnotations{DestructiveHint: &yes, OpenWorldHint: &yes},
		Description: "Ask the user to remove items, by the ids a scan returned. The mobclean app scans them again and shows them, and the user decides there. Only the user can let the app remove items that are safe to REMOVE without asking, in its settings; items to REVIEW always wait for them, unticked. " +
			"While the user decides, it returns status \"waiting\" and a request_id to pass to clean_status; the request closes after 10 minutes. An id the app doesn't find refuses the whole request." + untrustedInItems}, s.clean)
	mcp.AddTool(srv, &mcp.Tool{Name: "clean_status", Title: "Check a request to remove items",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true, DestructiveHint: &no, OpenWorldHint: &no},
		Description: "Wait for the user to answer a request made with clean, and for the removal to end, by its request_id." + untrustedInItems}, s.cleanStatus)
}

func (s *server) clean(ctx context.Context, _ *mcp.CallToolRequest, in CleanInput) (*mcp.CallToolResult, *CleanOutput, error) {
	ids, err := applink.CheckIDs(in.IDs)
	if err != nil {
		return nil, nil, err
	}
	r, err := s.cfg.App.Client.Clean(ctx, s.cfg.Connection.Agent, ids, s.cfg.Wait)
	return s.requested(r, err)
}

func (s *server) cleanStatus(ctx context.Context, _ *mcp.CallToolRequest, in CleanStatusInput) (*mcp.CallToolResult, *CleanOutput, error) {
	if err := applink.CheckRequestID(in.RequestID); err != nil {
		return nil, nil, err
	}
	r, err := s.cfg.App.Client.Status(ctx, s.cfg.Connection.Agent, in.RequestID, s.cfg.Wait)
	if r == nil {
		// Why: the app may go away after it took the request.
		r = &applink.Request{ID: in.RequestID}
	}
	return s.requested(r, err)
}

// requested is a tool's answer about a request. r can be set with an error: the
// request exists, and the app went away.
func (s *server) requested(r *applink.Request, err error) (*mcp.CallToolResult, *CleanOutput, error) {
	var gone *applink.Unavailable
	if errors.As(err, &gone) {
		s.cfg.Log.Warn("the app can't be asked", "why", gone.Why, "error", gone.Err)
		out := &CleanOutput{Status: statusUnavailable, Reason: string(gone.Why), Hint: unavailable(gone, r != nil)}
		if r != nil {
			out.RequestID = r.ID
		}
		return nil, out, nil
	}
	if err != nil && (r == nil || r.State == "") {
		return nil, nil, err
	}
	out := &CleanOutput{RequestID: r.ID, Status: string(r.State), Reason: r.Reason, Items: r.Items,
		UnknownIDs: r.UnknownIDs, Problems: r.Problems, FreedBytes: r.FreedBytes}
	if r.State == applink.Checking || r.State == applink.Waiting {
		out.ExpiresAt = &r.ExpiresAt
	}
	out.Hint = hint(r)
	if err != nil {
		// Why: the request is in the app, so the agent needs its id, whatever went
		// wrong while it was waited for.
		out.Hint = "The request was made, but waiting for it failed: " + err.Error() + ". Call clean_status with this request_id."
	}
	return nil, out, nil
}

func hint(r *applink.Request) string {
	nothing := "Nothing was removed. "
	if already(r) {
		// Why: the user can let safe items go without asking, and be asked about the
		// others of the same request.
		nothing = "The items with an outcome were handled before the user was asked, as they chose in mobclean: it says which were removed. Nothing else was. "
	}
	switch r.State {
	case applink.Checking:
		return "mobclean is checking the items again before it shows them to the user. Call clean_status with this request_id to wait."
	case applink.Waiting:
		if already(r) {
			return "The items with an outcome are over: mobclean didn't have to ask about them. The user has to answer in the mobclean app about the others: tell them. Call clean_status with this request_id to wait."
		}
		return "The user has to answer in the mobclean app: tell them. Call clean_status with this request_id to wait."
	case applink.Removing:
		return "mobclean is removing the items. Call clean_status with this request_id to wait."
	case applink.Done:
		h := "Over: the outcome of each item says what happened to it."
		for _, it := range r.Items {
			if it.OutcomeCode == "changed" {
				return h + " An item skipped as changed was no longer as mobclean had checked it: scan again and, if the user still wants it removed, ask again."
			}
		}
		return h
	case applink.Denied:
		return nothing + "The user did not allow it. Don't ask again for these items unless the user wants you to."
	case applink.Expired:
		return nothing + "The user did not answer in 10 minutes. Ask them before you send it again."
	case applink.Canceled:
		return nothing + "The request was canceled in mobclean, where the user disconnected this agent."
	case applink.Refused:
		if r.Reason == applink.ReasonUnknownIDs {
			return nothing + "mobclean doesn't find unknown_ids in its own scan, which covers the project folders set in the app: they are gone, or in a folder to add in its settings. Scan again."
		}
		return nothing + "mobclean's own scan, which ran git fetch first, keeps all of these items."
	case applink.Failed:
		if r.Reason == applink.ReasonScanFailed {
			return nothing + "mobclean could not scan the items again: " + r.Message
		}
		return "The removal broke halfway, so some items may be gone: " + r.Message + " Look at history, and scan again."
	}
	// Why: a status of a newer app, which this server can't explain.
	return "This server doesn't know the status " + string(r.State) + ". Look at history to see what was removed."
}

// already tells whether some of the request's items are over while it is not, or
// though the user approved nothing.
func already(r *applink.Request) bool {
	return slices.ContainsFunc(r.Items, func(it applink.Item) bool { return it.Outcome != "" })
}

// unavailable explains an app out of reach. asked tells whether it had the request.
func unavailable(u *applink.Unavailable, asked bool) string {
	var why string
	switch u.Why {
	case applink.NotRunning:
		why = "The mobclean app is closed. Ask the user to open it."
		if u.Opened {
			why = "The mobclean app is closed, and a new request could not open it in 10 seconds. Ask the user to open it."
		}
	case applink.NotTrusted:
		why = "The mobclean app that is open and this server don't belong together. mobclean may have been updated, or another copy of it may be open: ask the user to have only one open, and to restart this agent's session if it goes on."
	case applink.NotReady:
		why = "The mobclean app is open, with its setup unfinished. Ask the user to finish it."
	default:
		why = "The mobclean app did not answer. Ask the user to open it again."
	}
	if asked || u.Sent && u.Why != applink.NotReady {
		return why + " The app may have the request already: look there and at history before you send it again."
	}
	return strings.Join([]string{"Nothing was removed.", why, "Then send the request again."}, " ")
}
