package activity

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"reflect"
	"regexp"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

const hostActivityPendingLimit = 256

// Server producers use this API. Direct GUI writes use the separate typed RPCs.
// Notifications are the only events with caller-supplied display text.
type Event struct {
	ID             string
	OperationID    string
	Category       string
	EventType      string
	Severity       string
	Status         string
	DiagnosticCode string
	Summary        string
	Message        string
	OccurredAt     time.Time
	DurationMS     *int64
	Metadata       map[string]any
	Context        Context
}

type Health struct {
	Failures uint64 `json:"failures"`
	LastCode string `json:"lastCode,omitempty"`
	Pending  int    `json:"pending"`
	Dropped  uint64 `json:"dropped"`
}

type Log struct {
	storage               *storage.Store
	identity              hostapi.Identity
	mu                    sync.Mutex
	pending               []Event
	failureCount          uint64
	lastCode              string
	dropped               uint64
	retryTimer            *time.Timer
	retryAttempt          int
	RetryBaseDelay        time.Duration
	NotificationCommitted func()
	// PruneEvery overrides the inserts between retention passes. Zero keeps the default.
	PruneEvery int
	prune      pruner
}

func New(storage *storage.Store, identity hostapi.Identity) *Log {
	return &Log{storage: storage, identity: identity}
}

func (a *Log) Health() Health {
	a.mu.Lock()
	defer a.mu.Unlock()
	return Health{a.failureCount, a.lastCode, len(a.pending), a.dropped}
}

var ErrConflict = errors.New("activity_conflict")
var errActivityInvalid = errors.New("activity_invalid")
var activityCode = regexp.MustCompile(`^[A-Za-z0-9_.:/-]{1,192}$`)
var activityTmuxPaneID = regexp.MustCompile(`^%[0-9]{1,10}$`)

func (a *Log) recordFailure(err error) {
	a.failureCount++
	switch {
	case errors.Is(err, ErrConflict):
		a.lastCode = "activity_conflict"
	case errors.Is(err, errActivityInvalid):
		a.lastCode = "activity_invalid"
	default:
		a.lastCode = errorCode(err)
	}
}

func (a *Log) Write(ctx context.Context, event Event) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	event, err := Sanitize(event)
	if err == nil {
		err = a.storage.WithDatabase(ctx, func(db *sql.DB) error {
			if err := a.flushPending(ctx, db); err != nil {
				return err
			}
			return a.persist(ctx, db, event)
		})
	}
	if err != nil {
		a.recordFailure(err)
		if activityWriteRecoverable(err) {
			a.retainPending(event)
			if a.storage.StartupFailure() == nil {
				if a.retryTimer == nil {
					a.retryAttempt = 0
				}
				a.scheduleRetry()
			}
		}
	}
	return err
}

func (a *Log) retainPending(event Event) {
	for i, existing := range a.pending {
		if existing.ID != event.ID {
			continue
		}
		if existing.OperationID != event.OperationID || existing.Category != event.Category {
			a.recordFailure(ErrConflict)
			return
		}
		if existing.Status == "started" && event.Status != "started" {
			event.OccurredAt = existing.OccurredAt
			a.pending[i] = event
		} else if event.Status == "started" && existing.Status != "started" {
			return
		} else {
			existing.OccurredAt = time.Time{}
			event.OccurredAt = time.Time{}
			if !reflect.DeepEqual(existing, event) {
				a.recordFailure(ErrConflict)
			}
		}
		return
	}
	if len(a.pending) >= hostActivityPendingLimit {
		a.dropped++
		return
	}
	a.pending = append(a.pending, event)
}

// Repair interrupted writes before the server starts serving requests.
func (a *Log) StorageReady(ctx context.Context) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	err := a.repairStorage(ctx, a.storage)
	if err != nil {
		a.recordFailure(err)
		if activityWriteRecoverable(err) && a.storage.StartupFailure() == nil {
			a.retryAttempt = 0
			a.scheduleRetry()
		}
	}
	return err
}

// Call with the activity lock held.
func (a *Log) repairStorage(ctx context.Context, storage *storage.Store) error {
	return storage.WithDatabase(ctx, func(db *sql.DB) error {
		if err := a.reconcile(ctx, db); err != nil {
			return err
		}
		return a.flushPending(ctx, db)
	})
}

// AdoptStorage repairs a reopened store, then publishes it into current. The
// publish happens under the activity lock, so events queued during startup
// are flushed before the next producer can write.
func (a *Log) AdoptStorage(ctx context.Context, current, opened *storage.Store) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if err := a.repairStorage(ctx, opened); err != nil {
		a.recordFailure(err)
		opened.SetStartupError(storage.ErrUnavailable)
	}
	current.PublishStartup(opened)
}

