package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/layout"
	"ibudo-terminal-server/internal/linktarget"
)

// pane.create adds a terminal or file preview pane next to a source pane. It
// writes rows only: the terminal process starts when the app first attaches,
// with the pane id as its terminal id.

const (
	paneCreateEpoch          = "1970-01-01T00:00:00Z" // Swift writes epoch dates in pane payloads.
	remotePathMaximumBytes   = 4096                   // SSHRemoteFilesLimits.maximumPathBytes
	paneCreatePlacementSame  = "sameSlot"
	paneCreatePlacementRight = "splitRight"
	paneCreatePlacementBelow = "splitBelow"
)

var defaultPaneTitle = regexp.MustCompile(`^(?:Terminal|Preview|Browser|Diff) (\d+)$`)

// paneTitlePrefix is the default title's prefix of each kind pane.create makes.
var paneTitlePrefix = map[string]string{"terminal": "Terminal ", "filePreview": "Preview ", "browser": "Browser "}

type paneCreateArguments struct {
	WorkspaceTabID string              `json:"workspaceTabID"`
	SourcePaneID   string              `json:"sourcePaneID"`
	Placement      string              `json:"placement"`
	Kind           string              `json:"kind"`
	Location       *paneCreateLocation `json:"location"`
	Browser        *paneCreateBrowser  `json:"browser"`
	// CWD starts a terminal in that folder.
	CWD string `json:"cwd"`
	// Program is the id of a program in the owner's policy to run in a new terminal.
	Program string `json:"program"`
	// ssh is set by ssh.connect_profile only. The wire pane.create refuses an
	// sshTerminal kind.
	ssh *sshPaneSpec
}

type sshPaneSpec struct {
	title   string
	context map[string]any
}

type paneCreateLocation struct {
	Path       string `json:"path"`
	RootPath   string `json:"rootPath"`
	SSHPaneID  string `json:"sshPaneID"`
	SourceName string `json:"sourceName"`
}

// paneCreatePrepare looks for the requested folder, which can be on a mount that
// does not answer.
func paneCreatePrepare(_ context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
	args := decodeSessionRequest[paneCreateArguments](bytes.NewReader(arguments))
	if err := args.check(); err != nil {
		return nil, err
	}
	if args.CWD != "" {
		if info, err := os.Stat(args.CWD); err != nil || !info.IsDir() {
			return nil, sessionRefusal("folder_missing")
		}
	}
	if args.Program != "" {
		if err := h.requireProgramFolder(args.Program); err != nil {
			return nil, err
		}
	}
	return arguments, nil
}

// createNamesFolder reports whether the create names a folder, itself or through a program.
func createNamesFolder(arguments json.RawMessage) bool {
	var args struct {
		CWD     string `json:"cwd"`
		Program string `json:"program"`
	}
	return json.Unmarshal(arguments, &args) == nil && (args.CWD != "" || args.Program != "")
}

func paneCreate(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneCreateArguments](bytes.NewReader(arguments))
	if err := args.check(); err != nil {
		return nil, err
	}
	return createPane(ctx, h, tx, args, now)
}

