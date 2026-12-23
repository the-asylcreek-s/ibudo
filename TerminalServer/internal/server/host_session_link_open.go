package server

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path"
	"strconv"
	"syscall"
	"time"

	"ibudo-remote/hosttools"

	"ibudo-terminal-server/internal/linktarget"
)

// link.open turns a clicked terminal text into a file preview in the source
// pane's slot. The prepare phase decides what the text names and checks the
// file with no lock held; the run phase re-validates the source pane and
// creates the pane as pane.create does. A folder inside the pane's folder is
// only named in the reply.

const linkTextMaximumBytes = 4096

type linkOpenArguments struct {
	WorkspaceTabID string `json:"workspaceTabID"`
	SourcePaneID   string `json:"sourcePaneID"`
	Text           string `json:"text"`
}

// linkOpenPrepared is what prepare hands to run: the pane to create, the line
// to report, and what the check saw of the source pane.
type linkOpenPrepared struct {
	Create     paneCreateArguments `json:"create"`
	Line       string              `json:"line,omitempty"`
	SourceKind string              `json:"sourceKind"`
	SSH        *sshTransferSession `json:"ssh,omitempty"` // the helper session the check used
	Folder     string              `json:"folder,omitempty"`
}

// linkClick is the clicked path, resolved, and the folder it was resolved against.
type linkClick struct{ path, cwd string }

// linkSource is the source pane as the prepare phase read it.
type linkSource struct {
	kind     string
	cwd      string                 // a terminal's own directory, "" when unknown
	resource *sshConnectionResource // the connection of an SSH pane, if its payload names one
}

// sshPaneResource is the connection an sshTerminal pane payload names.
func sshPaneResource(payload string) *sshConnectionResource {
	var p struct {
		Context struct {
			ServerResource *sshConnectionResource `json:"serverResource"`
		} `json:"sshTerminalContext"`
	}
	if json.Unmarshal([]byte(payload), &p) != nil {
		return nil
	}
	return p.Context.ServerResource
}