// Flush earlier evidence before any new outcome so its original order survives.
func (a *Log) flushPending(ctx context.Context, db *sql.DB) error {
	for len(a.pending) > 0 {
		if err := a.persist(ctx, db, a.pending[0]); err != nil {
			if activityWriteRecoverable(err) {
				return err
			}
			// One conflicting receipt must not strand unrelated owner evidence.
			a.recordFailure(err)
		}
		a.pending[0] = Event{}
		a.pending = a.pending[1:]
	}
	a.retryAttempt = 0
	return nil
}

func Sanitize(event Event) (Event, error) {
	if !activityCode.MatchString(event.ID) || !activityCode.MatchString(event.OperationID) || !activityCode.MatchString(event.EventType) {
		return event, errActivityInvalid
	}
	switch event.Category {
	case "terminal", "git", "ssh", "remote_helper", "file_tree", "system":
	default:
		return event, errActivityInvalid
	}
	switch event.Severity {
	case "debug", "info", "success", "warning", "error", "fatal":
	default:
		return event, errActivityInvalid
	}
	switch event.Status {
	case "started", "succeeded", "failed", "blocked", "recovered":
	default:
		return event, errActivityInvalid
	}
	if event.DiagnosticCode != "" && !activityCode.MatchString(event.DiagnosticCode) {
		return event, errActivityInvalid
	}
	if event.DurationMS != nil && *event.DurationMS < 0 {
		return event, errActivityInvalid
	}
	if event.OccurredAt.IsZero() {
		event.OccurredAt = time.Now()
	}
	paneID := event.Context.PaneID
	event.Context = safeHostActivityContext(event.Context)
	if event.EventType == TerminalNotificationEvent {
		if paneID == nil || !hostapi.ValidTerminalID(*paneID) {
			return event, errActivityInvalid
		}
		// Terminal IDs are opaque; apply display sanitization only to display fields.
		event.Context.PaneID, event.Context.ScopeID = paneID, paneID
		event.Summary = activityDisplayText(event.Summary)
		event.Message = BoundedDisplayText(event.Message, 2048)
	} else {
		event.Summary, event.Message = "", ""
	}
	event.Metadata = safeHostActivityMetadata(event.Metadata)
	event.Metadata["operation_id"] = event.OperationID
	return event, nil
}

// Diagnostic strings are codes or opaque causal IDs. Only the explicit display
// keys accept bounded names; commands, output, bodies and environment are dropped.
func safeHostActivityMetadata(input map[string]any) map[string]any {
	output := map[string]any{}
	for key, value := range input {
		switch key {
		case "display_name", "source_name", "destination_name":
			if text, ok := value.(string); ok {
				if text = activityDisplayText(text); text != "" {
					output[key] = text
				}
			}
		case "git_method", "git_code", "github_failure", "github_outcome":
			if text, ok := value.(string); ok && text != "" {
				output[key] = safeGitActivityValue(key, text)
			}
		case "operation_id", "resource_id", "generation", "result", "reason", "code", "operation", "transport", "outcome":
			if text, ok := value.(string); ok && activityCode.MatchString(text) {
				output[key] = text
			}
		case "tmux_pane_id":
			if text, ok := value.(string); ok && activityTmuxPaneID.MatchString(text) {
				output[key] = text
			}
		case "exit_code", "signal", "bytes", "byte_count", "file_count", "count", "limit", "duration_ms", "http_status":
			switch number := value.(type) {
			case int:
				output[key] = number
			case int64:
				output[key] = number
			case float64:
				if number >= -1e15 && number <= 1e15 {
					output[key] = number
				}
			}
		case "did_start", "dispatched", "cancelled", "timed_out", "uncertain", "active":
			if flag, ok := value.(bool); ok {
				output[key] = flag
			}
		}
	}
	return output
}

