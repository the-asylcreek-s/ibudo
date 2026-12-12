package server

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"ibudo-remote/gitrepository"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/git"
)

// diff.open shows a repository state in a Diff pane in the sender's slot, or
// brings forward the pane that already shows it. The prepare phase resolves a
// stash with no lock held; the run phase writes the rows. The server stores the
// context as the app sent it and reads only the fields named below.

const diffStashTimeoutMS = 5000

var (
	stashRefPattern = regexp.MustCompile(`^stash@\{(0|[1-9][0-9]*)\}$`)
	objectIDPattern = regexp.MustCompile(`^([0-9a-f]{40}|[0-9a-f]{64})$`)
)

type diffOpenArguments struct {
	WorkspaceTabID string          `json:"workspaceTabID"`
	SourcePaneID   string          `json:"sourcePaneID"`
	Diff           json.RawMessage `json:"diff"`
}

// diffContext is the part of the app's DiffPaneContext the server reads.
type diffContext struct {
	RepoRoot             string          `json:"repoRoot"`
	RepositoryID         json.RawMessage `json:"repositoryID"`
	SourceWorkspaceID    string          `json:"sourceWorkspaceID"`
	SourceWorkspaceTabID string          `json:"sourceWorkspaceTabID"`
	SourcePaneContentID  string          `json:"sourcePaneContentID"`
	SelectedFile         *string         `json:"selectedFile"`
	CapturedSource       json.RawMessage `json:"capturedSource"`
}

type diffCapturedSource struct {
	Kind     string  `json:"kind"`
	ObjectID string  `json:"objectID"`
	Ref      string  `json:"ref"`
	Base     *string `json:"base"`
	Against  *string `json:"against"`
}

// captured is the captured source; the zero value when it does not decode. A
// row saved before IBD-357 calls the uncommitted diff "working_tree".
func (d *diffContext) captured() (source diffCapturedSource) {
	_ = json.Unmarshal(d.CapturedSource, &source)
	if source.Kind == "working_tree" {
		source.Kind = "uncommitted"
	}
	return source
}

// parseDiffOpen checks the arguments with no database: both phases call it.
func parseDiffOpen(arguments json.RawMessage) (*diffOpenArguments, *diffContext, error) {
	args := decodeSessionRequest[diffOpenArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" {
		return nil, nil, sessionRefusal("invalid_request")
	}
	invalid := sessionRefusal("invalid_diff")
	var diff diffContext
	if !isJSONObject(args.Diff) || json.Unmarshal(args.Diff, &diff) != nil ||
		!isJSONObject(diff.RepositoryID) || !isJSONObject(diff.CapturedSource) ||
		diff.SourceWorkspaceTabID != args.WorkspaceTabID || !strings.HasPrefix(diff.RepoRoot, "/") {
		return nil, nil, invalid
	}
	if !validCapturedDiffSource(diff.CapturedSource) {
		return nil, nil, invalid
	}
	return args, &diff, nil
}

func validCapturedDiffSource(raw json.RawMessage) bool {
	source := decodeSessionRequest[diffCapturedSource](bytes.NewReader(raw))
	var fields map[string]json.RawMessage
	if source == nil || json.Unmarshal(raw, &fields) != nil {
		return false
	}
	switch source.Kind {
	case "uncommitted":
		return len(fields) == 1
	case "branch":
		return fields["objectID"] == nil && fields["ref"] == nil
	case "commit":
		return len(fields) == 2 && objectIDPattern.MatchString(source.ObjectID)
	case "stash":
		return len(fields) == 3 && stashRefPattern.MatchString(source.Ref) && objectIDPattern.MatchString(source.ObjectID)
	default:
		return false
	}
}

func isJSONObject(raw json.RawMessage) bool {
	return bytes.HasPrefix(bytes.TrimSpace(raw), []byte("{"))
}

// isSSHRepository reports whether the repository identity names an SSH endpoint.
func (d *diffContext) isSSHRepository() bool {
	var identity struct {
		Endpoint struct {
			SSH json.RawMessage `json:"ssh"`
		} `json:"endpoint"`
	}
	return json.Unmarshal(d.RepositoryID, &identity) == nil && len(identity.Endpoint.SSH) > 0
}

