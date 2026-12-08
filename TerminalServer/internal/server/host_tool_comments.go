package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/storage"
)

func (s *server) appendHostToolComment(id string, session *hosttools.Session, root string, request hosttools.Request) string {
	return s.withHostToolPane(id, session, func(pane committedToolPane) string {
		location := composerLocation{Kind: "ownerFile", Path: request.Comment.Path}
		if filepath.IsAbs(root) && commentPathWithinRoot(location.Path, filepath.Clean(root)) {
			location.RootPath = filepath.Clean(root)
		}
		_, code := s.host.appendComposerCommentLocked(pane.tabID, toolComposerComment(request.Comment, location))
		return code
	})
}

func (s *server) withHostToolPane(id string, session *hosttools.Session, perform func(committedToolPane) string) string {
	h := s.host
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	s.mu.Lock()
	defer s.mu.Unlock()
	terminal, code := s.lockHostToolTerminal(id, session)
	if code != "" {
		return code
	}
	defer terminal.mu.Unlock()

	pane, code := h.committedToolPane(ctx, "terminal", id)
	if code != "" {
		return code
	}
	return perform(pane)
}

func (s *server) appendSSHToolComment(connection *sshConnection, helper *sshHelperSession, request sshclient.ToolRequest) string {
	return s.withSSHToolPane(connection, helper, request, func(pane committedToolPane, resource sshConnectionResource, sessionID string) string {
		root := *request.CWD
		session := composerJSONObject{
			"paneContentID": pane.id, "connectionGeneration": resource.Generation,
			"remoteCapabilitySessionID": sessionID,
		}
		address := composerJSONObject{
			"paneContentID": pane.id, "connectionGeneration": resource.Generation,
			"remoteCapabilitySessionID": sessionID, "toolKind": request.Address.ToolKind,
			"toolInstanceID": request.Address.ToolInstanceID, "toolGeneration": request.Address.ToolGeneration,
		}
		location := composerLocation{
			Kind: "ssh", Path: request.Comment.Path, RootPath: root, SourcePaneContentID: pane.id,
			LaunchIdentity: pane.ssh.LaunchIdentity,
			SourceTarget: &composerSourceTarget{
				Locality: "remote", PaneContentID: pane.id, CWDSource: "nvim_plugin", Path: &root,
				RemoteConnectionGeneration: resource.Generation, RemoteCapabilitySessionID: sessionID,
				RemoteSession: session, RemoteTool: address, RegistrationGeneration: &request.RegistrationGeneration,
			},
		}
		_, code := s.host.appendComposerCommentLocked(pane.tabID, toolComposerComment(request.Comment, location))
		return code
	})
}

func (s *server) withSSHToolPane(connection *sshConnection, helper *sshHelperSession, request sshclient.ToolRequest, perform func(committedToolPane, sshConnectionResource, string) string) string {
	h := s.host
	if h == nil {
		return "tool_unavailable"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	s.mu.Lock()
	defer s.mu.Unlock()
	resource, code := s.sshToolIdentity(connection, helper, request)
	if code != "" {
		return code
	}
	snapshot := connection.snapshot
	helper.mu.Lock()
	defer helper.mu.Unlock()
	if helper.closed {
		return "stale_tool_identity"
	}

	pane, code := h.committedToolPane(ctx, "sshTerminal", resource.TerminalID)
	if code != "" {
		return code
	}
	if pane.ssh.ServerResource == nil || *pane.ssh.ServerResource != resource || len(pane.ssh.LaunchIdentity) == 0 {
		return "stale_tool_context"
	}
	return perform(pane, resource, snapshot.Helper.SessionID)
}

// lockHostToolTerminal returns the live terminal id that the helper session
// belongs to, with terminal.mu held; the caller unlocks it. Requires s.mu.
func (s *server) lockHostToolTerminal(id string, session *hosttools.Session) (*terminal, string) {
	terminal := s.terminals[id]
	if terminal == nil || session == nil || terminal.tools != session {
		return nil, "stale_tool_identity"
	}
	terminal.mu.Lock()
	if terminal.closed || terminal.exited || session.IsClosed() {
		terminal.mu.Unlock()
		return nil, "stale_tool_identity"
	}
	return terminal, ""
}

// sshToolIdentity reports whether the request still comes from the connection's
// ready helper, and returns the connection's resource. Requires s.mu; the caller
// checks helper.closed under helper.mu.
func (s *server) sshToolIdentity(connection *sshConnection, helper *sshHelperSession, request sshclient.ToolRequest) (sshConnectionResource, string) {
	snapshot := connection.snapshot
	resource := snapshot.Resource
	if s.sshConnections[resource.ConnectionID] != connection || connection.helper != helper ||
		snapshot.Closed || snapshot.State != sshConnected || snapshot.Helper == nil || snapshot.Helper.State != "ready" ||
		snapshot.Helper.SessionID != request.Address.RemoteCapabilitySessionID ||
		resource.Generation != request.Address.ConnectionGeneration || resource.TerminalID != request.Address.PaneContentID {
		return resource, "stale_tool_identity"
	}
	return resource, ""
}

func toolComposerComment(comment *hosttools.Comment, location composerLocation) composerComment {
	return composerComment{
		ID: comment.CommentID, Location: location,
		LineRange:    composerLineRange{StartLine: comment.StartLine, EndLine: comment.EndLine},
		SelectedText: comment.SelectedText, CommentText: comment.CommentText,
	}
}

func commentPathWithinRoot(path, root string) bool {
	return root == "/" || path == root || strings.HasPrefix(path, root+"/")
}

type committedToolPane struct {
	id    string
	tabID string
	ssh   struct {
		ServerResource *sshConnectionResource `json:"serverResource"`
		LaunchIdentity composerJSONObject     `json:"launchIdentity"`
	}
}

// The caller holds sessionMu through lookup and routing. Managed terminal IDs
// live in the committed pane payload. A duplicate binding is ambiguous.
func (h *hostServices) committedToolPane(ctx context.Context, kind, terminalID string) (committedToolPane, string) {
	var pane committedToolPane
	var payload string
	err := h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		rows, err := db.QueryContext(ctx, `
SELECT p.id, t.id, p.payload FROM session_pane_tabs p
JOIN session_workspace_tabs t ON t.id = p.workspace_tab_id
WHERE p.kind = ? AND CASE WHEN p.kind = 'terminal' THEN p.id
  WHEN json_valid(p.payload) THEN json_extract(p.payload, '$.sshTerminalContext.serverResource.terminalID')
END = ? LIMIT 2`, kind, terminalID)
		if err != nil {
			return err
		}
		defer rows.Close()
		if !rows.Next() {
			if err := rows.Err(); err != nil {
				return err
			}
			return sql.ErrNoRows
		}
		if err := rows.Scan(&pane.id, &pane.tabID, &payload); err != nil {
			return err
		}
		if rows.Next() {
			return sql.ErrNoRows
		}
		return rows.Err()
	})
	switch {
	case ctx.Err() != nil:
		return pane, "cancelled"
	case errors.Is(err, sql.ErrNoRows):
		return pane, "stale_tool_context"
	case err != nil:
		if code := storage.FailureCode(err); code != "" {
			return pane, code
		}
		return pane, "storage_unavailable"
	}
	if kind == "sshTerminal" {
		var content struct {
			Context json.RawMessage `json:"sshTerminalContext"`
		}
		if json.Unmarshal([]byte(payload), &content) != nil || json.Unmarshal(content.Context, &pane.ssh) != nil {
			return pane, "stale_tool_context"
		}
	}
	return pane, ""
}