// createPane is pane.create after its arguments passed check.
func createPane(ctx context.Context, h *hostServices, tx *sql.Tx, args *paneCreateArguments, now time.Time) (*sessionEffect, error) {
	if err := requireTab(ctx, tx, args.WorkspaceTabID); err != nil {
		return nil, err
	}
	panes, err := readTabPanes(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	tabLayout, layoutVersion, err := readTabLayout(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	state := &tabLayout.LayoutState
	sourceIndex, err := sourcePaneIndex(ctx, tx, panes, args.SourcePaneID)
	if err != nil {
		return nil, err
	}
	slot := state.SlotHolding(args.SourcePaneID)
	if slot == nil {
		return nil, sessionRefusal("invalid_layout")
	}

	var paneContext map[string]any
	var contextKey string
	var program *hostapi.Program
	var launch *sshLaunch
	cwd := args.CWD
	if args.Program != "" {
		found, folder, err := h.program(args.Program)
		if err != nil {
			return nil, err
		}
		program, cwd = &found, folder
		// Without a folder of its own it runs where the source pane is, on its host.
		if folder == "" && panes[sourceIndex].Kind == "sshTerminal" {
			if launch, err = sshLaunchFromPane(ctx, h, tx, panes[sourceIndex]); err != nil {
				return nil, err
			}
			remote := *args
			remote.Kind, remote.ssh = "sshTerminal", launch.spec
			args = &remote
		}
	}
	switch args.Kind {
	case "terminal":
		if cwd == "" {
			var ok bool
			if cwd, ok = terminalCWD(h, panes, panes[sourceIndex]); !ok {
				return nil, sessionRefusal("cwd_unavailable")
			}
		}
		contextKey, paneContext = "terminalContext", terminalPaneContext(cwd)
	case "filePreview":
		location, identity, err := previewLocation(ctx, tx, args.Location)
		if err != nil {
			return nil, err
		}
		for _, pane := range panes {
			if pane.Kind != "filePreview" || !previewHasLocation(pane.Payload, args.Location, identity) {
				continue
			}
			if held := state.SlotHolding(pane.ID); held != nil {
				return &sessionEffect{created: paneCreated(pane.ID, held.ID, "reused")}, nil
			}
		}
		contextKey, paneContext = "filePreviewContext", map[string]any{
			"location": location, "mode": "automatic",
			"scroll": map[string]int{"column": 0, "line": 0, "verticalOffset": 0},
		}
	case "browser":
		contextKey, paneContext = "browserContext", browserPaneContext(args.Browser)
		if args.Browser != nil && args.Browser.SSHPaneID != "" {
			identity, err := browserSSHIdentity(ctx, tx, args.WorkspaceTabID, args.Browser.SSHPaneID)
			if err != nil {
				return nil, err
			}
			paneContext["sshPaneID"], paneContext["sshLaunchIdentity"] = args.Browser.SSHPaneID, identity
		}
	case "sshTerminal":
		contextKey, paneContext = "sshTerminalContext", args.ssh.context
	}

	paneID, err := h.mintSessionID()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	slotID, err := h.placePane(state, args.Placement, slot.ID, args.SourcePaneID, paneID, now)
	if err != nil {
		return nil, err
	}
	title := paneTitlePrefix[args.Kind] + strconv.Itoa(nextPaneNumber(panes))
	if args.Kind == "sshTerminal" {
		title = args.ssh.title
	}
	effect, err := writeNewPane(ctx, tx, args, panes, tabLayout, layoutVersion, paneID, slotID, title, contextKey, paneContext, now)
	if err != nil {
		return nil, err
	}
	effect.program = program
	if launch != nil {
		if err := launch.start(ctx, h, tx, effect, now); err != nil {
			return nil, err
		}
	}
	return effect, nil
}

// addPaneToSlot adds a pane to the slot holding sourceID: right after it when the
// owner's policy says so, else at the end.
func (h *hostServices) addPaneToSlot(state *layout.State, slotID, sourceID, paneID string, now time.Time) error {
	// A missing or invalid policy keeps the default, as for the last-pane exit.
	if policy, _ := loadTerminalPolicy(h.terminalPolicyPath); policy.NewPanePosition == newPositionAfterCurrent {
		return state.InsertPaneAfter(sourceID, paneID, now)
	}
	return state.AppendPane(slotID, paneID, now)
}

// placePane adds a pane the layout does not hold, where placement says relative
// to targetID and its slot, and returns the slot that now holds it.
func (h *hostServices) placePane(state *layout.State, placement, slotID, targetID, paneID string, now time.Time) (string, error) {
	var err error
	if placement == paneCreatePlacementSame {
		err = h.addPaneToSlot(state, slotID, targetID, paneID, now)
	} else {
		split := layout.Split{TargetSlotID: slotID, PaneID: paneID, Axis: layout.AxisHorizontal}
		if placement == paneCreatePlacementBelow {
			split.Axis = layout.AxisVertical
		}
		if split.NewSlotID, err = h.mintSessionID(); err == nil {
			split.BranchID, err = h.mintSessionID()
		}
		if err != nil {
			return "", sessionRefusal("internal_error")
		}
		slotID, err = split.NewSlotID, state.SplitSlot(split, now)
	}
	if err != nil {
		return "", sessionRefusal("invalid_layout")
	}
	return slotID, nil
}

// writeNewPane stores a pane the layout already holds: its row, the siblings
// whose position changed and the tab's layout row. title is the pane's default
// title.
func writeNewPane(ctx context.Context, tx *sql.Tx, args *paneCreateArguments, panes []sessionPaneTab,
	layout *layout.Payload, layoutVersion int, paneID, slotID, title, contextKey string, paneContext any, now time.Time) (*sessionEffect, error) {
	state := &layout.LayoutState
	// Against the tab's rows, so a layout that names a pane without a row is refused.
	rowIDs := []string{paneID}
	for _, pane := range panes {
		rowIDs = append(rowIDs, pane.ID)
	}
	if state.Validate(rowIDs) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	order := layoutPaneOrder(state, panes)
	payload, err := encodePanePayload(args, paneID, title, contextKey, paneContext)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	encodedLayout, err := layout.Encode()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	effect, err := writePaneCreate(ctx, tx, args, panes, order, paneID, payload, now)
	if err != nil {
		return nil, err
	}
	row, err := writeTabLayout(ctx, tx, args.WorkspaceTabID, layoutVersion, encodedLayout, now)
	if err != nil {
		return nil, err
	}
	effect.upserts.LayoutSnapshots = []sessionLayout{row}
	effect.created = paneCreated(paneID, slotID, "created")
	return effect, nil
}

// terminalPaneContext is the terminalContext of a new local terminal pane.
func terminalPaneContext(cwd string) map[string]any {
	return map[string]any{
		"environmentOverrides": map[string]string{}, "requestedCWD": cwd,
		"shellIntegrationStatus": "requested", "startupIntent": "local_shell", "titleMetadata": map[string]string{},
	}
}

// writeTabLayout stores an encoded layout for a tab that already has a layout row.
func writeTabLayout(ctx context.Context, tx *sql.Tx, tabID string, version int, encoded string, now time.Time) (sessionLayout, error) {
	row := sessionLayout{WorkspaceTabID: tabID, LayoutVersion: version, sessionRow: sessionRow{Payload: encoded, UpdatedAt: activity.Timestamp(now)}}
	_, err := tx.ExecContext(ctx, "UPDATE session_layout_snapshots SET payload = ?, updated_at = ? WHERE workspace_tab_id = ?",
		row.Payload, row.UpdatedAt, row.WorkspaceTabID)
	return row, err
}

func requireTab(ctx context.Context, tx *sql.Tx, tabID string) error {
	var tabs int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM session_workspace_tabs WHERE id = ?", tabID).Scan(&tabs); err != nil {
		return err
	}
	if tabs == 0 {
		return sessionRefusal("tab_not_found")
	}
	return nil
}

// sourcePaneIndex finds the source among the tab's panes, or says whether it
// is missing or in another tab.
func sourcePaneIndex(ctx context.Context, tx *sql.Tx, panes []sessionPaneTab, sourceID string) (int, error) {
	if i := slices.IndexFunc(panes, func(p sessionPaneTab) bool { return p.ID == sourceID }); i >= 0 {
		return i, nil
	}
	var elsewhere int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM session_pane_tabs WHERE id = ?", sourceID).Scan(&elsewhere); err != nil {
		return 0, err
	}
	if elsewhere > 0 {
		return 0, sessionRefusal("source_pane_not_in_tab")
	}
	return 0, sessionRefusal("source_pane_not_found")
}