// Helper-supplied codes are diagnostic enums, never arbitrary error text.
func safeGitActivityValue(key, value string) string {
	switch key {
	case "git_method":
		switch value {
		case "git.discover", "git.run", "git.read", "git.stat", "git.markerStat", "git.conflictRead", "git.replace", "git.conflictStage", "github.begin", "github.end", "github.inspect", "github.http", "github.avatar":
			return value
		}
	case "git_code":
		switch value {
		case "invalid_repository", "invalid_request", "invalid_path", "missing_git", "not_repository", "too_large", "internal_error", "start_failed", "output_failed", "input_failed", "unavailable", "interrupted", "stale_context", "missing", "changed", "read_failed", "conflict_unavailable", "conflict_uncertain", "unsupported", "stale":
			return value
		}
		if suffix, ok := strings.CutPrefix(value, "github_"); ok && suffix != "" && safeGitActivityValue("github_failure", suffix) == suffix {
			return value
		}
	case "github_failure":
		switch value {
		case "invalidRequest", "environmentUnavailable", "credentialExecutableMissing", "authenticationRequired", "unsupportedNetworkConfiguration", "cancelled", "timeout", "responseTooLarge", "transport", "redirectRefused":
			return value
		}
	case "github_outcome":
		switch value {
		case "notDispatched", "responseReceived", "uncertain":
			return value
		}
	}
	return "other"
}

func (a *Log) metadata(event Event) map[string]any {
	metadata := safeHostActivityMetadata(event.Metadata)
	metadata["operation_id"] = event.OperationID
	metadata["producer_kind"] = "server"
	metadata["producer_instance"] = a.identity.Epoch
	metadata["owning_server"] = a.identity.ServerID
	metadata["epoch"] = a.identity.Epoch
	return metadata
}

func (a *Log) persist(ctx context.Context, db *sql.DB, event Event) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if event.EventType == "terminal.lost" && event.Context.CWD == nil {
		// Recover display context at persistence time: startup loss can be queued
		// before the database is rebound. Never borrow another producer's row.
		var previous Context
		lookupErr := tx.QueryRowContext(ctx, `SELECT cwd,host_alias,pane_title FROM activity_events WHERE category='terminal' AND event_type IN ('terminal.created','terminal.exited','terminal.lost') AND CASE WHEN json_valid(metadata) THEN json_extract(metadata,'$.resource_id') END=? AND CASE WHEN json_valid(metadata) THEN json_extract(metadata,'$.producer_kind') END='server' AND CASE WHEN json_valid(metadata) THEN json_extract(metadata,'$.owning_server') END=? ORDER BY occurred_at DESC,id DESC LIMIT 1`, event.Metadata["resource_id"], a.identity.ServerID).Scan(&previous.CWD, &previous.HostAlias, &previous.PaneTitle)
		if lookupErr != nil && !errors.Is(lookupErr, sql.ErrNoRows) {
			return lookupErr
		}
		if lookupErr == nil {
			previous = safeHostActivityContext(previous)
			event.Context.CWD, event.Context.HostAlias = previous.CWD, previous.HostAlias
			if previous.PaneTitle != nil {
				event.Context.PaneTitle = previous.PaneTitle
			}
		}
	}
	existing, err := scanHostActivity(tx.QueryRowContext(ctx, "SELECT "+hostActivityColumns+" FROM activity_events WHERE id=?", event.ID))
	metadata := a.metadata(event)
	raw, marshalErr := json.Marshal(metadata)
	if marshalErr != nil {
		return marshalErr
	}
	summary := hostActivitySummary(event)
	message := Text(event.Message)
	if err == nil {
		m := existing.Metadata
		if m["producer_kind"] != "server" || m["owning_server"] != a.identity.ServerID || m["epoch"] != a.identity.Epoch || m["producer_instance"] != a.identity.Epoch || m["operation_id"] != event.OperationID || existing.Category != event.Category {
			return ErrConflict
		}
		if existing.Status != "started" || event.Status == "started" {
			// A lost start reply can be retried after completion without changing it.
			if event.Status == "started" && existing.Status != "started" {
				return nil
			}
			encoded, _ := json.Marshal(existing.Metadata)
			code := ""
			if existing.DiagnosticCode != nil {
				code = *existing.DiagnosticCode
			}
			if event.EventType == TerminalNotificationEvent && (existing.Summary != summary || !reflect.DeepEqual(existing.Message, message)) {
				return ErrConflict
			}
			if existing.EventType == event.EventType && existing.Severity == event.Severity && existing.Status == event.Status && code == event.DiagnosticCode && string(encoded) == string(raw) && reflect.DeepEqual(existing.DurationMS, event.DurationMS) && reflect.DeepEqual(existing.Context, event.Context) {
				return nil
			}
			return ErrConflict
		}
		_, err = tx.ExecContext(ctx, `UPDATE activity_events SET event_type=?,severity=?,status=?,summary=?,message=?,diagnostic_code=?,duration_ms=?,metadata=?,pane_id=?,pane_index_at_creation=?,pane_kind=?,pane_title=?,cwd=?,repo_path=?,host_alias=?,remote_context=?,scope_type=?,scope_id=? WHERE id=?`, event.EventType, event.Severity, event.Status, summary, message, activityNullable(event.DiagnosticCode), event.DurationMS, string(raw), event.Context.PaneID, event.Context.PaneIndexAtCreation, event.Context.PaneKind, event.Context.PaneTitle, event.Context.CWD, event.Context.RepoPath, event.Context.HostAlias, event.Context.RemoteContext, event.Context.ScopeType, event.Context.ScopeID, event.ID)
	} else if errors.Is(err, sql.ErrNoRows) {
		attention := "none"
		if event.EventType == TerminalNotificationEvent {
			attention = "unread"
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO activity_events(id,occurred_at,category,event_type,severity,status,summary,message,diagnostic_code,duration_ms,attention_state,metadata,pane_id,pane_index_at_creation,pane_kind,pane_title,cwd,repo_path,host_alias,remote_context,scope_type,scope_id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, event.ID, Timestamp(event.OccurredAt), event.Category, event.EventType, event.Severity, event.Status, summary, message, activityNullable(event.DiagnosticCode), event.DurationMS, attention, string(raw), event.Context.PaneID, event.Context.PaneIndexAtCreation, event.Context.PaneKind, event.Context.PaneTitle, event.Context.CWD, event.Context.RepoPath, event.Context.HostAlias, event.Context.RemoteContext, event.Context.ScopeType, event.Context.ScopeID)
		if err == nil {
			err = a.prune.afterInsert(ctx, tx, a.PruneEvery)
		}
	}
	if err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	if event.EventType == TerminalNotificationEvent && a.NotificationCommitted != nil {
		a.NotificationCommitted()
	}
	return nil
}

