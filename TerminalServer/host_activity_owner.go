package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/mattn/go-sqlite3"

	"ibudo-terminal-server/internal/hostapi"
)

const hostActivityWriteBytes = 48 * 1024

var (
	errActivityMissing   = errors.New("activity_missing")
	errActivityCategory  = errors.New("activity_category_mismatch")
	errActivityProducer  = errors.New("activity_foreign_producer")
	activityProducerKeys = [...]string{"producer_kind", "producer_instance", "owning_server", "epoch"}
)

type hostActivityAppend struct {
	hostActivityRecord
	ProducerInstance string `json:"producerInstance"`
}

type hostActivityReclassification struct {
	ID               string         `json:"id"`
	ExpectedCategory string         `json:"expectedCategory"`
	EventType        string         `json:"eventType"`
	Severity         string         `json:"severity"`
	Status           string         `json:"status"`
	Summary          string         `json:"summary"`
	DiagnosticCode   *string        `json:"diagnosticCode"`
	Metadata         map[string]any `json:"metadata"`
	Message          *string        `json:"message"`
	Recovery         *string        `json:"recovery"`
	DurationMS       *int64         `json:"durationMS"`
}

func (a *hostActivity) executeOwnerWrite(ctx context.Context, method string, payload json.RawMessage) string {
	if len(payload) > hostActivityWriteBytes {
		return "activity_record_too_large"
	}
	var write func(*sql.Tx) error
	switch method {
	case "activity.append":
		var req hostActivityAppend
		if hostapi.Decode(payload, &req) != nil || !validOwnerActivityAppend(req) {
			return "invalid_request"
		}
		write = func(tx *sql.Tx) error { return insertOwnerActivity(ctx, tx, req) }
	case "activity.reclassify":
		var req hostActivityReclassification
		if hostapi.Decode(payload, &req) != nil || !validOwnerActivityFields(req.ID, req.ExpectedCategory, req.EventType, req.Severity, req.Status, req.Summary, req.DiagnosticCode, req.Message, req.Recovery, req.DurationMS, req.Metadata) {
			return "invalid_request"
		}
		write = func(tx *sql.Tx) error { return reclassifyOwnerActivity(ctx, tx, req) }
	default:
		return "unsupported_method"
	}
	err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if err := write(tx); err != nil {
			return err
		}
		return tx.Commit()
	})
	switch {
	case errors.Is(err, errActivityConflict), errors.Is(err, errActivityMissing), errors.Is(err, errActivityCategory), errors.Is(err, errActivityProducer):
		return err.Error()
	default:
		return activityErrorCode(err)
	}
}

func validOwnerActivityAppend(req hostActivityAppend) bool {
	r, c := req.hostActivityRecord, req.Context
	if !validOwnerActivityFields(r.ID, r.Category, r.EventType, r.Severity, r.Status, r.Summary, r.DiagnosticCode, r.Message, r.Recovery, r.DurationMS, r.Metadata) ||
		!activityCode.MatchString(req.ProducerInstance) ||
		!activityValueIn(r.AttentionState, "none", "unread", "stale", "cleared") {
		return false
	}
	if _, err := time.Parse(time.RFC3339Nano, r.OccurredAt); err != nil {
		return false
	}
	if c.PaneKind != nil && !activityValueIn(*c.PaneKind, "terminal", "sshTerminal", "browser", "filePreview", "diff", "capturedPanel") {
		return false
	}
	if c.ScopeType != nil && !activityValueIn(*c.ScopeType, "app", "workspace", "tab", "pane", "panel", "repo", "host", "action") {
		return false
	}
	for _, value := range []*string{r.ActionID, r.TraceID, r.SpanID, c.WorkspaceID, c.WorkspaceTabID, c.PaneID, c.PaneTitle, c.CWD, c.RepoPath, c.HostAlias, c.RemoteContext, c.ScopeID} {
		if !boundedActivityText(value, 8192) {
			return false
		}
	}
	return true
}

