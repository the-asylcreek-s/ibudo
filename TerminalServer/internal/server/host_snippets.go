package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"time"

	"github.com/mattn/go-sqlite3"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

type hostSnippet struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	Body      string `json:"body"`
	CreatedAt string `json:"createdAt"`
	UpdatedAt string `json:"updatedAt"`
}
type snippetRequest struct {
	ID    string `json:"id"`
	Title string `json:"title"`
	Body  string `json:"body"`
}
type snippetReply struct {
	Snippet *hostSnippet `json:"snippet"`
	Deleted bool         `json:"deleted"`
}

// Foundation whitespacesAndNewlines includes NEXT LINE and excludes Go's extra
// ASCII control separators. Keep this set in sync with SnippetDraft.normalized.
func snippetWhitespace(r rune) bool {
	return r >= 0x9 && r <= 0xd || r == 0x20 || r == 0x85 || r == 0xa0 || r == 0x1680 || r >= 0x2000 && r <= 0x200a || r == 0x2028 || r == 0x2029 || r == 0x202f || r == 0x205f || r == 0x3000
}
func readHostSnippet(ctx context.Context, tx *sql.Tx, id string) (*hostSnippet, error) {
	var s hostSnippet
	err := tx.QueryRowContext(ctx, "SELECT id,title,body,created_at,updated_at FROM snippets WHERE id=?", id).Scan(&s.ID, &s.Title, &s.Body, &s.CreatedAt, &s.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if err = validateSnippetDates(s); err != nil {
		return nil, err
	}
	return &s, nil
}
func validateSnippetDates(s hostSnippet) error {
	for _, value := range []string{s.CreatedAt, s.UpdatedAt} {
		if _, err := time.Parse(time.RFC3339Nano, value); err != nil {
			return err
		}
	}
	return nil
}

// Holding the revision mutex across the SQLite snapshot and commit prevents a
// reply from claiming a cursor newer than its content. Other domains invalidate
// through the same mutex. Nothing invalidates on rollback or missing records.
func (h *hostServices) writeSnippetOperation(ctx context.Context, method string, input io.Reader, output io.Writer, operationIDs ...string) (revisionResult uint64, codeResult string) {
	var request snippetRequest
	decoder := json.NewDecoder(input)
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&request); err != nil {
		return 0, "invalid_request"
	}
	var extra any
	if decoder.Decode(&extra) != io.EOF {
		return 0, "invalid_request"
	}
	if method != "list" && method != "read" && method != "create" && method != "update" && method != "delete" {
		return 0, "unsupported_method"
	}
	committed := false
	missing := false
	if method == "create" || method == "update" || method == "delete" {
		defer func() {
			if !committed && codeResult == "" && !missing {
				return
			}
			operationID := ""
			if len(operationIDs) == 1 {
				operationID = operationIDs[0]
			}
			if operationID == "" {
				operationID = activity.OwnerEventID("snippet", h.identity.Epoch, time.Now().UTC().Format(time.RFC3339Nano))
			}
			status := "succeeded"
			if codeResult != "" || missing {
				status = "failed"
			}
			event := activity.OwnerEvent(activity.OwnerEventID("snippet", operationID), operationID, "system", "snippet."+method, status, map[string]any{"operation": method, "display_name": request.Title})
			event.DiagnosticCode = codeResult
			if missing {
				event.DiagnosticCode = "snippet_missing"
			}
			event.Context = activity.Context{ScopeType: activity.Text("action"), ScopeID: activity.Text(activity.OwnerEventID("snippet", request.ID))}
			h.recordOwnerEvent(event)
		}()
	}
	if method == "create" || method == "update" {
		request.Title = strings.TrimFunc(request.Title, snippetWhitespace)
		if request.ID == "" || request.Title == "" || strings.TrimFunc(request.Body, snippetWhitespace) == "" {
			return 0, "invalid_snippet"
		}
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	revision := h.revision
	if h.storage == nil {
		return revision, "storage_unavailable"
	}
	readOnly := method == "list" || method == "read"
	withDatabase := h.storage.WithDatabase
	if readOnly {
		withDatabase = h.storage.WithReadDatabase
	}
	err := withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: readOnly})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		encoder := json.NewEncoder(output)
		if method == "list" {
			rows, err := tx.QueryContext(ctx, "SELECT id,title,body,created_at,updated_at FROM snippets ORDER BY julianday(updated_at) DESC,title COLLATE NOCASE ASC,id ASC")
			if err != nil {
				return err
			}
			defer rows.Close()
			for rows.Next() {
				var s hostSnippet
				if err = rows.Scan(&s.ID, &s.Title, &s.Body, &s.CreatedAt, &s.UpdatedAt); err != nil {
					return err
				}
				if err = validateSnippetDates(s); err != nil {
					return err
				}
				if err = encoder.Encode(s); err != nil {
					return err
				}
			}
			if err = rows.Err(); err != nil {
				return err
			}
			if err = rows.Close(); err != nil {
				return err
			}
			return tx.Commit()
		}
		reply := snippetReply{}
		changed := false
		switch method {
		case "read":
			reply.Snippet, err = readHostSnippet(ctx, tx, request.ID)
		case "delete":
			readErr := tx.QueryRowContext(ctx, "SELECT title FROM snippets WHERE id=?", request.ID).Scan(&request.Title)
			if errors.Is(readErr, sql.ErrNoRows) {
				missing = true
			} else if readErr != nil {
				return readErr
			}
			var result sql.Result
			result, err = tx.ExecContext(ctx, "DELETE FROM snippets WHERE id=?", request.ID)
			if err == nil {
				var count int64
				count, err = result.RowsAffected()
				reply.Deleted = count > 0
				changed = reply.Deleted
			}
		case "create", "update":
			now := time.Now().UTC().Format("2006-01-02T15:04:05.000Z")
			s := &hostSnippet{request.ID, request.Title, request.Body, now, now}
			if method == "update" {
				var previous *hostSnippet
				previous, err = readHostSnippet(ctx, tx, request.ID)
				if err != nil {
					return err
				}
				if previous == nil {
					missing = true
					break
				}
				s.CreatedAt = previous.CreatedAt
				_, err = tx.ExecContext(ctx, "UPDATE snippets SET title=?,body=?,updated_at=? WHERE id=?", s.Title, s.Body, s.UpdatedAt, s.ID)
			} else {
				_, err = tx.ExecContext(ctx, "INSERT INTO snippets(id,title,body,created_at,updated_at) VALUES(?,?,?,?,?)", s.ID, s.Title, s.Body, s.CreatedAt, s.UpdatedAt)
			}
			reply.Snippet = s
			changed = err == nil
		}
		if err != nil {
			return err
		}
		// Serialize before committing: an unwritable spool must not create a mutation.
		if err = encoder.Encode(reply); err != nil {
			return err
		}
		if err = tx.Commit(); err != nil {
			return err
		}
		if changed {
			committed = true
			revision = h.invalidateLocked(hostapi.DomainSnippets)
		}
		return nil
	})
	if err == nil {
		return revision, ""
	}
	if code := storage.FailureCode(err); code != "" {
		return revision, code
	}
	if errors.Is(err, errSnippetReplyTooLarge) {
		return revision, "too_large"
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return revision, "cancelled"
	}
	var sqliteError sqlite3.Error
	if errors.As(err, &sqliteError) && sqliteError.ExtendedCode == sqlite3.ErrConstraintPrimaryKey {
		return revision, "duplicate_id"
	}
	return revision, "storage_unavailable"
}