// checkPlacement checks the tab, the source and where the new pane goes.
func (a *paneCreateArguments) checkPlacement() error {
	if a == nil || a.WorkspaceTabID == "" || a.SourcePaneID == "" || !validPlacement(a.Placement) {
		return sessionRefusal("invalid_request")
	}
	return nil
}

func validPlacement(placement string) bool {
	switch placement {
	case paneCreatePlacementSame, paneCreatePlacementRight, paneCreatePlacementBelow:
		return true
	}
	return false
}

func (a *paneCreateArguments) check() error {
	if err := a.checkPlacement(); err != nil {
		return err
	}
	if a.Browser != nil && a.Kind != "browser" || a.CWD != "" && a.Kind != "terminal" ||
		a.Program != "" && (a.Kind != "terminal" || a.CWD != "") {
		return sessionRefusal("invalid_request")
	}
	if a.CWD != "" && !validLocalPath(a.CWD) {
		return sessionRefusal("invalid_location")
	}
	switch a.Kind {
	case "terminal":
		if a.Location != nil {
			return sessionRefusal("invalid_request")
		}
	case "filePreview":
		l := a.Location
		if l == nil || (l.SSHPaneID != "" && l.RootPath == "") || (l.SSHPaneID == "" && l.SourceName != "") {
			return sessionRefusal("invalid_request")
		}
	case "browser":
		if a.Location != nil {
			return sessionRefusal("invalid_request")
		}
		return a.Browser.check()
	case "":
		return sessionRefusal("invalid_request")
	default:
		return sessionRefusal("unsupported_kind")
	}
	return nil
}

