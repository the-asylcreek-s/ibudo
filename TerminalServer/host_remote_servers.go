package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"os"
)

func (h *hostServices) remoteServerProfile(ctx context.Context, id string) (sshProfile, string) {
	var profile sshProfile
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		read, err := readSSHProfile(ctx, tx, id)
		if err != nil {
			return err
		}
		if read != nil && read.Valid != nil {
			profile = read.Valid.Value
		}
		return tx.Commit()
	})
	if err != nil || profile.ID == "" {
		return sshProfile{}, "profile_missing"
	}
	return profile, ""
}

func (h *hostServices) executeRemoteServers(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	if method != "servers.list" && !directOwnerGUI(ctx) {
		return nil, "local_owner_required"
	}
	if h.remoteServers == nil {
		return nil, "registry_unavailable"
	}
	// The shared decoder accepts JSON null into a struct. These methods require an object.
	if !bytes.HasPrefix(bytes.TrimSpace(payload), []byte("{")) {
		return nil, "invalid_request"
	}
	switch method {
	case "servers.list":
		var request struct{}
		if decodeSSHRequest(payload, &request) != nil {
			return nil, "invalid_request"
		}
		rows, code := h.remoteServers.list()
		hostname, _ := os.Hostname()
		return struct {
			Local   remoteServerVersion `json:"local"`
			Servers []remoteServerRow   `json:"servers"`
		}{remoteServerVersion{hostname, protocolVersion, buildID}, rows}, code
	case "servers.add":
		var request struct {
			ProfileID string `json:"profileID"`
		}
		if decodeSSHRequest(payload, &request) != nil || !sshUUID(request.ProfileID) {
			return nil, "invalid_request"
		}
		return h.remoteServers.add(ctx, request.ProfileID)
	default:
		var request struct {
			ID string `json:"id"`
		}
		if decodeSSHRequest(payload, &request) != nil || !sshUUID(request.ID) {
			return nil, "invalid_request"
		}
		if method == "servers.retry" {
			return struct{}{}, h.remoteServers.retry(request.ID)
		}
		return struct{}{}, h.remoteServers.remove(request.ID)
	}
}
