package trace

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

const hostTraceLimit = 4 * 1024 * 1024

// The server has its own sink; it never shares the GUI's trace file writer.
type Trace struct {
	mu       sync.Mutex
	path     string
	identity hostapi.Identity
	failures uint64
	file     *os.File
	fileInfo os.FileInfo
}

type Record struct {
	Time       string           `json:"time"`
	Owner      hostapi.Identity `json:"owner"`
	Name       string           `json:"name"`
	RequestID  string           `json:"requestID,omitempty"`
	Operation  string           `json:"operationID,omitempty"`
	EventID    string           `json:"eventID,omitempty"`
	Method     string           `json:"method,omitempty"`
	Code       string           `json:"code,omitempty"`
	Status     string           `json:"status"`
	DurationMS int64            `json:"durationMS,omitempty"`
	Metadata   map[string]any   `json:"metadata,omitempty"`
}

func (t *Trace) Append(record Record) {
	if t == nil {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	record.Time, record.Owner = time.Now().UTC().Format(time.RFC3339Nano), t.identity
	data, err := json.Marshal(record)
	if err != nil || len(data) > 16*1024 {
		t.failures++
		return
	}
	// One stat per record tells whether the open file is still the trace file and how full it is.
	info, statErr := os.Lstat(t.path)
	if statErr == nil {
		if !info.Mode().IsRegular() {
			t.failures++
			return
		}
		if info.Size()+int64(len(data)+1) > hostTraceLimit {
			t.closeFile()
			if err := os.Rename(t.path, t.path+".1"); err != nil {
				t.failures++
				return
			}
			statErr = os.ErrNotExist
		}
	}
	if t.file != nil && (statErr != nil || !os.SameFile(t.fileInfo, info)) {
		t.closeFile() // removed, replaced or rotated outside this process
	}
	if t.file == nil && !t.open() {
		t.failures++
		return
	}
	if _, err := t.file.Write(append(data, '\n')); err != nil {
		t.failures++
		t.closeFile()
	}
}

// open keeps the trace file open between records. Requires t.mu.
func (t *Trace) open() bool {
	file, err := os.OpenFile(t.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return false
	}
	info, err := file.Stat()
	if err == nil {
		err = file.Chmod(0600)
	}
	if err != nil {
		_ = file.Close()
		return false
	}
	t.file, t.fileInfo = file, info
	return true
}

func (t *Trace) closeFile() {
	if t.file != nil {
		_ = t.file.Close()
		t.file, t.fileInfo = nil, nil
	}
}

func New(dir string, identity hostapi.Identity) *Trace {
	return &Trace{path: filepath.Join(dir, "services.trace.ndjson"), identity: identity}
}

// Path is the trace file; it never changes after New.
func (t *Trace) Path() string { return t.path }

func (t *Trace) FailureCount() uint64 {
	if t == nil {
		return 0
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.failures
}

func (t *Trace) OwnerEvent(event activity.Event, recordingFailed bool) {
	event, err := activity.Sanitize(event)
	if err != nil {
		t.Append(Record{Name: "activity.record_failed", Status: "failed", Code: "invalid_event"})
		return
	}
	var duration int64
	if event.DurationMS != nil {
		duration = *event.DurationMS
	}
	for _, key := range []string{"display_name", "source_name", "destination_name"} {
		delete(event.Metadata, key)
	}
	t.Append(Record{Name: event.EventType, Operation: event.OperationID, EventID: event.ID,
		Status: event.Status, Code: event.DiagnosticCode, DurationMS: duration, Metadata: event.Metadata})
	if recordingFailed {
		t.Append(Record{Name: "activity.record_failed", Operation: event.OperationID,
			EventID: event.ID, Status: "failed", Code: "storage_unavailable"})
	}
}

func (t *Trace) ServiceFailure(request hostapi.Request, code string, elapsed time.Duration) {
	method, requestID := request.Method, request.ID
	// Method and error text can originate in an untrusted request or helper.
	// Unknown values are categorized, never copied into diagnostic output.
	switch method {
	case "server.info", "storage.status", "changes.wait", "files.list", "files.stat", "files.resolve", "files.read", "files.page", "files.watch", "files.index.open", "files.index.changes", "files.mkdir", "ports.scan",
		"git.command.start", "git.command.status", "git.command.input", "git.command.page", "git.command.cancel", "git.command.ack", "git.lease.acquire", "git.lease.renew", "git.lease.release", "git.watch",
		"ssh.connections.list", "ssh.connections.read", "ssh.connections.operation", "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit", "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
		"ssh.tools.read", "ssh.tools.action", "ssh.files.request", "tools.read", "tools.action", "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel", "ssh.upload.release",
		"ssh.files.index.open", "ssh.files.index.page", "ssh.files.index.refresh", "ssh.files.index.changes", "ssh.files.watch", "ssh.ports.scan",
		"ssh.git.capabilities", "ssh.git.command.start", "ssh.git.command.status", "ssh.git.command.input", "ssh.git.command.page", "ssh.git.command.cancel", "ssh.git.command.ack", "ssh.git.lease.acquire", "ssh.git.lease.renew", "ssh.git.lease.release", "ssh.git.watch",
		"snippets.list", "snippets.read", "snippets.create", "snippets.update", "snippets.delete",
		"snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release",
		"session.exchange.begin", "session.exchange.append", "session.exchange.submit", "session.exchange.status", "session.exchange.page", "session.exchange.release",
		"activity.history", "activity.get", "activity.health", "composer.list", "composer.add", "composer.remove", "composer.update":
	default:
		method = "other"
	}
	switch code {
	case "unavailable", "incompatible", "invalid_request", "stale_identity", "stale_cursor", "unsupported_method", "cancelled", "timeout", "too_large", "too_broad", "busy", "storage_schema_too_old", "storage_schema_too_new", "storage_invalid_ledger", "storage_filename_conflict", "storage_busy", "storage_unavailable", "local_owner_required", "missing_connection", "lease_lost", "invalid_repository", "operation_exists", "source_changed", "activity_conflict", "activity_invalid",
		"stale_tool_open_claim", "tab_not_found", "id_conflict", "stale_generation", "stale_session", "helper_unavailable", "not_found", "permission_denied", "not_directory", "is_directory", "file_changed", "invalid_path", "unsupported_encoding", "internal_error", "exists":
	default:
		code = "operation_failed"
	}
	// Cancelling these is normal operation. A scan under the home folder also
	// watches this file's directory tree: tracing its cancellation restarts it.
	if (method == "changes.wait" || method == "files.index.open" || method == "files.index.changes" || method == "ssh.files.index.open" || method == "ssh.files.index.refresh" || method == "ssh.files.index.changes" || method == "ssh.files.watch" || method == "ssh.git.watch") && code == "cancelled" {
		return
	}
	sum := sha256.Sum256([]byte(requestID))
	correlation := hex.EncodeToString(sum[:])
	if hostapi.ValidUUID(requestID) {
		correlation = requestID
	}
	record := Record{Name: "service.failed", Method: method, RequestID: correlation,
		Code: code, Status: "failed", DurationMS: max(0, elapsed.Milliseconds())}
	if method == "git.lease.acquire" {
		var lease struct {
			Purpose     string `json:"purpose"`
			OperationID string `json:"operationID"`
		}
		purpose := "unknown"
		if json.Unmarshal(request.Payload, &lease) == nil {
			switch lease.Purpose {
			case "github.workflow", "github.owner_refresh", "github.read", "git.queue.refresh", "git.queue.status",
				"git.queue.diff", "git.queue.stage", "git.queue.unstage", "git.queue.discard",
				"git.queue.resolve", "git.queue.commit", "git.queue.branch", "git.queue.history",
				"git.queue.stash", "git.queue.remote":
				purpose = lease.Purpose
			}
			if hostapi.ValidUUID(lease.OperationID) {
				record.Operation = lease.OperationID
			}
		}
		record.Metadata = map[string]any{"purpose": purpose}
	}
	t.Append(record)
}
