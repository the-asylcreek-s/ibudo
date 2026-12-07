package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

const hostActivityPageBytes = hostapi.PayloadLimit - 16*1024

// Offset pages describe one requested prefix. Readers must replace that prefix on
// refresh, since native inserts and retention can move offsets between requests.
type hostActivityFilter struct {
	EventType string `json:"eventType,omitempty"`
	Category  string `json:"category,omitempty"`
	Severity  string `json:"severity,omitempty"`
	Status    string `json:"status,omitempty"`
	ActionID  string `json:"actionID,omitempty"`
	PaneID    string `json:"paneID,omitempty"`
	RepoPath  string `json:"repoPath,omitempty"`
	HostAlias string `json:"hostAlias,omitempty"`
	Since     string `json:"since,omitempty"`
	Until     string `json:"until,omitempty"`
}

type hostActivityContext struct {
	WorkspaceID         *string `json:"workspaceID,omitempty"`
	WorkspaceTabID      *string `json:"workspaceTabID,omitempty"`
	PaneID              *string `json:"paneID,omitempty"`
	PaneIndexAtCreation *int64  `json:"paneIndexAtCreation,omitempty"`
	PaneKind            *string `json:"paneKind,omitempty"`
	PaneTitle           *string `json:"paneTitle,omitempty"`
	CWD                 *string `json:"cwd,omitempty"`
	RepoPath            *string `json:"repoPath,omitempty"`
	HostAlias           *string `json:"hostAlias,omitempty"`
	RemoteContext       *string `json:"remoteContext,omitempty"`
	ScopeType           *string `json:"scopeType,omitempty"`
	ScopeID             *string `json:"scopeID,omitempty"`
}

type hostActivityRecord struct {
	ID             string              `json:"id"`
	OccurredAt     string              `json:"occurredAt"`
	Category       string              `json:"category"`
	EventType      string              `json:"eventType"`
	Severity       string              `json:"severity"`
	Status         string              `json:"status"`
	Summary        string              `json:"summary"`
	Message        *string             `json:"message,omitempty"`
	ActionID       *string             `json:"actionID,omitempty"`
	DiagnosticCode *string             `json:"diagnosticCode,omitempty"`
	Recovery       *string             `json:"recovery,omitempty"`
	DurationMS     *int64              `json:"durationMS,omitempty"`
	AttentionState string              `json:"attentionState"`
	Context        hostActivityContext `json:"context"`
	Metadata       map[string]any      `json:"metadata"`
	TraceID        *string             `json:"traceID,omitempty"`
	SpanID         *string             `json:"spanID,omitempty"`
}

type hostActivityPage struct {
	Events     []hostActivityRecord `json:"events"`
	HasMore    bool                 `json:"hasMore"`
	NextOffset int                  `json:"nextOffset"`
}

const hostActivityColumns = `id,occurred_at,category,event_type,severity,status,summary,message,action_id,diagnostic_code,recovery,duration_ms,attention_state,workspace_id,workspace_tab_id,pane_id,pane_index_at_creation,pane_kind,pane_title,cwd,repo_path,host_alias,remote_context,scope_type,scope_id,metadata,trace_id,span_id`

func scanHostActivity(row interface{ Scan(...any) error }) (hostActivityRecord, error) {
	var r hostActivityRecord
	var raw string
	c := &r.Context
	err := row.Scan(&r.ID, &r.OccurredAt, &r.Category, &r.EventType, &r.Severity, &r.Status, &r.Summary, &r.Message, &r.ActionID, &r.DiagnosticCode, &r.Recovery, &r.DurationMS, &r.AttentionState, &c.WorkspaceID, &c.WorkspaceTabID, &c.PaneID, &c.PaneIndexAtCreation, &c.PaneKind, &c.PaneTitle, &c.CWD, &c.RepoPath, &c.HostAlias, &c.RemoteContext, &c.ScopeType, &c.ScopeID, &raw, &r.TraceID, &r.SpanID)
	r.Metadata = map[string]any{}
	var metadata map[string]any
	if json.Unmarshal([]byte(raw), &metadata) == nil {
		valid := true
		for _, v := range metadata {
			switch v.(type) {
			case nil, string, float64, bool:
			default:
				valid = false
			}
		}
		if valid && metadata != nil {
			r.Metadata = metadata
		}
	}
	return r, err
}