func paneCreated(paneID, slotID, outcome string) map[string]string {
	return map[string]string{"paneID": paneID, "slotID": slotID, "outcome": outcome}
}

func paneIDs(panes []sessionPaneTab) []string {
	ids := make([]string, len(panes))
	for i, pane := range panes {
		ids[i] = pane.ID
	}
	return ids
}

func readTabPanes(ctx context.Context, tx *sql.Tx, tabID string) ([]sessionPaneTab, error) {
	rows, err := tx.QueryContext(ctx,
		"SELECT id, workspace_tab_id, position, kind, payload, updated_at FROM session_pane_tabs WHERE workspace_tab_id = ? ORDER BY position, id", tabID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var panes []sessionPaneTab
	for rows.Next() {
		var r sessionPaneTab
		if err := rows.Scan(&r.ID, &r.WorkspaceTabID, &r.Position, &r.Kind, &r.Payload, &r.UpdatedAt); err != nil {
			return nil, err
		}
		panes = append(panes, r)
	}
	return panes, rows.Err()
}

// readTabLayout returns the decoded layout and its row's layout_version.
func readTabLayout(ctx context.Context, tx *sql.Tx, tabID string) (*layout.Payload, int, error) {
	var payload string
	var version int
	err := tx.QueryRowContext(ctx, "SELECT layout_version, payload FROM session_layout_snapshots WHERE workspace_tab_id = ?", tabID).Scan(&version, &payload)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, 0, sessionRefusal("invalid_layout")
	}
	if err != nil {
		return nil, 0, err
	}
	layout, err := layout.DecodePayload(payload)
	if err != nil {
		return nil, 0, sessionRefusal("invalid_layout")
	}
	return &layout, version, nil
}

// terminalCWD tries the source pane, then the tab's first terminal pane (the
// source may be an SSH pane), then the home directory.
func terminalCWD(h *hostServices, panes []sessionPaneTab, source sessionPaneTab) (string, bool) {
	candidates := []sessionPaneTab{source}
	if i := slices.IndexFunc(panes, func(p sessionPaneTab) bool { return p.Kind == "terminal" }); i >= 0 {
		candidates = append(candidates, panes[i])
	}
	for _, pane := range candidates {
		if cwd := paneCWD(h, pane); cwd != "" {
			return cwd, true
		}
	}
	home, err := h.userHomeDir()
	return home, err == nil && home != ""
}

