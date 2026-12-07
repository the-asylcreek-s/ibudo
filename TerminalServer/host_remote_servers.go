package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"strings"
	"unicode/utf8"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func (h *hostServices) invalidateRemoteServers() uint64 {
	return h.invalidate(hostapi.DomainServers)
}

func (h *hostServices) startRemoteServers(dir, socket string) {
	home, _ := os.UserHomeDir()
	relative := remoteServerSocketRelative(socket, home)
	h.remoteServers = newRemoteServers(dir, h.identity.ServerID, h.invalidateRemoteServers, h.recordOwnerEvent, h.remoteServerProfile,
		func(ctx context.Context, profile sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
			return connectRemoteSSH(ctx, "/usr/bin/ssh", relative, profile)
		})
}

func (h *hostServices) remoteServerProfile(ctx context.Context, id string) (sshprofile.Profile, string) {
	var profile sshprofile.Profile
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		read, err := sshprofile.Read(ctx, tx, id)
		if err != nil {
			return err
		}
		if read != nil && read.Valid != nil {
			profile = read.Valid.Value
		}
		return tx.Commit()
	})
	if err != nil || profile.ID == "" {
		return sshprofile.Profile{}, "profile_missing"
	}
	return profile, ""
}

func (h *hostServices) executeRemoteServers(ctx context.Context, method string, payload json.RawMessage) (any, remoteServerFailure) {
	if method != "servers.list" && !directOwnerGUI(ctx) {
		return nil, remoteServerFailure{code: "local_owner_required"}
	}
	if h.remoteServers == nil {
		return nil, remoteServerFailure{code: "registry_unavailable"}
	}
	// The shared decoder accepts JSON null into a struct. These methods require an object.
	if !bytes.HasPrefix(bytes.TrimSpace(payload), []byte("{")) {
		return nil, remoteServerFailure{code: "invalid_request"}
	}
	switch method {
	case "servers.list":
		var request struct{}
		if hostapi.Decode(payload, &request) != nil {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		rows, code := h.remoteServers.list()
		var palette []string
		if directOwnerGUI(ctx) {
			palette = remoteServerPalette[:]
		} else {
			for i := range rows {
				rows[i].Color = ""
			}
		}
		hostname, _ := os.Hostname()
		if hostname == "" {
			hostname = "localhost"
		}
		return struct {
			ColorPalette []string            `json:"colorPalette,omitempty"`
			Local        remoteServerVersion `json:"local"`
			Servers      []remoteServerRow   `json:"servers"`
		}{palette, remoteServerVersion{hostname, hostapi.TerminalProtocolVersion, buildID, h.deviceKind}, rows}, remoteServerFailure{code: code}
	case "servers.add":
		var request struct {
			ProfileID   string `json:"profileID"`
			DisplayName string `json:"displayName"`
		}
		if !utf8.Valid(payload) || hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ProfileID) {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		name := strings.TrimSpace(request.DisplayName)
		if len(name) > remoteServerNameLimit {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		return h.remoteServers.add(ctx, request.ProfileID, name)
	case "servers.rename":
		var request struct {
			ID          string `json:"id"`
			DisplayName string `json:"displayName"`
		}
		if !utf8.Valid(payload) || hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		name := strings.TrimSpace(request.DisplayName)
		if name == "" || len(name) > remoteServerNameLimit {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		return struct{}{}, remoteServerFailure{code: h.remoteServers.rename(request.ID, name)}
	case "servers.setColor":
		var request struct {
			ID    string `json:"id"`
			Color string `json:"color"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) || !validRemoteServerColor(request.Color) {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		return struct{}{}, remoteServerFailure{code: h.remoteServers.setColor(request.ID, strings.ToUpper(request.Color))}
	case "servers.setEnabled":
		var request struct {
			ID      string `json:"id"`
			Enabled *bool  `json:"enabled"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) || request.Enabled == nil {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		return struct{}{}, remoteServerFailure{code: h.remoteServers.setEnabled(request.ID, *request.Enabled)}
	default:
		var request struct {
			ID string `json:"id"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) {
			return nil, remoteServerFailure{code: "invalid_request"}
		}
		if method == "servers.retry" {
			return struct{}{}, remoteServerFailure{code: h.remoteServers.retry(request.ID)}
		}
		return struct{}{}, remoteServerFailure{code: h.remoteServers.remove(request.ID)}
	}
}