func (a *hostActivity) execute(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	if method == "activity.health" {
		return a.health(), ""
	}
	if method == "activity.get" {
		var req struct {
			ID string `json:"id"`
		}
		if hostapi.Decode(payload, &req) != nil || req.ID == "" || len(req.ID) > 256 {
			return nil, "invalid_request"
		}
		var event *hostActivityRecord
		err := a.storage.withDatabase(ctx, func(db *sql.DB) error {
			record, err := scanHostActivity(db.QueryRowContext(ctx, "SELECT "+hostActivityColumns+" FROM activity_events WHERE id=?", req.ID))
			if errors.Is(err, sql.ErrNoRows) {
				return nil
			}
			if err != nil {
				return err
			}
			data, err := json.Marshal(record)
			if err != nil {
				return err
			}
			if len(data) > hostActivityPageBytes {
				return errActivityTooLarge
			}
			event = &record
			return nil
		})
		return struct {
			Event *hostActivityRecord `json:"event"`
		}{event}, activityErrorCode(err)
	}
	if method != "activity.history" {
		return nil, "unsupported_method"
	}
	var req struct {
		Limit  int                `json:"limit"`
		Offset int                `json:"offset"`
		Filter hostActivityFilter `json:"filter"`
	}
	if hostapi.Decode(payload, &req) != nil || req.Limit < 1 || req.Limit > 10000 || req.Offset < 0 || req.Offset > 10000 {
		return nil, "invalid_request"
	}
	where, args, err := req.Filter.query()
	if err != nil {
		return nil, "invalid_request"
	}
	page := hostActivityPage{Events: []hostActivityRecord{}, NextOffset: req.Offset}
	err = a.storage.withDatabase(ctx, func(db *sql.DB) error {
		args = append(args, req.Limit+1, req.Offset)
		order := "occurred_at DESC,id DESC"
		if req.Filter.EventType == terminalNotificationEvent {
			order = "rowid DESC"
		}
		rows, err := db.QueryContext(ctx, "SELECT "+hostActivityColumns+" FROM activity_events"+where+" ORDER BY "+order+" LIMIT ? OFFSET ?", args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		size := 128
		for rows.Next() {
			if len(page.Events) == req.Limit {
				page.HasMore = true
				break
			}
			record, err := scanHostActivity(rows)
			if err != nil {
				return err
			}
			data, err := json.Marshal(record)
			if err != nil {
				return err
			}
			if size+len(data)+1 > hostActivityPageBytes {
				if len(page.Events) == 0 {
					return errActivityTooLarge
				}
				page.HasMore = true
				break
			}
			page.Events = append(page.Events, record)
			size += len(data) + 1
			page.NextOffset++
		}
		return rows.Err()
	})
	return page, activityErrorCode(err)
}

var errActivityTooLarge = errors.New("activity_record_too_large")

func activityErrorCode(err error) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, errActivityTooLarge):
		return "activity_record_too_large"
	case storageFailureCode(err) != "":
		return storageFailureCode(err)
	case errors.Is(err, context.Canceled):
		return "cancelled"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	default:
		return "storage_unavailable"
	}
}

func (f hostActivityFilter) query() (string, []any, error) {
	clauses := []string{}
	args := []any{}
	for _, field := range []struct{ column, value string }{{"category", f.Category}, {"event_type", f.EventType}, {"severity", f.Severity}, {"status", f.Status}, {"action_id", f.ActionID}, {"pane_id", f.PaneID}, {"repo_path", f.RepoPath}, {"host_alias", f.HostAlias}} {
		if len(field.value) > 8192 {
			return "", nil, errors.New("invalid_filter")
		}
		if field.value != "" {
			clauses = append(clauses, field.column+" = ?")
			args = append(args, field.value)
		}
	}
	for _, date := range []struct{ operator, value string }{{">=", f.Since}, {"<=", f.Until}} {
		if date.value == "" {
			continue
		}
		parsed, err := time.Parse(time.RFC3339Nano, date.value)
		if err != nil {
			return "", nil, err
		}
		clauses = append(clauses, "occurred_at "+date.operator+" ?")
		args = append(args, activityTimestamp(parsed))
	}
	if len(clauses) == 0 {
		return "", args, nil
	}
	return " WHERE " + strings.Join(clauses, " AND "), args, nil
}

func activityTimestamp(t time.Time) string { return t.UTC().Format("2006-01-02T15:04:05.000Z") }
