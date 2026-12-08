package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
	"ibudo-terminal-server/internal/storage"
)

type sshImportSelection struct {
	Accepted     []string `json:"acceptedProfileIDs"`
	Warned       []string `json:"warnedProfileIDs"`
	Acknowledged []string `json:"acknowledgedExecutableRiskProfileIDs"`
	Defaults     bool     `json:"usesAcceptedDefaults"`
}
type sshImportCommitRequest struct {
	PreviewID string             `json:"previewID"`
	Selection sshImportSelection `json:"selection"`
}
type sshImportCommitResult struct {
	Profiles                []sshprofile.Profile `json:"profiles"`
	ConfirmationOperationID string               `json:"confirmationOperationID,omitempty"`
}

func (h *hostServices) executeSSHImport(ctx context.Context, method string, payload json.RawMessage, operationID string) (any, string) {
	if method == "ssh.import.preview" {
		var request struct {
			Path *string `json:"path,omitempty"`
		}
		if hostapi.Decode(payload, &request) != nil {
			return nil, "invalid_request"
		}
		home, err := os.UserHomeDir()
		if err != nil {
			return nil, "unavailable"
		}
		path := filepath.Join(home, ".ssh", "config")
		if request.Path != nil {
			path = *request.Path
		}
		if !filepath.IsAbs(path) || len(path) > 4096 || strings.ContainsRune(path, 0) {
			return nil, "invalid_request"
		}
		preview := sshprofile.PreviewImport(ctx, path, home)
		if ctx.Err() != nil {
			return nil, "cancelled"
		}
		return preview, ""
	}
	if method != "ssh.import.commit" {
		return nil, "unsupported_method"
	}
	var request sshImportCommitRequest
	if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.PreviewID) || !hostapi.ValidUUID(operationID) {
		return nil, "invalid_request"
	}
	preview, code := h.sshImportPreview(request.PreviewID)
	if code != "" {
		return nil, code
	}
	selected, err := selectSSHImport(preview, request.Selection)
	if err != nil {
		return nil, "invalid_request"
	}
	prior, code := h.claimSSHImportPreview(request.PreviewID, operationID)
	if code != "" {
		return nil, code
	}
	if prior != "" {
		return sshImportCommitResult{Profiles: []sshprofile.Profile{}, ConfirmationOperationID: prior}, ""
	}
	if len(selected) == 0 {
		return sshImportCommitResult{Profiles: []sshprofile.Profile{}}, ""
	}
	if h.storage == nil {
		return nil, "storage_unavailable"
	}
	var result sshImportCommitResult
	defer func() {
		status := "succeeded"
		if err != nil {
			status = "failed"
		}
		names := make([]string, 0, 3)
		for _, profile := range selected[:min(3, len(selected))] {
			names = append(names, activity.BoundedDisplayText(profile.DisplayName, 20))
		}
		label := strings.Join(names, ", ")
		if len(selected) > 3 {
			label += fmt.Sprintf(", +%d more", len(selected)-3)
		}
		if len(selected) == 1 {
			label += " (1 SSH profile)"
		} else {
			label += fmt.Sprintf(" (%d SSH profiles)", len(selected))
		}
		event := activity.OwnerEvent(activity.OwnerEventID("ssh_import", operationID), operationID, "ssh", "ssh.profile.import", status, map[string]any{"operation": "import", "count": len(result.Profiles), "display_name": label})
		source := ""
		if selected[0].Provenance != nil {
			source = selected[0].Provenance.SourceID
		}
		for _, profile := range selected {
			if profile.Provenance == nil || profile.Provenance.SourceID != source {
				source = ""
				break
			}
		}
		if source != "" {
			event.Metadata["source_name"] = source
		}
		if err != nil {
			event.DiagnosticCode = "import_failed"
		}
		h.recordOwnerEvent(event)
	}()
	err = h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		var err error
		result.Profiles, err = commitSSHImport(ctx, db, selected)
		if err == nil && len(result.Profiles) > 0 {
			h.invalidate(hostapi.DomainSSHProfiles)
		}
		return err
	})
	switch {
	case err == nil:
		return result, ""
	case storage.FailureCode(err) != "":
		return nil, storage.FailureCode(err)
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return nil, "cancelled"
	default:
		return nil, "storage_unavailable"
	}
}

