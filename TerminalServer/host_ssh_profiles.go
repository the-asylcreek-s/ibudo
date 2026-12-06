package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"strings"
)

func decodeSSHRequest(data json.RawMessage, value any) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		return decodeRequestProblem(err)
	}
	var extra any
	if err := decoder.Decode(&extra); err != io.EOF {
		return &requestError{"the request has trailing data"}
	}
	return nil
}

func (h *hostServices) executeSSHProfiles(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	result, code, _ := h.executeSSHProfilesDetailed(ctx, method, payload)
	return result, code
}

// The detail names the offending field of an invalid_request, never its value.
func (h *hostServices) executeSSHProfilesDetailed(ctx context.Context, method string, payload json.RawMessage) (resultValue any, resultCode string, detail string) {
	displayName := ""
	if sshProfileMethodMutates(method) {
		defer func() { h.recordSSHProfileMutation(method, payload, resultValue, resultCode, displayName) }()
	}
	if h.storage == nil {
		return nil, "storage_unavailable", ""
	}
	var result any
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		if sshProfileMethodMutates(method) {
			var identity struct {
				ID string `json:"id"`
			}
			_ = json.Unmarshal(payload, &identity)
			if sshUUID(identity.ID) {
				_ = db.QueryRowContext(ctx, "SELECT display_name FROM ssh_profiles WHERE id=?", strings.ToUpper(identity.ID)).Scan(&displayName)
			}
		}
		switch method {
		case "ssh.profiles.list":
			var request struct{}
			if err := decodeSSHRequest(payload, &request); err != nil {
				return err
			}
			profiles, err := listSSHProfiles(ctx, db)
			result = struct {
				Profiles []sshProfileReadResult `json:"profiles"`
			}{profiles}
			return err
		case "ssh.profiles.read":
			var request struct {
				ID string `json:"id"`
			}
			if err := decodeSSHRequest(payload, &request); err != nil {
				return err
			}
			if err := uuidFieldProblem("id", request.ID); err != nil {
				return err
			}
			tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
			if err != nil {
				return err
			}
			defer tx.Rollback()
			profile, err := readSSHProfile(ctx, tx, request.ID)
			if err != nil {
				return err
			}
			result = struct {
				Profile *sshProfileReadResult `json:"profile"`
			}{profile}
			return tx.Commit()
		case "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken":
			var request struct {
				ID string `json:"id"`
			}
			if err := decodeSSHRequest(payload, &request); err != nil {
				return err
			}
			reply, err := readSSHRecovery(ctx, db, request.ID, method == "ssh.profiles.invalidDeletionToken")
			result = reply
			return err
		case "ssh.profiles.recover", "ssh.profiles.deleteInvalid":
			var request sshRecoveryRequest
			if err := decodeSSHRequest(payload, &request); err != nil {
				return err
			}
			mutation, err := mutateSSHRecovery(ctx, db, request, method == "ssh.profiles.deleteInvalid")
			result = mutation
			if err == nil && mutation.Outcome == "succeeded" {
				h.invalidate(hostDomainSSHProfiles)
			}
			return err
		default:
			var request sshProfileMutation
			if err := decodeSSHRequest(payload, &request); err != nil {
				return err
			}
			mutation, err := mutateSSHProfile(ctx, db, strings.TrimPrefix(method, "ssh.profiles."), request)
			result = mutation
			if err == nil && mutation.Outcome == "succeeded" {
				h.invalidate(hostDomainSSHProfiles)
			}
			return err
		}
	})
	if err == nil {
		if mutation, ok := result.(sshProfileMutationResult); ok && mutation.nameChanged {
			// The profile has committed: a client disconnect must not cancel the pane
			// update, and a failed pane update must not report the profile as failed.
			h.updateProfilePaneNames(context.WithoutCancel(ctx), mutation.Profile.ID)
		}
		return result, "", ""
	}
	if code := storageFailureCode(err); code != "" {
		return nil, code, ""
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return nil, "cancelled", ""
	}
	switch err.Error() {
	case "invalid_request", "too_large", "unsupported_method":
		return nil, err.Error(), requestErrorDetail(err)
	case "invalid_revision", "empty_display_name", "empty_address", "invalid_username", "invalid_port", "invalid_authentication_mode", "too_many_values", "invalid_identity_file_path", "value_too_long", "invalid_supported_option", "invalid_environment_assignment", "invalid_local_command_policy", "invalid_ssh_address":
		return nil, "invalid_profile", ""
	default:
		return nil, "storage_unavailable", ""
	}
}

func sshProfileMethodMutates(method string) bool {
	switch method {
	case "ssh.profiles.create", "ssh.profiles.update", "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete", "ssh.profiles.recover", "ssh.profiles.deleteInvalid":
		return true
	default:
		return false
	}
}