func activityNullable(value string) any {
	if value == "" {
		return nil
	}
	return value
}

const (
	pruneEveryInserts = 100
	pruneInterval     = time.Minute
)

// pruner runs pruneHostActivity on the first insert after startup, then once per
// pruneEveryInserts inserts or pruneInterval, so the table may briefly exceed
// its bounds instead of paying two deletes on every append.
type pruner struct {
	mu      sync.Mutex
	inserts int
	last    time.Time
}

func (p *pruner) afterInsert(ctx context.Context, tx *sql.Tx, every int) error {
	if every == 0 {
		every = pruneEveryInserts
	}
	now := time.Now()
	p.mu.Lock()
	p.inserts++
	due := p.last.IsZero() || p.inserts >= every || now.Sub(p.last) >= pruneInterval
	if due {
		p.inserts, p.last = 0, now
	}
	p.mu.Unlock()
	if !due {
		return nil
	}
	return pruneHostActivity(ctx, tx, now)
}

func pruneHostActivity(ctx context.Context, tx *sql.Tx, now time.Time) error {
	if _, err := tx.ExecContext(ctx, `DELETE FROM activity_events WHERE occurred_at < ?`, Timestamp(now.Add(-30*24*time.Hour))); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, `DELETE FROM activity_events WHERE id IN (SELECT id FROM activity_events ORDER BY occurred_at DESC,id DESC LIMIT -1 OFFSET 10000)`)
	return err
}

func (a *Log) reconcile(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, `SELECT `+hostActivityColumns+` FROM activity_events WHERE status='started' ORDER BY occurred_at DESC,id DESC LIMIT 10000`)
	if err != nil {
		return err
	}
	var records []Record
	for rows.Next() {
		record, err := scanHostActivity(rows)
		if err != nil {
			rows.Close()
			return err
		}
		records = append(records, record)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, record := range records {
		m := record.Metadata
		epoch, ok := m["epoch"].(string)
		if m["producer_kind"] != "server" || m["owning_server"] != a.identity.ServerID || !ok || epoch == "" || m["producer_instance"] != epoch || epoch == a.identity.Epoch {
			continue
		}
		metadata := safeHostActivityMetadata(m)
		for _, key := range []string{"producer_kind", "producer_instance", "owning_server", "epoch"} {
			metadata[key] = m[key]
		}
		metadata["outcome"] = "interrupted_unknown"
		raw, err := json.Marshal(metadata)
		if err != nil {
			return err
		}
		if _, err = tx.ExecContext(ctx, `UPDATE activity_events SET status='blocked',severity='warning',summary=?,diagnostic_code='owner_interrupted',metadata=? WHERE id=? AND status='started'`, hostActivitySummary(Event{Category: record.Category, EventType: record.EventType, Status: "blocked", DiagnosticCode: "owner_interrupted", Context: safeHostActivityContext(record.Context), Metadata: metadata}), string(raw), record.ID); err != nil {
			return err
		}
	}
	return tx.Commit()
}
