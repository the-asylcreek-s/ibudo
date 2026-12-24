package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
	"ibudo-terminal-server/internal/storage"
)

const sshImportMaxAliases = 1024

type sshImportCommitRequest struct {
	PreviewID string   `json:"previewID"`
	Aliases   []string `json:"aliases"`
}
type sshImportCommitResult struct {
	Profiles                []sshprofile.Profile `json:"profiles"`
	ConfirmationOperationID string               `json:"confirmationOperationID,omitempty"`
}

func (h *hostServices) executeSSHImport(ctx context.Context, method string, payload json.RawMessage, operationID string) (any, string) {
	switch method {
	case "ssh.import.preview":
		return h.previewSSHImport(ctx, payload)
	case "ssh.import.commit":
		return h.commitSSHImport(ctx, payload, operationID)
	}
	return nil, "unsupported_method"
}

// The preview takes no input: the owner always reads its own ~/.ssh/config, so a
// peer cannot point it at another file.
func (h *hostServices) previewSSHImport(ctx context.Context, payload json.RawMessage) (any, string) {
	var request struct{}
	if hostapi.Decode(payload, &request) != nil {
		return nil, "invalid_request"
	}
	home, err := h.userHomeDir()
	if err != nil {
		return nil, "unavailable"
	}
	if h.storage == nil {
		return nil, "storage_unavailable"
	}
	var existing map[string]bool
	err = h.storage.WithReadDatabase(ctx, func(db *sql.DB) error {
		var err error
		existing, err = sshprofile.ExistingAliasKeys(ctx, db)
		return err
	})
	if err != nil {
		return nil, sshImportFailureCode(err)
	}
	preview := sshprofile.PreviewImport(ctx, home, existing)
	if ctx.Err() != nil {
		return nil, "cancelled"
	}
	return preview, ""
}

func (h *hostServices) commitSSHImport(ctx context.Context, payload json.RawMessage, operationID string) (any, string) {
	var request sshImportCommitRequest
	if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.PreviewID) || !hostapi.ValidUUID(operationID) {
		return nil, "invalid_request"
	}
	preview, code := h.sshImportPreview(request.PreviewID)
	if code != "" {
		return nil, code
	}
	selected, ok := selectImportAliases(preview, request.Aliases)
	if !ok {
		return nil, "invalid_request"
	}
	prior, code := h.claimSSHImportPreview(request.PreviewID, operationID)
	if code != "" {
		return nil, code
	}
	if prior != "" {
		return sshImportCommitResult{Profiles: []sshprofile.Profile{}, ConfirmationOperationID: prior}, ""
	}
	if h.storage == nil {
		return nil, "storage_unavailable"
	}
	var result sshImportCommitResult
	err := h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		var err error
		result.Profiles, err = writeImportedProfiles(ctx, db, selected)
		if err == nil && len(result.Profiles) > 0 {
			h.invalidate(hostapi.DomainSSHProfiles)
		}
		return err
	})
	h.recordOwnerEvent(sshImportActivity(operationID, selected, len(result.Profiles), err))
	if err != nil {
		return nil, sshImportFailureCode(err)
	}
	return result, ""
}

func sshImportFailureCode(err error) string {
	switch {
	case storage.FailureCode(err) != "":
		return storage.FailureCode(err)
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return "cancelled"
	}
	return "storage_unavailable"
}

func sshImportActivity(operationID string, selected []sshprofile.ImportAlias, imported int, err error) activity.Event {
	names := make([]string, 0, 3)
	for _, alias := range selected[:min(3, len(selected))] {
		names = append(names, activity.BoundedDisplayText(alias.Alias, 20))
	}
	label := strings.Join(names, ", ")
	if len(selected) > 3 {
		label += fmt.Sprintf(", +%d more", len(selected)-3)
	}
	if err == nil && imported < len(selected) {
		label += fmt.Sprintf(" (%d of %d SSH profiles)", imported, len(selected))
	} else if len(selected) == 1 {
		label += " (1 SSH profile)"
	} else {
		label += fmt.Sprintf(" (%d SSH profiles)", len(selected))
	}
	status := "succeeded"
	if err != nil {
		status = "failed"
	}
	event := activity.OwnerEvent(activity.OwnerEventID("ssh_import", operationID), operationID, "ssh", "ssh.profile.import", status, map[string]any{"operation": "import", "count": imported, "display_name": label})
	source := selected[0].SourceFile
	for _, alias := range selected {
		if alias.SourceFile != source {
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
	return event
}

// Confirmation consumes only the owner's retained preview, so a viewer can name
// aliases but cannot supply anything else about the profile.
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

// selectImportAliases resolves the requested names against the preview. It fails
// on an empty list, duplicates, unknown aliases and aliases already imported.
func selectImportAliases(preview sshprofile.ImportPreview, aliases []string) ([]sshprofile.ImportAlias, bool) {
	if len(aliases) == 0 || len(aliases) > sshImportMaxAliases {
		return nil, false
	}
	previewed := map[string]sshprofile.ImportAlias{}
	for _, alias := range preview.Aliases {
		previewed[alias.Alias] = alias
	}
	selected := make([]sshprofile.ImportAlias, 0, len(aliases))
	seen := map[string]bool{}
	for _, name := range aliases {
		alias, ok := previewed[name]
		key := strings.ToLower(name)
		if !ok || alias.AlreadyImported || seen[key] {
			return nil, false
		}
		seen[key] = true
		selected = append(selected, alias)
	}
	return selected, true
}

// writeImportedProfiles inserts the aliases that still have no profile when the
// transaction starts; aliases created since the preview are left out.
func writeImportedProfiles(ctx context.Context, db *sql.DB, selected []sshprofile.ImportAlias) ([]sshprofile.Profile, error) {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	keys, err := sshprofile.ExistingAliasKeys(ctx, tx)
	if err != nil {
		return nil, err
	}
	timestamp := float64(time.Now().UnixNano())/1e9 - sshprofile.FoundationEpochOffset
	result := []sshprofile.Profile{}
	for _, alias := range selected {
		if err = ctx.Err(); err != nil {
			return nil, err
		}
		key := strings.ToLower(alias.Alias)
		if keys[key] {
			continue
		}
		id, err := hostapi.NewUUID()
		if err != nil {
			return nil, err
		}
		profile := sshprofile.ImportedProfile(alias, id, timestamp)
		if reason := sshprofile.Validate(profile); reason != "" {
			return nil, errors.New(reason)
		}
		if err = sshprofile.Write(ctx, tx, profile, true); err != nil {
			return nil, err
		}
		keys[key] = true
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
