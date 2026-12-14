package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
	"ibudo-terminal-server/internal/storage"
)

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
	withDatabase := h.storage.WithDatabase
	if sshProfileMethodReads(method) {
		withDatabase = h.storage.WithReadDatabase
	}
	err := withDatabase(ctx, func(db *sql.DB) error {
		if sshProfileMethodMutates(method) {
			var identity struct {
				ID string `json:"id"`
			}
			_ = json.Unmarshal(payload, &identity)
			if hostapi.ValidUUID(identity.ID) {
				_ = db.QueryRowContext(ctx, "SELECT display_name FROM ssh_profiles WHERE id=?", strings.ToUpper(identity.ID)).Scan(&displayName)
			}
		}
		switch method {
		case "ssh.profiles.list":
			var request struct{}
			if err := hostapi.Decode(payload, &request); err != nil {
				return err
			}
			profiles, err := sshprofile.List(ctx, db)
			result = struct {
				Profiles []sshprofile.ReadResult `json:"profiles"`
			}{profiles}
			return err
		case "ssh.profiles.read":
			var request struct {
				ID string `json:"id"`
			}
			if err := hostapi.Decode(payload, &request); err != nil {
				return err
			}
			if err := hostapi.UUIDFieldProblem("id", request.ID); err != nil {
				return err
			}
			tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
			if err != nil {
				return err
			}
			defer tx.Rollback()
			profile, err := sshprofile.Read(ctx, tx, request.ID)
			if err != nil {
				return err
			}
			result = struct {
				Profile *sshprofile.ReadResult `json:"profile"`
			}{profile}
			return tx.Commit()
		case "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken":
			var request struct {
				ID string `json:"id"`
			}
			if err := hostapi.Decode(payload, &request); err != nil {
				return err
			}
			reply, err := sshprofile.ReadRecovery(ctx, db, request.ID, method == "ssh.profiles.invalidDeletionToken")
			result = reply
			return err
		case "ssh.profiles.recover", "ssh.profiles.deleteInvalid":
			var request sshprofile.RecoveryRequest
			if err := hostapi.Decode(payload, &request); err != nil {
				return err
			}
			mutation, err := sshprofile.MutateRecovery(ctx, db, request, method == "ssh.profiles.deleteInvalid")
			result = mutation
			if err == nil && mutation.Outcome == "succeeded" {
				h.invalidate(hostapi.DomainSSHProfiles)
			}
			return err
		default:
			var request sshprofile.Mutation
			if err := hostapi.Decode(payload, &request); err != nil {
				return err
			}
			mutation, err := sshprofile.Mutate(ctx, db, strings.TrimPrefix(method, "ssh.profiles."), request)
			result = mutation
			if err == nil && mutation.Outcome == "succeeded" {
				h.invalidate(hostapi.DomainSSHProfiles)
			}
			return err
		}
	})
	if err == nil {
		if mutation, ok := result.(sshprofile.MutationResult); ok && mutation.NameChanged {
			// The profile has committed: a client disconnect must not cancel the pane
			// update, and a failed pane update must not report the profile as failed.
			h.updateProfilePaneNames(context.WithoutCancel(ctx), mutation.Profile.ID)
		}
		return result, "", ""
	}
	if code := storage.FailureCode(err); code != "" {
		return nil, code, ""
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return nil, "cancelled", ""
	}
	switch err.Error() {
	case "invalid_request", "too_large", "unsupported_method":
		return nil, err.Error(), hostapi.RequestErrorDetail(err)
	case "invalid_revision", "empty_display_name", "empty_address", "invalid_username", "invalid_port", "invalid_authentication_mode", "too_many_values", "invalid_identity_file_path", "value_too_long", "invalid_supported_option", "invalid_environment_assignment", "invalid_local_command_policy", "invalid_ssh_address":
		return nil, "invalid_profile", ""
	default:
		return nil, "storage_unavailable", ""
	}
}

// Reads run on the query-only pool; any method not named here may write.
func sshProfileMethodReads(method string) bool {
	switch method {
	case "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken":
		return true
	default:
		return false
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

func (h *hostServices) recordSSHProfileMutation(method string, payload json.RawMessage, result any, code string, previousName string) {
	operation := strings.TrimPrefix(method, "ssh.profiles.")
	var request struct {
		ID    string            `json:"id"`
		Draft *sshprofile.Draft `json:"draft"`
	}
	// This read only extracts the identity and human label. Credentials, options,
	// command strings and authentication material never enter the event.
	_ = json.Unmarshal(payload, &request)
	mutation, _ := result.(sshprofile.MutationResult)
	status := "succeeded"
	if code != "" {
		status = "failed"
	} else if mutation.Outcome != "succeeded" {
		status = "blocked"
	}
	if mutation.Outcome == "missing" {
		status = "failed"
		code = "profile_missing"
	}
	label := previousName
	if request.Draft != nil {
		label = request.Draft.DisplayName
	}
	if mutation.Profile != nil {
		label = mutation.Profile.DisplayName
		request.ID = mutation.Profile.ID
	}
	if !hostapi.ValidUUID(request.ID) {
		request.ID = ""
	}
	id := activity.OwnerEventID("ssh_profile", h.identity.Epoch, time.Now().UTC().Format(time.RFC3339Nano))
	event := activity.OwnerEvent(id, id, "ssh", "ssh.profile."+operation, status, map[string]any{"operation": operation, "display_name": label})
	event.Context = activity.Context{HostAlias: activity.Text(label), ScopeType: activity.Text("host"), ScopeID: activity.Text(request.ID)}
	event.DiagnosticCode = code
	if status == "blocked" {
		switch mutation.Outcome {
		case "stale":
			event.DiagnosticCode = "profile_conflict"
		case "local_authentication_required":
			event.DiagnosticCode = "local_authentication_required"
		default:
			event.Status, event.Severity, event.DiagnosticCode = "failed", "warning", "profile_unavailable"
		}
	}
	h.recordOwnerEvent(event)
}
