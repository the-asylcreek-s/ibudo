package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"time"
)

// A session command is one intent from a client: the server decides under
// sessionMu, writes only the rows the operation names, and records one batch.
// The commandId is an idempotency key backed by an in-memory receipt table.

type sessionCommandRequest struct {
	CommandID string          `json:"commandId"`
	Operation string          `json:"operation"`
	Arguments json.RawMessage `json:"arguments"`
}

type sessionCommandReply struct {
	CommandID string            `json:"commandId"`
	Sequence  uint64            `json:"sequence"`
	Created   map[string]string `json:"created,omitempty"`
}

// sessionEffect is what an operation changed. A nil effect, or one without
// upserts and deletes, means no row changed: the runner commits nothing and
// records no batch, but still returns created and stores the receipt.
type sessionEffect struct {
	upserts sessionSnapshot
	deletes []sessionRowKey
	created map[string]string
}

func (e *sessionEffect) writesNothing() bool {
	if e == nil {
		return true
	}
	u := e.upserts
	return len(e.deletes)+len(u.Windows)+len(u.Workspaces)+len(u.WorkspaceTabs)+len(u.PaneTabs)+len(u.LayoutSnapshots) == 0
}

// sessionRefusal is an operation's own refusal; its value is the error code.
type sessionRefusal string

func (r sessionRefusal) Error() string { return string(r) }

type sessionCommandFunc func(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error)

type sessionCommand struct {
	run sessionCommandFunc
	// readsTerminals marks an operation that reads h.owner.terminalMetadata. The
	// runner then holds owner.mu from before the transaction begins, as replace
	// does, so the operation must not take it.
	readsTerminals bool
}

var sessionCommands = map[string]sessionCommand{
	"pane.rename":      {run: paneRename},
	"pane.clear_title": {run: paneClearTitle},
	"pane.create":      {run: paneCreate, readsTerminals: true},
}

const (
	sessionReceiptLimit   = 1024
	sessionCommandIDLimit = 128
)

type sessionReceipt struct {
	fingerprint string
	reply       sessionCommandReply
}

// sessionReceipts remembers successful commands, oldest evicted first. Guarded
// by sessionMu. Receipts die with the process, and a client that retries after
// a restart is refused earlier by the identity check.
type sessionReceipts struct {
	byID  map[string]sessionReceipt
	order []string
}

func (r *sessionReceipts) store(id string, receipt sessionReceipt) {
	if r.byID == nil {
		r.byID = make(map[string]sessionReceipt)
	}
	r.byID[id] = receipt
	r.order = append(r.order, id)
	if len(r.order) > sessionReceiptLimit {
		delete(r.byID, r.order[0])
		r.order = r.order[1:]
	}
}

// runSessionCommand returns the reply, the host cursor after the command and an
// error code. It records its batch before it returns and never waits on
// subscribers.
func (h *hostServices) runSessionCommand(ctx context.Context, payload json.RawMessage) (reply sessionCommandReply, hostCursor uint64, code string) {
	request := decodeSessionRequest[sessionCommandRequest](bytes.NewReader(payload))
	var arguments bytes.Buffer
	if request == nil || request.CommandID == "" || len(request.CommandID) > sessionCommandIDLimit ||
		json.Compact(&arguments, request.Arguments) != nil {
		return reply, h.currentRevision(), "invalid_request"
	}
	command, ok := sessionCommands[request.Operation]
	if !ok {
		return reply, h.currentRevision(), "unsupported_operation"
	}
	fingerprint := request.Operation + "\x00" + arguments.String()

	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	if receipt, ok := h.sessionReceipts.byID[request.CommandID]; ok {
		if receipt.fingerprint != fingerprint {
			return reply, h.currentRevision(), "command_id_reused"
		}
		return receipt.reply, h.currentRevision(), ""
	}
	if err := h.reconcilePendingSSHLedger(ctx); err != nil {
		return reply, h.currentRevision(), sessionCommandFailureCode(err)
	}
	var effect *sessionEffect
	var token string
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		generation := h.storage.generation
		if command.readsTerminals && h.owner != nil {
			// Terminal creation can write activity to this database, so take the
			// creation lock before SQLite's write lock, as replace does.
			h.owner.mu.Lock()
			defer h.owner.mu.Unlock()
		}
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if effect, err = command.run(ctx, h, tx, request.Arguments, time.Now()); err != nil || effect.writesNothing() {
			return err
		}
		stored, err := readSessionSnapshot(ctx, tx)
		if err != nil {
			return err
		}
		if token, err = h.sessionRevision(generation, stored, h.sessionCounter+1); err != nil {
			return err
		}
		return tx.Commit()
	})
	if err != nil {
		return reply, h.currentRevision(), sessionCommandFailureCode(err)
	}
	reply.CommandID = request.CommandID
	if effect.writesNothing() {
		reply.Sequence, hostCursor = h.sessionCounter, h.currentRevision()
		if effect != nil {
			reply.Created = effect.created
		}
	} else {
		var batch sessionBatch
		batch, hostCursor = h.recordSessionBatch(token, effect.upserts, effect.deletes)
		reply.Sequence, reply.Created = batch.Sequence, effect.created
	}
	h.sessionReceipts.store(request.CommandID, sessionReceipt{fingerprint, reply})
	return reply, hostCursor, ""
}

