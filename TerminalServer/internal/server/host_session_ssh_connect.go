package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"log"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// ssh.connect_profile adds an SSH pane for a saved profile and starts its
// connection. The row holds the launch identity and the connection resource
// minted here, never a credential. The connection is registered after the
// commit and before the batch is recorded, so no Mac sees the row without it.

// The starting grid. The first attach resizes the terminal.
const (
	sshConnectInitialCols = 80
	sshConnectInitialRows = 24
)

type sshConnectProfileArguments struct {
	WorkspaceTabID   string `json:"workspaceTabID"`
	SourcePaneID     string `json:"sourcePaneID"`
	Placement        string `json:"placement"`
	ProfileID        string `json:"profileID"`
	ExpectedRevision uint64 `json:"expectedRevision"`
	// CWD is the remote folder the session starts in.
	CWD string `json:"cwd"`
}

// sshLaunchSnapshot mirrors SSHProfileLaunchSnapshot: the profile without its
// credential links, tags or usage metadata.
type sshLaunchSnapshot struct {
	DisplayName        string                    `json:"displayName,omitempty"`
	Address            string                    `json:"address"`
	Username           *string                   `json:"username,omitempty"`
	Port               *uint16                   `json:"port,omitempty"`
	AuthenticationMode string                    `json:"authenticationMode"`
	IdentityFiles      []sshprofile.IdentityFile `json:"identityFileReferences"`
	Options            sshprofile.Options        `json:"supportedOptions"`
}

type sshLaunchIdentity struct {
	Kind            string            `json:"kind"`
	ProfileID       string            `json:"profileID"`
	ProfileRevision uint64            `json:"profileRevision"`
	Snapshot        sshLaunchSnapshot `json:"snapshot"`
}

func sshConnectProfile(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[sshConnectProfileArguments](bytes.NewReader(arguments))
	if args == nil || hostapi.UUIDFieldProblem("profileID", args.ProfileID) != nil {
		return nil, sessionRefusal("invalid_request")
	}
	if args.CWD != "" && !validRemotePath(args.CWD) {
		return nil, sessionRefusal("invalid_location")
	}
	create := &paneCreateArguments{WorkspaceTabID: args.WorkspaceTabID, SourcePaneID: args.SourcePaneID, Placement: args.Placement, Kind: "sshTerminal"}
	if err := create.checkPlacement(); err != nil {
		return nil, err
	}
	if h.owner == nil {
		return nil, sessionRefusal("ssh_unavailable")
	}
	stored, err := sshprofile.Read(ctx, tx, args.ProfileID)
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
	if args.ExpectedRevision != 0 && profile.Revision != args.ExpectedRevision {
		return nil, sessionRefusal("stale_revision")
	}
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

	label := profile.DisplayName
	if label == "" {
		label = "SSH"
	}
	create.ssh = &sshPaneSpec{title: "ssh " + label, context: map[string]any{
		"launchIdentity": sshLaunchIdentity{Kind: "profile", ProfileID: profile.ID, ProfileRevision: profile.Revision, Snapshot: sshLaunchSnapshot{
			DisplayName: profile.DisplayName, Address: profile.Address, Username: profile.Username, Port: profile.Port,
			AuthenticationMode: profile.AuthenticationMode, IdentityFiles: profile.IdentityFiles, Options: profile.Options,
		}},
		"resolvedDisplayLabel": label,
		"connection":           sshRowConnection{State: sshAccepted},
		"serverResource":       resource,
		"startupIntent":        "ssh_session",
		"titleMetadata":        map[string]string{},
	}}
	effect, err := createPane(ctx, h, tx, create, now)
	if err != nil {
		return nil, err
	}
	if err := recordSSHLaunchAttempt(ctx, tx, profile.ID, now); err != nil {
		return nil, err
	}
	paneID := effect.created["paneID"]
	effect.afterCommit = func() {
		h.invalidate(hostapi.DomainSSHProfiles) // the launch updated the profile's last-used
		h.owner.mu.Lock()
		defer h.owner.mu.Unlock()
		// The reply stays a success even if no connection starts: a retry from the
		// app would create a second pane.
		h.startSSHConnectionLocked(profile, paneID, resource, nil)
		// The launch takes owner.mu first, so it cannot have read the folder yet.
		if connection := h.owner.sshConnectionForPaneLocked(paneID); connection != nil {
			connection.startFolder = args.CWD
		}
	}
	return effect, nil
}

// startSSHConnectionLocked registers the connection a committed row names. The
// row shows it accepted, so one that cannot be registered is recorded failed:
// the pane's reconnect applies. Requires sessionMu and owner.mu.
func (h *hostServices) startSSHConnectionLocked(profile sshprofile.Profile, paneID string, resource sshConnectionResource, current *sshConnection) {
	s := h.owner
	snapshot, code := h.registerSSHConnectionLocked(profile, paneID, resource, sshConnectInitialCols, sshConnectInitialRows, current)
	if code == "" {
		s.sshConnections[resource.ConnectionID].rowWritten, _ = snapshot.rowProjection()
		return
	}
	log.Printf("ssh connect: connection for pane %s not started: %s", paneID, code)
	if current != nil {
		old := current.snapshot.Resource
		s.applySSHConnectionMethodLocked("ssh.close", managedTerminalReference{old.ConnectionID, old.Generation})
	}
	failed := &sshConnection{profile: profile, snapshot: &sshConnectionSnapshot{PaneID: paneID, Resource: resource,
		State: sshFailed, Error: code, EndedAt: time.Now().UnixMilli()}}
	s.sshConnections[resource.ConnectionID] = failed
	s.sshChangedLocked(failed)
}