// paneCWD is the directory the pane's shell reported, else the one it was
// started in, else "". The caller holds h.owner.mu.
func paneCWD(h *hostServices, pane sessionPaneTab) string {
	if h.owner != nil {
		if cwd := h.owner.terminalMetadata[pane.ID].CWD; cwd != "" {
			return cwd
		}
	}
	var payload struct {
		TerminalContext *struct {
			RequestedCWD string `json:"requestedCWD"`
		} `json:"terminalContext"`
	}
	if json.Unmarshal([]byte(pane.Payload), &payload) == nil && payload.TerminalContext != nil {
		return payload.TerminalContext.RequestedCWD
	}
	return ""
}

// previewLocation validates the location and returns its payload form, and for
// a remote location the source pane's launch identity.
func previewLocation(ctx context.Context, tx *sql.Tx, l *paneCreateLocation) (location map[string]any, identity json.RawMessage, err error) {
	invalid := sessionRefusal("invalid_location")
	if l.SSHPaneID == "" {
		if !validLocalPath(l.Path) || (l.RootPath != "" && !(validLocalPath(l.RootPath) && linktarget.Contained(l.Path, l.RootPath))) {
			return nil, nil, invalid
		}
		location = map[string]any{"path": l.Path}
		if l.RootPath != "" {
			location["rootPath"] = l.RootPath
		}
		return location, nil, nil
	}
	if !validRemotePath(l.Path) || !validRemotePath(l.RootPath) || !linktarget.Contained(l.Path, l.RootPath) {
		return nil, nil, invalid
	}
	ssh, err := readSessionPane(ctx, tx, l.SSHPaneID)
	if err != nil {
		if errors.As(err, new(sessionRefusal)) {
			return nil, nil, invalid
		}
		return nil, nil, err
	}
	if ssh.Kind == "sshTerminal" {
		identity = sshPaneLaunchIdentity(ssh.Payload)
	}
	if identity == nil {
		return nil, nil, invalid
	}
	inner := map[string]any{
		"sourcePaneContentID": l.SSHPaneID, "launchIdentity": identity,
		"rootPath": l.RootPath, "path": l.Path,
	}
	if l.SourceName != "" {
		inner["sourceName"] = l.SourceName
	}
	return map[string]any{"remote": inner}, identity, nil
}

// sshPaneLaunchIdentity is the launch identity in an SSH pane's payload, or nil.
func sshPaneLaunchIdentity(payload string) json.RawMessage {
	var pane struct {
		SSHTerminalContext struct {
			LaunchIdentity json.RawMessage `json:"launchIdentity"`
		} `json:"sshTerminalContext"`
	}
	if json.Unmarshal([]byte(payload), &pane) != nil {
		return nil
	}
	return pane.SSHTerminalContext.LaunchIdentity
}

func validLocalPath(p string) bool {
	return strings.HasPrefix(p, "/") && !strings.ContainsRune(p, 0) && p == path.Clean(p)
}

// validRemotePath mirrors SSHRemoteFilesRequest.isValidPath.
func validRemotePath(p string) bool {
	if !strings.HasPrefix(p, "/") || len(p) > remotePathMaximumBytes || !utf8.ValidString(p) {
		return false
	}
	for _, r := range p {
		if r < 32 || (r >= 127 && r <= 159) {
			return false
		}
	}
	if p == "/" {
		return true
	}
	for _, component := range strings.Split(p[1:], "/") {
		if component == "" || component == "." || component == ".." {
			return false
		}
	}
	return true
}

// previewHasLocation reports whether a stored preview shows the location: the
// same local path (root ignored), or the same remote source pane, launch
// identity and path, as FilePreviewLocation.matchesSameFile does. A nil
// identity means a local location.
func previewHasLocation(payload string, l *paneCreateLocation, identity json.RawMessage) bool {
	var p struct {
		FilePreviewContext *struct {
			Location struct {
				Path   string `json:"path"`
				Remote *struct {
					SourcePaneContentID string          `json:"sourcePaneContentID"`
					LaunchIdentity      json.RawMessage `json:"launchIdentity"`
					Path                string          `json:"path"`
				} `json:"remote"`
			} `json:"location"`
		} `json:"filePreviewContext"`
	}
	if json.Unmarshal([]byte(payload), &p) != nil || p.FilePreviewContext == nil {
		return false
	}
	stored := p.FilePreviewContext.Location
	if identity == nil {
		return stored.Remote == nil && stored.Path == l.Path
	}
	return stored.Remote != nil && stored.Remote.SourcePaneContentID == l.SSHPaneID && stored.Remote.Path == l.Path &&
		sameJSON(stored.Remote.LaunchIdentity, identity)
}