func diffOpenPrepare(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
	args, diff, err := parseDiffOpen(arguments)
	if err != nil {
		return nil, err
	}
	source := diff.captured()
	if source.Kind != "stash" {
		return arguments, nil
	}
	var git git.Executor
	if diff.isSSHRepository() {
		if git, err = h.diffSSHGit(ctx, args.WorkspaceTabID, diff.SourcePaneContentID); err != nil {
			return nil, err
		}
	} else {
		git = h.git.Executor
	}
	resolved, err := resolveStashObject(ctx, git, diff.RepoRoot, source.Ref)
	if err != nil {
		return nil, err
	}
	// A gone stash and a reordered one are the same refusal.
	if resolved != source.ObjectID {
		return nil, sessionRefusal("stash_not_found")
	}
	return arguments, nil
}

// diffSSHGit is the git service of the connection the SSH pane is bound to. The
// pane is read under the session locks, which are released before any git call.
func (h *hostServices) diffSSHGit(ctx context.Context, tabID, paneID string) (git.Executor, error) {
	source, err := h.readLinkSource(ctx, &linkOpenArguments{WorkspaceTabID: tabID, SourcePaneID: paneID})
	if errors.Is(err, sessionRefusal("source_pane_not_found")) || errors.Is(err, sessionRefusal("source_pane_not_in_tab")) ||
		(err == nil && source.kind != "sshTerminal") {
		return nil, sessionRefusal("invalid_diff")
	}
	if err != nil {
		return nil, err
	}
	resource := source.resource
	if h.owner == nil || resource == nil {
		return nil, sessionRefusal("helper_unavailable")
	}
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	c := h.owner.sshConnections[resource.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != resource.Generation {
		return nil, sessionRefusal("stale_context")
	}
	s := c.snapshot
	if s.Closed || s.State != sshConnected || s.Helper == nil || s.Helper.State != "ready" || c.git == nil {
		return nil, sessionRefusal("helper_unavailable")
	}
	return c.git.Executor, nil
}

// resolveStashObject returns the commit id the stash ref names in the repository
// rooted at root.
func resolveStashObject(ctx context.Context, git git.Executor, root, ref string) (string, error) {
	discovery := git.Execute(ctx, gitrepository.Request{Method: "git.discover", CWD: root}, nil, func(gitrepository.Event) error { return nil })
	token := ""
	for _, repository := range discovery.Repositories {
		if repository.Root == root {
			token = repository.Token
		}
	}
	if discovery.ExitCode != 0 || token == "" {
		return "", sessionRefusal("git_unavailable")
	}
	var stdout strings.Builder
	result := git.Execute(ctx, gitrepository.Request{
		Method: "git.run", Repository: token, Root: root, Arguments: []string{"rev-parse", "--verify", ref + "^{commit}"},
		TimeoutMS: diffStashTimeoutMS, StdoutLimit: 128,
	}, nil, func(event gitrepository.Event) error {
		if event.Kind == "stdout" {
			stdout.Write(event.Data)
		}
		return nil
	})
	switch {
	case result.TimedOut:
		return "", sessionRefusal("git_timeout")
	case result.Code != "":
		return "", sessionRefusal("git_unavailable")
	case result.ExitCode != 0:
		return "", sessionRefusal("stash_not_found")
	}
	return strings.TrimSpace(stdout.String()), nil
}

func diffOpen(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args, diff, err := parseDiffOpen(arguments)
	if err != nil {
		return nil, err
	}
	var workspaceID string
	err = tx.QueryRowContext(ctx, "SELECT workspace_id FROM session_workspace_tabs WHERE id = ?", args.WorkspaceTabID).Scan(&workspaceID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, sessionRefusal("tab_not_found")
	}
	if err != nil {
		return nil, err
	}
	if diff.SourceWorkspaceID != workspaceID {
		return nil, sessionRefusal("invalid_diff")
	}
	panes, err := readTabPanes(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	layout, layoutVersion, err := readTabLayout(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	state := &layout.LayoutState
	for _, pane := range panes {
		if pane.Kind != "diff" {
			continue
		}
		held := state.SlotHolding(pane.ID)
		stored := storedDiffContext(pane.Payload)
		if held == nil || stored == nil || !sameDiffIdentity(stored, diff) {
			continue
		}
		effect := &sessionEffect{created: paneCreated(pane.ID, held.ID, "reused")}
		if err := activateDiffPane(ctx, tx, effect, pane, diff, now); err != nil {
			return nil, err
		}
		return effect, nil
	}

	sourceID := cmp.Or(args.SourcePaneID, diff.SourcePaneContentID)
	if _, err := sourcePaneIndex(ctx, tx, panes, sourceID); err != nil {
		return nil, err
	}
	slot := state.SlotHolding(sourceID)
	if slot == nil {
		return nil, sessionRefusal("invalid_layout")
	}
	paneID, err := h.mintSessionID()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if h.addPaneToSlot(state, slot.ID, sourceID, paneID, now) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	create := &paneCreateArguments{WorkspaceTabID: args.WorkspaceTabID, Kind: "diff"}
	return writeNewPane(ctx, tx, create, panes, layout, layoutVersion, paneID, slot.ID, "Diff "+strconv.Itoa(nextPaneNumber(panes)), "diffContext", args.Diff, now)
}

func storedDiffContext(payload string) *diffContext {
	var p struct {
		DiffContext json.RawMessage `json:"diffContext"`
	}
	var stored diffContext
	if json.Unmarshal([]byte(payload), &p) != nil || !isJSONObject(p.DiffContext) || json.Unmarshal(p.DiffContext, &stored) != nil {
		return nil
	}
	return &stored
}

// sameDiffIdentity mirrors DiffPaneContext.hasSameStableIdentity: the same
// repository, workspace and tab, and the same captured source. A stash is the
// same by its object id, whatever its ref has become.
func sameDiffIdentity(stored, incoming *diffContext) bool {
	a, b := stored.captured(), incoming.captured()
	if a.Kind != b.Kind {
		return false
	}
	switch a.Kind {
	case "commit", "stash":
		if a.ObjectID != b.ObjectID {
			return false
		}
	case "branch":
		if !reflect.DeepEqual(a.Base, b.Base) || !reflect.DeepEqual(a.Against, b.Against) {
			return false
		}
	}
	return stored.SourceWorkspaceID == incoming.SourceWorkspaceID && stored.SourceWorkspaceTabID == incoming.SourceWorkspaceTabID &&
		sameJSON(stored.RepositoryID, incoming.RepositoryID)
}

// activateDiffPane gives a reused pane the incoming selected file (else it keeps
// its own) and captured source. It writes nothing when neither changes.
func activateDiffPane(ctx context.Context, tx *sql.Tx, effect *sessionEffect, pane sessionPaneTab, incoming *diffContext, now time.Time) error {
	var payload map[string]json.RawMessage
	if json.Unmarshal([]byte(pane.Payload), &payload) != nil || payload == nil {
		return sessionRefusal("internal_error")
	}
	var current map[string]json.RawMessage
	if json.Unmarshal(payload["diffContext"], &current) != nil || current == nil {
		return sessionRefusal("internal_error")
	}
	next := make(map[string]json.RawMessage, len(current))
	for key, value := range current {
		next[key] = value
	}
	next["capturedSource"] = incoming.CapturedSource
	if incoming.SelectedFile != nil {
		file, err := encodeJSON(*incoming.SelectedFile)
		if err != nil {
			return sessionRefusal("internal_error")
		}
		next["selectedFile"] = file
	}
	encodedNext, err := encodeJSON(next)
	if err != nil {
		return sessionRefusal("internal_error")
	}
	if sameJSON(payload["diffContext"], encodedNext) {
		return nil
	}
	payload["diffContext"] = encodedNext
	encoded, err := encodeJSON(payload)
	if err != nil {
		return sessionRefusal("internal_error")
	}
	pane.Payload, pane.UpdatedAt = string(encoded), activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
		pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
		return err
	}
	effect.upserts.PaneTabs = []sessionPaneTab{pane}
	return nil
}