// sshPaneHelper reports the helper session of an SSH pane's connection, the
// directory the shell reports, and the kernel fallback for a shell in front
// that reports nothing. The caller holds h.owner.mu, so this takes neither
// transferSession's nor helper.mu.
func (h *hostServices) sshPaneHelper(resource *sshConnectionResource) (sessionID, cwd, fallback string, err error) {
	if h.owner == nil || resource == nil {
		return "", "", "", sessionRefusal("helper_unavailable")
	}
	c := h.owner.sshConnections[resource.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != resource.Generation {
		return "", "", "", sessionRefusal("stale_context")
	}
	s := c.snapshot
	if s.Closed || s.State != sshConnected || s.Helper == nil || s.Helper.State != "ready" || c.helper == nil {
		return "", "", "", sessionRefusal("helper_unavailable")
	}
	if event := s.Helper.CWD; event != nil && !event.InvalidCurrent {
		cwd = event.Path
	}
	return s.Helper.SessionID, cwd, s.Helper.FallbackCWD, nil
}

// readLinkSource reads the source pane under the locks a command takes, and
// releases them before any file is touched.
func (h *hostServices) readLinkSource(ctx context.Context, args *linkOpenArguments) (linkSource, error) {
	var source linkSource
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	err := h.storage.WithReadDatabase(ctx, func(db *sql.DB) error {
		if h.owner != nil {
			h.owner.mu.Lock()
			defer h.owner.mu.Unlock()
		}
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if err := requireTab(ctx, tx, args.WorkspaceTabID); err != nil {
			return err
		}
		panes, err := readTabPanes(ctx, tx, args.WorkspaceTabID)
		if err != nil {
			return err
		}
		i, err := sourcePaneIndex(ctx, tx, panes, args.SourcePaneID)
		if err != nil {
			return err
		}
		source.kind = panes[i].Kind
		switch source.kind {
		case "terminal":
			// The pane's own directory only, as the app resolved it: another
			// pane's or the home directory would widen the preview's root.
			source.cwd = paneCWD(h, panes[i])
		case "sshTerminal":
			source.resource = sshPaneResource(panes[i].Payload)
		}
		return nil
	})
	return source, err
}

func linkOpenPrepare(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
	args := decodeSessionRequest[linkOpenArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" || args.SourcePaneID == "" || args.Text == "" ||
		len(args.Text) > linkTextMaximumBytes {
		return nil, sessionRefusal("invalid_request")
	}
	source, err := h.readLinkSource(ctx, args)
	if err != nil {
		return nil, err
	}
	if source.kind != "terminal" && source.kind != "sshTerminal" {
		return nil, sessionRefusal("invalid_request")
	}
	text, line, ok := linktarget.Parse(args.Text)
	if !ok {
		return nil, sessionRefusal("link_not_a_file")
	}
	prepared := linkOpenPrepared{SourceKind: source.kind, Create: paneCreateArguments{
		WorkspaceTabID: args.WorkspaceTabID, SourcePaneID: args.SourcePaneID,
		Placement: paneCreatePlacementSame, Kind: "filePreview", Location: &paneCreateLocation{},
	}}
	location := prepared.Create.Location
	var click linkClick
	if source.kind == "terminal" {
		// Read after readLinkSource returns: toolSession takes locks that call holds.
		cwd := source.cwd
		if tool := toolLinkCWD(h, args.SourcePaneID); tool != "" {
			cwd = tool
		}
		location.Path, location.RootPath, click, err = prepareLocalLink(h, cwd, text)
	} else {
		location.SSHPaneID = args.SourcePaneID
		location.Path, location.RootPath, click, prepared.SSH, err = prepareSSHLink(ctx, h, source.resource, text)
	}
	if errors.Is(err, sessionRefusal("link_is_directory")) {
		// Clean turns an unknown folder into ".", which holds no absolute path;
		// Contained with "" would hold every one.
		if !linktarget.Contained(click.path, path.Clean(click.cwd)) {
			return nil, sessionRefusal("link_folder_outside_root")
		}
		prepared.Folder = click.path
	} else if err != nil {
		return nil, err
	}
	if line > 0 {
		prepared.Line = strconv.Itoa(line)
	}
	return json.Marshal(prepared)
}

// toolLinkCWD is the folder of the pane's current Neovim or tmux, "" when the pane has none.
func toolLinkCWD(h *hostServices, paneID string) string {
	tools := h.toolSession(paneID)
	if tools == nil {
		return ""
	}
	return toolCWD(tools.Snapshot())
}

// toolCWD picks the folder a link resolves against, as the app's selectedResourceTool does:
// Neovim's, else tmux's, from the one current registration of that kind for this session.
func toolCWD(snapshot hosttools.Snapshot) string {
	for _, kind := range []string{"nvim", "tmux"} {
		var found []string
		for _, r := range snapshot.Registrations {
			if r.Address.ToolKind != kind || r.Address.SessionAddress != snapshot.Address || !r.IsCurrent || r.CWD == nil {
				continue
			}
			if cwd := path.Clean(*r.CWD); validLocalPath(cwd) {
				found = append(found, cwd)
			}
		}
		if len(found) == 1 {
			return found[0]
		}
	}
	return ""
}

// sshToolLinkCWD is toolLinkCWD for an SSH pane's helper session.
func sshToolLinkCWD(helper *sshHelperSession) string {
	helper.mu.Lock()
	tools := helper.tools
	helper.mu.Unlock()
	if tools == nil {
		return ""
	}
	read, _ := tools.read()
	if read.Snapshot == nil {
		return ""
	}
	if cwd := toolCWD(*read.Snapshot); validRemotePath(cwd) {
		return cwd
	}
	return ""
}

// prepareLocalLink returns the path and root to preview against cwd.
func prepareLocalLink(h *hostServices, cwd, text string) (file, root string, click linkClick, err error) {
	home, _ := h.userHomeDir()
	file, ok := linktarget.ResolvePath(text, cwd, home)
	if !ok {
		return "", "", click, sessionRefusal("link_unresolved")
	}
	click = linkClick{file, cwd}
	root = linktarget.Root(file, cwd)
	if err := checkLocalLinkFile(file); err != nil {
		return "", "", click, err
	}
	if target, folder, escaped := linktarget.LocalEscape(file, root); escaped {
		file, root = target, folder
	}
	return file, root, click, nil
}

// prepareSSHLink returns the path and root to preview and the helper session
// the check used. A pane with no known directory is checked against root "/".
func prepareSSHLink(ctx context.Context, h *hostServices, resource *sshConnectionResource, text string) (file, root string, click linkClick, session *sshTransferSession, err error) {
	var helperCWD, fallback, sessionID string
	if h.owner != nil {
		// Entering a shell that reports nothing marks no edge, so the click asks the helper now.
		if resource != nil {
			h.owner.sshForegroundRun(managedTerminalReference{ConnectionID: resource.ConnectionID, Generation: resource.Generation})()
		}
		h.owner.mu.Lock()
		sessionID, helperCWD, fallback, err = h.sshPaneHelper(resource)
		h.owner.mu.Unlock()
	} else {
		err = sessionRefusal("helper_unavailable")
	}
	if err != nil {
		return "", "", click, nil, err
	}
	session = &sshTransferSession{ConnectionID: resource.ConnectionID, Generation: resource.Generation, SessionID: sessionID}
	_, helper, files, code := h.transferSession(*session)
	switch code {
	case "":
	case "stale_generation":
		return "", "", click, nil, sessionRefusal("stale_context")
	default:
		return "", "", click, nil, sessionRefusal("helper_unavailable")
	}
	// The fallback is set only while a shell that reports nothing is in front, when the
	// reported directory is that of the shell behind it.
	cwd := cmp.Or(fallback, sshToolLinkCWD(helper), helperCWD)
	if !validRemotePath(cwd) {
		cwd = "" // a directory the helper reported that we cannot address is no directory
	}
	file, ok := linktarget.ResolvePath(text, cwd, "")
	if !ok || !validRemotePath(file) {
		return "", "", click, nil, sessionRefusal("link_unresolved")
	}
	click = linkClick{file, cwd}
	sessionRoot := cwd
	if sessionRoot == "" {
		sessionRoot = "/"
	}
	file, root, err = checkSSHLink(ctx, files, file, linktarget.Root(file, cwd), sessionRoot)
	return file, root, click, session, err
}

// checkLocalLinkFile follows links, as the preview will: only a regular file
// opens.
func checkLocalLinkFile(file string) error {
	info, err := os.Stat(file)
	switch {
	case errors.Is(err, fs.ErrNotExist), errors.Is(err, syscall.ENOTDIR):
		return sessionRefusal("link_not_found")
	case errors.Is(err, syscall.ELOOP):
		return sessionRefusal("link_loop")
	case err != nil:
		return sessionRefusal("link_unresolvable")
	case info.IsDir():
		return sessionRefusal("link_is_directory")
	case !info.Mode().IsRegular():
		return sessionRefusal("link_not_regular")
	}
	return nil
}

func linkOpen(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	var prepared linkOpenPrepared
	if json.Unmarshal(arguments, &prepared) != nil {
		return nil, sessionRefusal("internal_error")
	}
	create := &prepared.Create
	source, err := readSessionPane(ctx, tx, create.SourcePaneID)
	if errors.Is(err, sessionRefusal("pane_not_found")) ||
		(err == nil && (source.WorkspaceTabID != create.WorkspaceTabID || source.Kind != prepared.SourceKind)) {
		return nil, sessionRefusal("stale_context")
	}
	if err != nil {
		return nil, err
	}
	if checked := prepared.SSH; checked != nil {
		// The check answered for one helper session of one connection; the pane
		// must still be bound to it. The runner holds owner.mu.
		resource := sshPaneResource(source.Payload)
		if resource == nil || resource.ConnectionID != checked.ConnectionID || resource.Generation != checked.Generation {
			return nil, sessionRefusal("stale_context")
		}
		if sessionID, _, _, err := h.sshPaneHelper(resource); err != nil || sessionID != checked.SessionID {
			return nil, sessionRefusal("stale_context")
		}
	}
	if prepared.Folder != "" {
		return &sessionEffect{created: map[string]string{"outcome": "folder", "path": prepared.Folder}}, nil
	}
	effect, err := createPane(ctx, h, tx, create, now)
	if err != nil {
		return nil, err
	}
	if prepared.Line != "" {
		effect.created["line"] = prepared.Line
	}
	return effect, nil
}
