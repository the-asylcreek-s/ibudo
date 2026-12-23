package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"path"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/linktarget"
)

// tools.open is :IbudoOpen from the Neovim plugin. The server opens the file as
// a preview in the source pane's slot with one session write, and answers the
// plugin with the outcome. Every app draws the pane from the stream; the batch's
// reveal tells the Macs whose keyboard is on the source pane to bring it forward.

// toolOpenBudget covers the whole open, waits for the session lock included. It
// is shorter than the plugin's wait for its helper (5 s over SSH, 6 s locally),
// so an open the plugin already reported as failed never lands afterwards. A var
// so tests can shorten it.
var toolOpenBudget = 4 * time.Second

// toolOpenChecked runs between the file check and the write. Tests change the
// session there.
var toolOpenChecked = func() {}

// toolOpen is the source pane as the validation saw it, and what to open.
type toolOpen struct {
	paneID, tabID string
	file, root    string
	ssh           *sshToolSource // nil for a local terminal
}

type sshToolSource struct {
	resource  sshConnectionResource
	sessionID string
}

func (s *server) openToolBudget() time.Duration {
	if s.toolOpenBudget > 0 {
		return s.toolOpenBudget
	}
	return toolOpenBudget
}

// openHostToolFile validates under the session locks, then opens with none held.
func (s *server) openHostToolFile(id string, session *hosttools.Session, request hosttools.Request) string {
	ctx, cancel := context.WithTimeout(context.Background(), s.openToolBudget())
	defer cancel()
	var open toolOpen
	code := s.withHostToolPane(id, session, func(pane committedToolPane) string {
		open = toolOpen{paneID: pane.id, tabID: pane.tabID, file: request.AbsoluteRemotePath}
		return ""
	})
	if code != "" {
		return code
	}
	return s.performToolOpen(ctx, open, request.CWD, func(tx *sql.Tx) string {
		terminal, code := s.lockHostToolTerminal(id, session)
		if code != "" {
			return code
		}
		terminal.mu.Unlock()
		return paneStillThere(ctx, tx, open, "terminal", nil)
	})
}

func (s *server) openSSHToolFile(connection *sshConnection, helper *sshHelperSession, request sshclient.ToolRequest) string {
	ctx, cancel := context.WithTimeout(context.Background(), s.openToolBudget())
	defer cancel()
	var open toolOpen
	code := s.withSSHToolPane(connection, helper, request, func(pane committedToolPane, resource sshConnectionResource, session string) string {
		open = toolOpen{paneID: pane.id, tabID: pane.tabID, file: request.AbsoluteRemotePath, ssh: &sshToolSource{resource, session}}
		return ""
	})
	if code != "" {
		return code
	}
	return s.performToolOpen(ctx, open, request.CWD, func(tx *sql.Tx) string {
		resource, code := s.sshToolIdentity(connection, helper, request)
		if code == "" {
			helper.mu.Lock()
			closed := helper.closed
			helper.mu.Unlock()
			if closed {
				code = "stale_tool_identity"
			}
		}
		if code != "" {
			return code
		}
		return paneStillThere(ctx, tx, open, "sshTerminal", &resource)
	})
}

// paneStillThere re-reads the source pane inside the write: where the validation
// saw it, and for an SSH pane still bound to the same connection.
func paneStillThere(ctx context.Context, tx *sql.Tx, open toolOpen, kind string, resource *sshConnectionResource) string {
	pane, err := readSessionPane(ctx, tx, open.paneID)
	if err != nil && !errors.Is(err, sessionRefusal("pane_not_found")) {
		return sessionCommandFailureCode(err)
	}
	if err != nil || pane.WorkspaceTabID != open.tabID || pane.Kind != kind {
		return "stale_tool_context"
	}
	if resource != nil {
		if bound := sshPaneResource(pane.Payload); bound == nil || *bound != *resource {
			return "stale_tool_context"
		}
	}
	return ""
}

// performToolOpen runs on the helper's own goroutine, outside any handler's
// guard, so it recovers here.
func (s *server) performToolOpen(ctx context.Context, open toolOpen, cwd *string, current func(tx *sql.Tx) string) (code string) {
	defer func() {
		if p := recover(); p != nil {
			logHandlerPanic("tools.open", p)
			code = "internal_error"
		}
	}()
	h := s.host
	var directory string
	if cwd != nil {
		directory = *cwd
	}
	location, err := runPrepare(ctx, h, func(ctx context.Context, h *hostServices, _ json.RawMessage) (json.RawMessage, error) {
		return prepareToolOpen(ctx, h, open, directory)
	}, nil, sessionPrepareTimeoutCode)
	if err != nil {
		return sessionCommandFailureCode(err)
	}
	if s.toolOpenChecked != nil {
		s.toolOpenChecked()
	} else {
		toolOpenChecked()
	}
	args := &paneCreateArguments{
		WorkspaceTabID: open.tabID, SourcePaneID: open.paneID, Placement: paneCreatePlacementSame,
		Kind: "filePreview", Location: &paneCreateLocation{},
	}
	if json.Unmarshal(location, args.Location) != nil {
		return "internal_error"
	}
	if open.ssh != nil {
		args.Location.SSHPaneID = open.paneID
	}
	_, code = h.writeSession(ctx, true, func(tx *sql.Tx, now time.Time) (*sessionEffect, error) {
		if code := current(tx); code != "" {
			return nil, sessionRefusal(code)
		}
		effect, err := createPane(ctx, h, tx, args, now)
		if err != nil {
			return nil, err
		}
		// A reused preview writes no rows, and still comes forward.
		effect.reveal = &sessionReveal{PaneID: effect.created["paneID"], SourcePaneID: open.paneID}
		return effect, nil
	})
	// A write that ran out of time waiting for the session lock fails in storage.
	if code != "" && errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return sessionPrepareTimeoutCode
	}
	return code
}

// prepareToolOpen checks the file with no lock held, by the link.open rules for a
// file: a link that leaves the root opens its target, rooted at the target's
// folder. Unlike link.open, a folder is refused, and a path that does not exist
// opens: Neovim names unsaved buffers too.
func prepareToolOpen(ctx context.Context, h *hostServices, open toolOpen, cwd string) (json.RawMessage, error) {
	file := path.Clean(open.file)
	root := linktarget.Root(file, cwd)
	missing := sessionRefusal("link_not_found")
	if open.ssh == nil {
		if !validLocalPath(file) {
			return nil, sessionRefusal("invalid_request")
		}
		if err := checkLocalLinkFile(file); err != nil && !errors.Is(err, missing) {
			return nil, err
		}
		if target, folder, escaped := linktarget.LocalEscape(file, root); escaped {
			file, root = target, folder
		}
	} else {
		if !validRemotePath(file) || !validRemotePath(root) {
			return nil, sessionRefusal("invalid_request")
		}
		session := sshTransferSession{ConnectionID: open.ssh.resource.ConnectionID, Generation: open.ssh.resource.Generation, SessionID: open.ssh.sessionID}
		_, _, files, code := h.transferSession(session)
		if code != "" {
			return nil, sessionRefusal("helper_unavailable")
		}
		switch target, folder, err := checkSSHLink(ctx, files, file, root, "/"); {
		case err == nil:
			file, root = target, folder
		case !errors.Is(err, missing):
			return nil, err
		}
	}
	return json.Marshal(paneCreateLocation{Path: file, RootPath: root})
}
