package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"strings"
	"unicode/utf8"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/remoteservers"
	"ibudo-terminal-server/internal/sshprofile"
)

func (h *hostServices) invalidateRemoteServers() uint64 {
	return h.invalidate(hostapi.DomainServers)
}

func (h *hostServices) startRemoteServers(dir, socket string) {
	home, _ := h.userHomeDir()
	relative := remoteservers.SocketRelative(socket, home)
	h.remoteServers = remoteservers.New(dir, h.peer(), h.invalidateRemoteServers, h.recordOwnerEvent, h.remoteServerProfile,
		func(ctx context.Context, profile sshprofile.Profile, remoteSocket string) (*remoteservers.Link, remoteservers.Failure) {
			return remoteservers.Connect(ctx, "/usr/bin/ssh", relative, profile, remoteSocket)
		})
}

func (h *hostServices) remoteServerProfile(ctx context.Context, id string) (sshprofile.Profile, string) {
	var profile sshprofile.Profile
	err := h.storage.WithReadDatabase(ctx, func(db *sql.DB) error {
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

func (h *hostServices) executeRemoteServers(ctx context.Context, method string, payload json.RawMessage) (any, remoteservers.Failure) {
	if method != "servers.list" && !directOwnerGUI(ctx) {
		return nil, remoteservers.Failure{Code: "local_owner_required"}
	}
	if h.remoteServers == nil {
		return nil, remoteservers.Failure{Code: "registry_unavailable"}
	}
	// The shared decoder accepts JSON null into a struct. These methods require an object.
	if !bytes.HasPrefix(bytes.TrimSpace(payload), []byte("{")) {
		return nil, remoteservers.Failure{Code: "invalid_request"}
	}
	switch method {
	case "servers.list":
		var request struct{}
		if hostapi.Decode(payload, &request) != nil {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		rows, code := h.remoteServers.List()
		var palette []string
		if directOwnerGUI(ctx) {
			palette = remoteservers.Palette[:]
		} else {
			// Nor is how this Mac reaches them their business.
			for i := range rows {
				rows[i].Color, rows[i].Routes = "", nil
			}
		}
		hostname, _ := os.Hostname()
		if hostname == "" {
			hostname = "localhost"
		}
		return struct {
			ColorPalette []string              `json:"colorPalette,omitempty"`
			Local        remoteservers.Version `json:"local"`
			Servers      []remoteservers.Row   `json:"servers"`
		}{palette, remoteservers.Version{Hostname: hostname, ProtocolVersion: hostapi.TerminalProtocolVersion, MinimumProtocolVersion: hostapi.MinimumTerminalProtocolVersion, Build: buildID, ServerVersion: hostapi.ServerVersion, DeviceKind: h.deviceKind}, rows}, remoteservers.Failure{Code: code}
	case "servers.kick":
		var request struct{}
		if hostapi.Decode(payload, &request) != nil {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		return struct{}{}, remoteservers.Failure{Code: h.remoteServers.Kick()}
	case "servers.add":
		var request struct {
			ProfileID   string `json:"profileID"`
			Address     string `json:"address"`
			Code        string `json:"code"`
			DisplayName string `json:"displayName"`
		}
		if !utf8.Valid(payload) || hostapi.Decode(payload, &request) != nil {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		name := strings.TrimSpace(request.DisplayName)
		if len(name) > remoteservers.NameLimit {
			return nil, remoteservers.Failure{Code: "name_too_long"}
		}
		// A profile, or an address with its code.
		address := strings.TrimSpace(request.Address)
		switch {
		case hostapi.ValidUUID(request.ProfileID) && address == "" && request.Code == "":
			return h.remoteServers.Add(ctx, request.ProfileID, name)
		case request.ProfileID == "" && address != "" && request.Code != "":
			return h.remoteServers.AddByCode(ctx, address, request.Code, name)
		}
		return nil, remoteservers.Failure{Code: "invalid_request"}
	case "servers.setProfile":
		var request struct {
			ID        string `json:"id"`
			ProfileID string `json:"profileID"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) || !hostapi.ValidUUID(request.ProfileID) {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		return struct{}{}, h.remoteServers.SetProfile(ctx, request.ID, request.ProfileID)
	case "servers.rename":
		var request struct {
			ID          string `json:"id"`
			DisplayName string `json:"displayName"`
		}
		if !utf8.Valid(payload) || hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		name := strings.TrimSpace(request.DisplayName)
		if name == "" {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		if len(name) > remoteservers.NameLimit {
			return nil, remoteservers.Failure{Code: "name_too_long"}
		}
		return struct{}{}, remoteservers.Failure{Code: h.remoteServers.Rename(request.ID, name)}
	case "servers.setColor":
		var request struct {
			ID    string `json:"id"`
			Color string `json:"color"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) || !remoteservers.ValidColor(request.Color) {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		return struct{}{}, remoteservers.Failure{Code: h.remoteServers.SetColor(request.ID, strings.ToUpper(request.Color))}
	case "servers.setEnabled":
		var request struct {
			ID      string `json:"id"`
			Enabled *bool  `json:"enabled"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) || request.Enabled == nil {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		return struct{}{}, remoteservers.Failure{Code: h.remoteServers.SetEnabled(request.ID, *request.Enabled)}
	default:
		var request struct {
			ID string `json:"id"`
		}
		if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) {
			return nil, remoteservers.Failure{Code: "invalid_request"}
		}
		switch method {
		case "servers.retry":
			return struct{}{}, remoteservers.Failure{Code: h.remoteServers.Retry(request.ID)}
		case "servers.removeProfile":
			return struct{}{}, h.remoteServers.RemoveProfile(ctx, request.ID)
		}
		return struct{}{}, remoteservers.Failure{Code: h.remoteServers.Remove(request.ID)}
	}
}