var hostSnippetOperations = []string{"list", "read", "create", "update", "delete"}

func (h *hostServices) executeSnippetExchange(method string, payload json.RawMessage) (any, string, string) {
	return h.snippets.Execute(strings.TrimPrefix(method, "snippets.exchange."), payload, false, hostSnippetOperations,
		func(ctx context.Context, method string, input io.Reader, output io.Writer, id string) (uint64, string) {
			return h.writeSnippetOperation(ctx, method, input, output, id)
		})
}

// executeSnippet runs a snippet operation in one request. Its gating matches
// snippets.exchange.*, which requires neither the direct owner nor any other
// capability. The revision is the one the operation committed or read at.
func (h *hostServices) executeSnippet(ctx context.Context, method string, payload json.RawMessage) (result any, revision uint64, code, detail string) {
	if err := hostapi.Decode(payload, &snippetRequest{}); err != nil {
		return nil, 0, "invalid_request", hostapi.RequestErrorDetail(err)
	}
	output := snippetReplyBuffer{limit: hostapi.PayloadLimit - 64}
	revision, code = h.writeSnippetOperation(ctx, method, bytes.NewReader(payload), &output)
	if code != "" {
		return nil, revision, code, ""
	}
	if method != "list" {
		return json.RawMessage(bytes.TrimSpace(output.Bytes())), revision, "", ""
	}
	snippets := []json.RawMessage{}
	for line := range bytes.Lines(output.Bytes()) {
		snippets = append(snippets, json.RawMessage(bytes.TrimSpace(line)))
	}
	return struct {
		Snippets []json.RawMessage `json:"snippets"`
	}{snippets}, revision, "", ""
}

var errSnippetReplyTooLarge = errors.New("snippet reply exceeds the direct response limit")

// snippetReplyBuffer fails the write that would outgrow a direct response.
// writeSnippetOperation serializes before committing, so an oversized reply
// rolls the mutation back instead of reporting failure after it committed.
// JSON escaping can make a reply larger than its request.
type snippetReplyBuffer struct {
	bytes.Buffer
	limit int
}

func (b *snippetReplyBuffer) Write(p []byte) (int, error) {
	if b.Len()+len(p) > b.limit {
		return 0, errSnippetReplyTooLarge
	}
	return b.Buffer.Write(p)
}
