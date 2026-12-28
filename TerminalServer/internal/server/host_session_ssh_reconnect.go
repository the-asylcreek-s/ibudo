package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// ssh.reconnect replaces a pane's down connection with a new attempt in the same
// pane. Like ssh.connect_profile it writes the row (new resource, state
// accepted), registers the connection after the commit and before the batch is
// recorded, and takes the profile from the row's launch identity. It decides
// from the row alone: the row is what the app saw and what expectedGeneration
// names.

type sshReconnectArguments struct {
	PaneID string `json:"paneID"`
	// ExpectedGeneration is the generation of the attempt the app saw down, or
	// null for a pane with no connection resource.
	ExpectedGeneration json.RawMessage `json:"expectedGeneration"`
}

func sshReconnect(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[sshReconnectArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" || args.ExpectedGeneration == nil {
		return nil, sessionRefusal("invalid_request")
	}
	var expected *string
	if json.Unmarshal(args.ExpectedGeneration, &expected) != nil || (expected != nil && !hostapi.ValidUUID(*expected)) {
		return nil, sessionRefusal("invalid_request")
	}
	if h.owner == nil {
		return nil, sessionRefusal("ssh_unavailable")
	}
	pane, err := readSessionPane(ctx, tx, args.PaneID)
	if err != nil {
		return nil, err
	}
	if pane.Kind != "sshTerminal" {
		return nil, sessionRefusal("invalid_request")
	}
	var row struct {
		Context struct {
			LaunchIdentity struct {
				ProfileID string `json:"profileID"`
			} `json:"launchIdentity"`
			ServerResource *sshConnectionResource `json:"serverResource"`
			Connection     *sshRowConnection      `json:"connection"`
		} `json:"sshTerminalContext"`
	}
	if json.Unmarshal([]byte(pane.Payload), &row) != nil {
		return nil, sessionRefusal("invalid_request")
	}
	if !reconnectApplies(expected, row.Context.ServerResource, row.Context.Connection) {
		return nil, nil
	}
	stored, err := sshprofile.Read(ctx, tx, row.Context.LaunchIdentity.ProfileID)
	if err != nil {
		return nil, err
	}
	if stored == nil {
		return nil, sessionRefusal("profile_not_found")
	}
	if stored.Valid == nil || sshprofile.ValidateAddress(stored.Valid.Value.Address) != nil {
		return nil, sessionRefusal("invalid_profile")
	}
	profile := stored.Valid.Value
	connectionID, err := hostapi.NewUUID()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	generation, err := hostapi.NewUUID()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	resource := sshConnectionResource{Owner: h.identity, ConnectionID: connectionID, Generation: generation,
		TerminalID: "ssh-" + connectionID, ProfileID: profile.ID, ProfileRevision: profile.Revision}
	payload, err := setSSHConnection(pane.Payload, resource, sshRowConnection{State: sshAccepted})
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if err := recordSSHLaunchAttempt(ctx, tx, profile.ID, now); err != nil {
		return nil, err
	}
	pane.Payload, pane.UpdatedAt = payload, activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
		pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
		return nil, err
	}
	return &sessionEffect{upserts: sessionSnapshot{PaneTabs: []sessionPaneTab{pane}}, afterCommit: func() {
		h.invalidate(hostapi.DomainSSHProfiles) // the reconnect updated the profile's last-used
		h.owner.mu.Lock()
		defer h.owner.mu.Unlock()
		// registerSSHConnectionLocked closes the pane's old attempt.
		current, folder := h.owner.sshConnectionForPaneLocked(pane.ID), ""
		if current != nil {
			folder = current.snapshot.Folder
		}
		h.startSSHConnectionLocked(profile, pane.ID, resource, folder, current)
	}}, nil
}

// reconnectApplies reports whether the row shows the attempt the app named as
// down and not cleanly ended. Anything else is a no-op: a live attempt, a clean
// exit, a newer generation, or a pane the app thought had no resource.
func reconnectApplies(expected *string, resource *sshConnectionResource, connection *sshRowConnection) bool {
	if resource == nil || expected == nil {
		return resource == nil && expected == nil
	}
	if !strings.EqualFold(resource.Generation, *expected) {
		return false
	}
	if connection == nil {
		return true
	}
	switch connection.State {
	case sshFailed, sshLost:
		return true
	case sshDisconnected:
		return connection.ExitCode == nil || *connection.ExitCode != 0
	}
	return false
}