func sessionCommandFailureCode(err error) string {
	var refusal sessionRefusal
	if errors.As(err, &refusal) {
		return string(refusal)
	}
	if code := storageFailureCode(err); code != "" {
		return code
	}
	return "storage_unavailable"
}

type paneRenameArguments struct {
	PaneID string `json:"paneID"`
	Title  string `json:"title"`
}

type paneClearTitleArguments struct {
	PaneID string `json:"paneID"`
}

func paneRename(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneRenameArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	pane, err := readSessionPane(ctx, tx, args.PaneID)
	if err != nil {
		return nil, err
	}
	title := strings.TrimSpace(args.Title)
	if title == "" {
		return nil, sessionRefusal("invalid_pane_title")
	}
	return writePaneTitle(ctx, tx, pane, &title, now)
}

func paneClearTitle(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneClearTitleArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	pane, err := readSessionPane(ctx, tx, args.PaneID)
	if err != nil {
		return nil, err
	}
	return writePaneTitle(ctx, tx, pane, nil, now)
}

func readSessionPane(ctx context.Context, tx *sql.Tx, id string) (sessionPaneTab, error) {
	var pane sessionPaneTab
	err := tx.QueryRowContext(ctx,
		"SELECT id, workspace_tab_id, position, kind, payload, updated_at FROM session_pane_tabs WHERE id = ?", id).
		Scan(&pane.ID, &pane.WorkspaceTabID, &pane.Position, &pane.Kind, &pane.Payload, &pane.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return pane, sessionRefusal("pane_not_found")
	}
	return pane, err
}

// writePaneTitle sets the pane's title override, or removes it for a nil title.
// It writes only that pane row, and nothing when the payload would not change.
func writePaneTitle(ctx context.Context, tx *sql.Tx, pane sessionPaneTab, title *string, now time.Time) (*sessionEffect, error) {
	payload, err := setTitleOverride(pane.Payload, title)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if payload == pane.Payload {
		return nil, nil
	}
	pane.Payload, pane.UpdatedAt = payload, activityTimestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
		pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
		return nil, err
	}
	return &sessionEffect{upserts: sessionSnapshot{PaneTabs: []sessionPaneTab{pane}}}, nil
}

var errPanePayloadNotObject = errors.New("pane payload is not a JSON object")

// setTitleOverride edits the top-level titleOverride key and keeps every other
// value's bytes. Go sorts keys by bytes, as Swift's sorted-keys encoders do for
// the pane payload's camelCase keys.
func setTitleOverride(payload string, title *string) (string, error) {
	var fields map[string]json.RawMessage
	if json.Unmarshal([]byte(payload), &fields) != nil || fields == nil {
		return "", errPanePayloadNotObject
	}
	if title == nil {
		delete(fields, "titleOverride")
	} else {
		encoded, err := encodeJSON(*title)
		if err != nil {
			return "", err
		}
		fields["titleOverride"] = encoded
	}
	encoded, err := encodeJSON(fields)
	return string(encoded), err
}

// encodeJSON leaves <, > and & as they are, as Swift does.
func encodeJSON(v any) ([]byte, error) {
	var out bytes.Buffer
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(out.Bytes(), []byte("\n")), nil
}