// sameJSON compares values, not spelling: Swift and Go encode the same identity differently.
func sameJSON(a, b json.RawMessage) bool {
	var x, y any
	return json.Unmarshal(a, &x) == nil && json.Unmarshal(b, &y) == nil && reflect.DeepEqual(x, y)
}

// nextPaneNumber is cosmetic: restore regenerates default titles.
func nextPaneNumber(panes []sessionPaneTab) int {
	highest := len(panes)
	for _, pane := range panes {
		var payload struct {
			GeneratedTitle string `json:"generatedTitle"`
		}
		if json.Unmarshal([]byte(pane.Payload), &payload) != nil {
			continue
		}
		if m := defaultPaneTitle.FindStringSubmatch(payload.GeneratedTitle); m != nil {
			if n, err := strconv.Atoi(m[1]); err == nil {
				highest = max(highest, n)
			}
		}
	}
	return highest + 1
}

// layoutPaneOrder lists the tab's pane ids in layout leaf order, then each
// slot's content order. Panes the layout does not hold keep their order after.
func layoutPaneOrder(state *layout.State, panes []sessionPaneTab) []string {
	var order []string
	for _, slotID := range state.Root.LeafSlotIDs(nil) {
		// A stored layout can name a leaf without a slot record; validate refuses it next.
		if slot := state.Slot(slotID); slot != nil {
			order = append(order, slot.ContentIDs...)
		}
	}
	for _, pane := range panes {
		if !slices.Contains(order, pane.ID) {
			order = append(order, pane.ID)
		}
	}
	return order
}

func encodePanePayload(args *paneCreateArguments, paneID, title, contextKey string, paneContext any) (string, error) {
	encoded, err := encodeJSON(map[string]any{
		"createdAt": paneCreateEpoch, "updatedAt": paneCreateEpoch, "generatedTitle": title, "kind": args.Kind,
		"paneContentID": paneID, "sanitizedEnvironmentOverrides": map[string]string{}, "version": 1,
		"workspaceTabID": args.WorkspaceTabID, contextKey: paneContext,
	})
	return string(encoded), err
}

// writePaneCreate inserts the new pane and renumbers the siblings whose
// position changed. The new pane is already in order.
func writePaneCreate(ctx context.Context, tx *sql.Tx, args *paneCreateArguments, panes []sessionPaneTab, order []string,
	paneID, payload string, now time.Time) (*sessionEffect, error) {
	stamp := activity.Timestamp(now)
	effect := &sessionEffect{}
	for position, id := range order {
		if id == paneID {
			row := sessionPaneTab{ID: paneID, WorkspaceTabID: args.WorkspaceTabID, Position: &position, Kind: args.Kind,
				sessionRow: sessionRow{Payload: payload, UpdatedAt: stamp}}
			if _, err := tx.ExecContext(ctx, "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
				row.ID, row.WorkspaceTabID, position, row.Kind, row.Payload, row.UpdatedAt); err != nil {
				return nil, err
			}
			effect.upserts.PaneTabs = append(effect.upserts.PaneTabs, row)
			continue
		}
		pane := panes[slices.IndexFunc(panes, func(p sessionPaneTab) bool { return p.ID == id })]
		if pane.Position != nil && *pane.Position == position {
			continue
		}
		pane.Position, pane.UpdatedAt = &position, stamp
		if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET position = ?, updated_at = ? WHERE id = ?", position, stamp, pane.ID); err != nil {
			return nil, err
		}
		effect.upserts.PaneTabs = append(effect.upserts.PaneTabs, pane)
	}
	return effect, nil
}