// Confirmation consumes only profiles from the owner's retained preview. JSON
// supplied by a viewer cannot inject provenance, credentials or executable text.
func (h *hostServices) sshImportPreview(id string) (sshprofile.ImportPreview, string) {
	x := h.sshExchanges
	x.mu.Lock()
	defer x.mu.Unlock()
	entry := x.entries[id]
	if entry == nil || entry.method != "ssh.import.preview" || entry.receipt.State != "completed" || entry.receipt.Error != "" || entry.output == nil {
		return sshprofile.ImportPreview{}, "missing_preview"
	}
	var preview sshprofile.ImportPreview
	if json.NewDecoder(io.NewSectionReader(entry.output, 0, entry.receipt.Size)).Decode(&preview) != nil {
		return sshprofile.ImportPreview{}, "unavailable"
	}
	entry.timer.Reset(sshExchangeLifetime)
	return preview, ""
}
func selectSSHImport(preview sshprofile.ImportPreview, selection sshImportSelection) ([]sshprofile.Profile, error) {
	invalid := errors.New("invalid_selection")
	sets := []map[string]bool{{}, {}, {}}
	union := map[string]bool{}
	for i, values := range [][]string{selection.Accepted, selection.Warned, selection.Acknowledged} {
		if len(values) > 256 {
			return nil, invalid
		}
		for _, raw := range values {
			if !hostapi.ValidUUID(raw) {
				return nil, invalid
			}
			id := strings.ToUpper(raw)
			if sets[i][id] {
				return nil, invalid
			}
			sets[i][id] = true
			union[id] = true
		}
	}
	if len(union) > 256 || (selection.Defaults && len(union) != 0) {
		return nil, invalid
	}
	for id := range sets[0] {
		if sets[1][id] {
			return nil, invalid
		}
	}
	for id := range sets[2] {
		if !sets[1][id] {
			return nil, invalid
		}
	}
	profiles := []sshprofile.Profile{}
	for _, outcome := range preview.Outcomes {
		if outcome.Accepted != nil {
			candidate := outcome.Accepted.Value
			if (selection.Defaults && candidate.Selected) || (!selection.Defaults && sets[0][candidate.Profile.ID]) {
				profiles = append(profiles, candidate.Profile)
			}
		}
		if outcome.Warned != nil {
			candidate := outcome.Warned.Value
			if sets[1][candidate.Profile.ID] && sets[2][candidate.Profile.ID] {
				profiles = append(profiles, candidate.Profile)
			}
		}
	}
	return profiles, nil
}
func commitSSHImport(ctx context.Context, db *sql.DB, selected []sshprofile.Profile) ([]sshprofile.Profile, error) {
	result := []sshprofile.Profile{}
	if len(selected) == 0 {
		return result, nil
	}
	if len(selected) > 256 {
		return nil, errors.New("invalid_selection")
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	timestamp := float64(time.Now().UnixNano())/1e9 - sshprofile.FoundationEpochOffset
	for _, profile := range selected {
		if err = ctx.Err(); err != nil {
			return nil, err
		}
		if len(profile.CredentialLinks) != 0 {
			return nil, errors.New("invalid_credential_link")
		}
		profile.ID, err = hostapi.NewUUID()
		if err != nil {
			return nil, err
		}
		profile.Revision = 1
		profile.CreatedAt = timestamp
		profile.UpdatedAt = timestamp
		profile.LastSuccessfulConnectionAt = nil
		profile.LastLaunchAttemptAt = nil
		if reason := sshprofile.Validate(profile); reason != "" {
			return nil, errors.New(reason)
		}
		if err = sshprofile.Write(ctx, tx, profile, true); err != nil {
			return nil, err
		}
		result = append(result, profile)
	}
	if err = ctx.Err(); err != nil {
		return nil, err
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	return result, nil
}

// Claim before any database write. A later request can discover the original
// receipt, but cannot import the same preview again even if that receipt expires.
func (h *hostServices) claimSSHImportPreview(previewID, operationID string) (string, string) {
	x := h.sshExchanges
	x.mu.Lock()
	defer x.mu.Unlock()
	entry := x.entries[previewID]
	if entry == nil || entry.method != "ssh.import.preview" || entry.receipt.State != "completed" || entry.receipt.Error != "" {
		return "", "missing_preview"
	}
	if prior := entry.receipt.ConfirmationOperationID; prior != "" {
		return prior, ""
	}
	entry.receipt.ConfirmationOperationID = operationID
	return "", ""
}
