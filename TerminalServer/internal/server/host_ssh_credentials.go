package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
	"ibudo-terminal-server/internal/storage"
)

var sshCredentialOwnerMethods = []string{
	"ssh.credentials.profile", "ssh.credentials.references", "ssh.credentials.preflight",
	"ssh.credentials.create", "ssh.credentials.update", "ssh.credentials.unlink",
	"ssh.credentials.delete", "ssh.credentials.deleteInvalid", "ssh.credentials.advanceUpdatedAt",
	"ssh.credentials.pending.record", "ssh.credentials.pending.upperBound", "ssh.credentials.pending.page",
	"ssh.credentials.pending.prepare", "ssh.credentials.pending.complete", "ssh.credentials.pending.discard",
}

var errInvalidCredentialRequest = errors.New("invalid_request")

type sshCredentialReference struct {
	ID        sshprofile.CredentialID `json:"id"`
	CreatedAt float64                 `json:"createdAt"`
	UpdatedAt float64                 `json:"updatedAt"`
}

type sshLinkedCredential struct {
	Purpose   string                 `json:"purpose"`
	Reference sshCredentialReference `json:"reference"`
}

type sshCredentialPreflight struct {
	Outcome    string                `json:"outcome"`
	References []sshLinkedCredential `json:"references,omitempty"`
}

type sshCredentialProfileRequest struct {
	ID               string                      `json:"id,omitempty"`
	ExpectedRevision uint64                      `json:"expectedRevision,omitempty"`
	Draft            *sshprofile.Draft           `json:"draft,omitempty"`
	Links            []sshprofile.CredentialLink `json:"links,omitempty"`
	Purpose          string                      `json:"purpose,omitempty"`
	Token            string                      `json:"token,omitempty"`
}

func (h *hostServices) executeSSHCredentials(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	if h.storage == nil {
		return nil, "storage_unavailable"
	}
	operation := strings.TrimPrefix(method, "ssh.credentials.")
	var result any
	var renamedProfileID string
	err := h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		var invalidate bool
		switch operation {
		case "profile", "references", "preflight":
			result, err = readOwnerSSHCredentials(ctx, tx, operation, payload)
		case "create", "update", "unlink", "delete", "deleteInvalid":
			var request sshCredentialProfileRequest
			if hostapi.Decode(payload, &request) != nil || !request.valid(operation) {
				return errInvalidCredentialRequest
			}
			mutation, mutationErr := mutateOwnerSSHCredentials(ctx, tx, operation, request)
			result, err = mutation, mutationErr
			if err == nil && mutation.Outcome != "succeeded" {
				return nil // Roll back any work preceding a rejected mutation.
			}
			invalidate = true
			if mutation.nameChanged {
				renamedProfileID = mutation.Profile.ID
			}
		default:
			result, err = executeSSHPendingCredentials(ctx, tx, operation, payload)
			invalidate = operation == "advanceUpdatedAt"
		}
		if err != nil {
			return err
		}
		if err := tx.Commit(); err != nil {
			return err
		}
		if invalidate {
			h.invalidate(hostapi.DomainSSHProfiles)
		}
		return nil
	})
	switch {
	case err == nil:
		if renamedProfileID != "" {
			// The profile has committed: a client disconnect must not cancel the pane
			// update, and a failed pane update must not report the profile as failed.
			h.updateProfilePaneNames(context.WithoutCancel(ctx), renamedProfileID)
		}
		return result, ""
	case storage.FailureCode(err) != "":
		return nil, storage.FailureCode(err)
	case errors.Is(err, errInvalidCredentialRequest):
		return nil, "invalid_request"
	case errors.Is(err, errSSHCredentialMetadata):
		return nil, "invalid_credential_metadata"
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return nil, "cancelled"
	default:
		return nil, "storage_unavailable"
	}
}