func validOwnerActivityFields(id, category, eventType, severity, status, summary string, diagnosticCode, message, recovery *string, durationMS *int64, metadata map[string]any) bool {
	if strings.TrimSpace(id) == "" || !boundedActivityText(&id, 256) ||
		strings.TrimSpace(eventType) == "" || !boundedActivityText(&eventType, 256) ||
		!activityValueIn(category, "config", "keymap", "storage", "ssh", "remote_helper", "git", "github", "terminal", "file_tree", "browser", "system") ||
		!activityValueIn(severity, "debug", "info", "success", "warning", "error", "fatal") ||
		!activityValueIn(status, "started", "succeeded", "failed", "blocked", "recovered") {
		return false
	}
	if !boundedActivityText(&summary, 2048) || !boundedActivityText(message, 8192) || !boundedActivityText(diagnosticCode, 256) ||
		(durationMS != nil && *durationMS < 0) ||
		(recovery != nil && !activityValueIn(*recovery, "retryable", "needs_user_action", "degraded", "auto_recovered", "fatal")) {
		return false
	}
	for key, value := range metadata {
		if !boundedActivityText(&key, 256) {
			return false
		}
		switch value := value.(type) {
		case nil, bool, float64:
		case string:
			if !boundedActivityText(&value, 8192) {
				return false
			}
		default:
			return false
		}
	}
	return true
}

func boundedActivityText(value *string, maxBytes int) bool {
	return value == nil || (len(*value) <= maxBytes && !strings.ContainsRune(*value, 0))
}

func activityValueIn(value string, allowed ...string) bool {
	for _, candidate := range allowed {
		if candidate == value {
			return true
		}
	}
	return false
}

func insertOwnerActivity(ctx context.Context, tx *sql.Tx, req hostActivityAppend) error {
	r, c := req.hostActivityRecord, req.Context
	occurredAt, _ := time.Parse(time.RFC3339Nano, r.OccurredAt)
	metadata := ownerActivityMetadata(r.Metadata, map[string]any{
		"producer_kind": "client", "producer_instance": req.ProducerInstance,
	})
	raw, err := json.Marshal(metadata)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO activity_events("+hostActivityColumns+") VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
		r.ID, activityTimestamp(occurredAt), r.Category, r.EventType, r.Severity, r.Status, r.Summary, r.Message, r.ActionID, r.DiagnosticCode, r.Recovery, r.DurationMS, r.AttentionState,
		c.WorkspaceID, c.WorkspaceTabID, c.PaneID, c.PaneIndexAtCreation, c.PaneKind, c.PaneTitle, c.CWD, c.RepoPath, c.HostAlias, c.RemoteContext, c.ScopeType, c.ScopeID,
		string(raw), r.TraceID, r.SpanID)
	if err != nil {
		var sqliteErr sqlite3.Error
		if errors.As(err, &sqliteErr) && (sqliteErr.ExtendedCode == sqlite3.ErrConstraintPrimaryKey || sqliteErr.ExtendedCode == sqlite3.ErrConstraintUnique) {
			return errActivityConflict
		}
		return err
	}
	return pruneHostActivity(ctx, tx, time.Now())
}

func reclassifyOwnerActivity(ctx context.Context, tx *sql.Tx, req hostActivityReclassification) error {
	existing, err := scanHostActivity(tx.QueryRowContext(ctx, "SELECT "+hostActivityColumns+" FROM activity_events WHERE id=?", req.ID))
	if errors.Is(err, sql.ErrNoRows) {
		return errActivityMissing
	}
	if err != nil {
		return err
	}
	if existing.Category != req.ExpectedCategory {
		return errActivityCategory
	}
	if existing.Metadata["producer_kind"] == "server" {
		return errActivityProducer
	}
	raw, err := json.Marshal(ownerActivityMetadata(req.Metadata, existing.Metadata))
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `UPDATE activity_events SET event_type=?, severity=?, status=?, summary=?, diagnostic_code=?,
		metadata=?, message=COALESCE(?,message), recovery=COALESCE(?,recovery), duration_ms=COALESCE(?,duration_ms) WHERE id=?`,
		req.EventType, req.Severity, req.Status, req.Summary, req.DiagnosticCode, string(raw), req.Message, req.Recovery, req.DurationMS, req.ID)
	return err
}

func ownerActivityMetadata(input, attribution map[string]any) map[string]any {
	if input == nil {
		input = make(map[string]any)
	}
	for _, key := range activityProducerKeys {
		delete(input, key)
		if value, ok := attribution[key]; ok {
			input[key] = value
		}
	}
	return input
}