func readOwnerSSHCredentials(ctx context.Context, tx *sql.Tx, operation string, payload json.RawMessage) (any, error) {
	var request struct {
		ID               string `json:"id"`
		ExpectedRevision uint64 `json:"expectedRevision,omitempty"`
	}
	if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.ID) ||
		(operation == "preflight") != (request.ExpectedRevision != 0) {
		return nil, errInvalidCredentialRequest
	}
	id := strings.ToUpper(request.ID)
	switch operation {
	case "profile":
		profile, err := sshprofile.Read(ctx, tx, id)
		return struct {
			Profile *sshprofile.ReadResult `json:"profile"`
		}{profile}, err
	case "references":
		references, err := readSSHCredentialReferences(ctx, tx, id)
		return struct {
			References []sshLinkedCredential `json:"references"`
		}{references}, err
	default:
		profile, outcome, err := loadCredentialMutationProfile(ctx, tx, id, request.ExpectedRevision)
		reply := sshCredentialPreflight{Outcome: outcome}
		if err != nil || profile == nil {
			return reply, err
		}
		reply.References, err = readSSHCredentialReferences(ctx, tx, id)
		return reply, err
	}
}

var errSSHCredentialMetadata = errors.New("invalid_credential_metadata")

const validSSHCredentialMetadata = `typeof(c.created_at) IN ('real','integer') AND typeof(c.updated_at) IN ('real','integer')
 AND c.created_at > -1.7976931348623157e308 AND c.created_at < 1.7976931348623157e308
 AND c.updated_at > -1.7976931348623157e308 AND c.updated_at < 1.7976931348623157e308
 AND c.updated_at >= c.created_at`

func validSSHCredentialPurpose(purpose string) bool {
	return purpose == "login_password" || purpose == "private_key_passphrase" || purpose == "administrator_password"
}

// Invalid profile deletion keeps only safely typed IDs. Normal reads fail closed
// if any link is malformed or lacks metadata.
func readSSHCredentialReferenceRows(ctx context.Context, tx *sql.Tx, id string) ([]sshprofile.Row, error) {
	return sshprofile.ReadRows(ctx, tx, `SELECT `+sshprofile.BoundedText("purpose", 64)+`,`+
		sshprofile.BoundedText("credential_id", 36)+`,
		CASE WHEN `+validSSHCredentialMetadata+` THEN CAST(c.created_at AS REAL) END AS created_at,
		CASE WHEN `+validSSHCredentialMetadata+` THEN CAST(c.updated_at AS REAL) END AS updated_at
		FROM ssh_profile_credential_links l LEFT JOIN ssh_credentials c ON c.id=l.credential_id
		WHERE l.profile_id=? ORDER BY CASE l.purpose
		WHEN 'login_password' THEN 0 WHEN 'private_key_passphrase' THEN 1
		WHEN 'administrator_password' THEN 2 ELSE 3 END LIMIT 257`, id)
}

func decodeSSHCredentialReference(row sshprofile.Row) (sshLinkedCredential, bool) {
	purpose, id := row.Text("purpose"), row.Text("credential_id")
	created, createdOK := row["created_at"].(float64)
	updated, updatedOK := row["updated_at"].(float64)
	if !validSSHCredentialPurpose(purpose) || !hostapi.ValidUUID(id) || !createdOK || !updatedOK {
		return sshLinkedCredential{}, false
	}
	return sshLinkedCredential{purpose, sshCredentialReference{
		sshprofile.CredentialID{RawValue: strings.ToUpper(id)}, created - sshprofile.FoundationEpochOffset, updated - sshprofile.FoundationEpochOffset,
	}}, true
}

func readSSHCredentialReferences(ctx context.Context, tx *sql.Tx, id string) ([]sshLinkedCredential, error) {
	rows, err := readSSHCredentialReferenceRows(ctx, tx, id)
	if err != nil {
		return nil, err
	}
	if len(rows) > 3 {
		return nil, errSSHCredentialMetadata
	}
	result := make([]sshLinkedCredential, 0, len(rows))
	for _, row := range rows {
		reference, ok := decodeSSHCredentialReference(row)
		if !ok {
			return nil, errSSHCredentialMetadata
		}
		result = append(result, reference)
	}
	return result, nil
}
