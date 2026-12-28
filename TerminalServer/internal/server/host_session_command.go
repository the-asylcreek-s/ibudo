package server

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"maps"
	"slices"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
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
// upserts, deletes and reveal, means nothing changed: the runner commits nothing
// and records no batch, but still returns created and stores the receipt.
type sessionEffect struct {
	upserts sessionSnapshot
	deletes []sessionRowKey
	created map[string]string
	// removedPanes are the pane rows the write deleted. After the commit the
	// runner retires their SSH bindings and closes their terminals, as replace
	// does. Only for a write with readsTerminals, which holds owner.mu.
	removedPanes []sessionPaneTab
	// program runs in the terminal of the pane in created. Only for a write with
	// readsTerminals.
	program *hostapi.Program
	// reveal makes a write with no rows record a batch anyway, as a tool open
	// that reuses a preview does. Only for a write the server starts itself.
	reveal *sessionReveal
	// afterCommit runs under sessionMu once the write is committed and before
	// its batch is recorded, so what it starts exists before any Mac sees the
	// rows. owner.mu is released by then, so it can take it itself.
	afterCommit func()
}

func (e *sessionEffect) writesNothing() bool {
	if e == nil {
		return true
	}
	u := e.upserts
	return e.reveal == nil && len(e.deletes)+len(u.Windows)+len(u.Workspaces)+len(u.WorkspaceTabs)+len(u.PaneTabs)+len(u.LayoutSnapshots) == 0
}

// sessionRefusal is an operation's own refusal; its value is the error code.
type sessionRefusal string

func (r sessionRefusal) Error() string { return string(r) }

type sessionCommandFunc func(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error)

// sessionPrepareFunc checks what the operation needs from outside the session
// (a file on disk, a remote host). It runs with no lock held and returns the
// arguments run receives in place of the client's.
type sessionPrepareFunc func(ctx context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error)

type sessionCommand struct {
	// prepare is optional. A prepared command is dispatched off the connection's
	// reader, so a slow check cannot hold up its other commands. run must
	// re-validate what could have changed while prepare ran.
	prepare sessionPrepareFunc
	// leavesOrder limits that dispatch to the arguments whose check can be slow;
	// the rest stay in order. Nil is all of them.
	leavesOrder func(arguments json.RawMessage) bool
	run         sessionCommandFunc
	// readsTerminals marks an operation that reads h.owner.terminalMetadata. The
	// runner then holds owner.mu from before the transaction begins, as replace
	// does, so the operation must not take it.
	readsTerminals bool
	// timeoutCode is what a prepare that outlives its budget answers. Empty is
	// sessionPrepareTimeoutCode.
	timeoutCode string
}

var sessionCommands = map[string]sessionCommand{
	"session.bootstrap": {run: sessionBootstrap},
	"pane.rename":       {run: paneRename},
	"pane.clear_title":  {run: paneClearTitle},
	"pane.create":       {prepare: paneCreatePrepare, leavesOrder: createNamesFolder, run: paneCreate, readsTerminals: true, timeoutCode: "cwd_unavailable"},
	"browser.set_url":   {run: browserSetURL},
	"link.open":         {prepare: linkOpenPrepare, run: linkOpen, readsTerminals: true},
	"diff.open":         {prepare: diffOpenPrepare, run: diffOpen, timeoutCode: "git_timeout"},
	"tab.rename":        {run: tabRename},
	"tab.clear_title":   {run: tabClearTitle},
	"tab.reorder":       {run: tabReorder},
	"workspace.rename":  {run: workspaceRename},
	"pane.close":        {run: paneClose, readsTerminals: true},
	"tab.close":         {run: tabClose, readsTerminals: true},
	// Not readsTerminals: its afterCommit takes owner.mu.
	"ssh.connect_profile": {run: sshConnectProfile},
	"ssh.reconnect":       {run: sshReconnect},

	"pane.move_to_slot":    {run: paneMoveToSlot},
	"pane.reorder_in_slot": {run: paneReorderInSlot},
	"pane.split_with_pane": {run: paneSplitWithPane},
	"layout.set_ratio":     {run: layoutSetRatio},

	"tab.create":       {prepare: tabCreatePrepare, leavesOrder: createNamesFolder, run: tabCreate, readsTerminals: true, timeoutCode: "cwd_unavailable"},
	"workspace.create": {run: workspaceCreate},
	"workspace.delete": {run: workspaceDelete, readsTerminals: true},

	"file_preview.set_metadata": {run: previewSetMetadata},
	"file_preview.set_location": {run: previewSetLocation},
	"diff.set_source":           {run: diffSetSource},
}

const (
	sessionReceiptLimit   = 1024
	sessionCommandIDLimit = 128
	// sessionPrepareTimeoutCode is what a prepare that outlives its budget
	// answers, unless its command names another.
	sessionPrepareTimeoutCode = "link_timeout"
)

// sessionPrepareTimeout bounds a prepare. A var so tests can shorten it.
var sessionPrepareTimeout = 10 * time.Second

// runsOffReader reports whether the session.command payload has a check that can
// be slow, so it must not hold up the connection's reader.
func runsOffReader(payload json.RawMessage) bool {
	var request struct {
		Operation string          `json:"operation"`
		Arguments json.RawMessage `json:"arguments"`
	}
	if json.Unmarshal(payload, &request) != nil {
		return false
	}
	command := sessionCommands[request.Operation]
	return command.prepare != nil && (command.leavesOrder == nil || command.leavesOrder(request.Arguments))
}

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

// answer is the reply for a command id that already has a receipt.
func (r *sessionReceipts) answer(id, fingerprint string) (reply sessionCommandReply, code string, known bool) {
	receipt, known := r.byID[id]
	if known && receipt.fingerprint != fingerprint {
		return reply, "command_id_reused", true
	}
	return receipt.reply, "", known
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
	return h.runDecodedSessionCommand(ctx, decodeSessionRequest[sessionCommandRequest](bytes.NewReader(payload)))
}

func (h *hostServices) runDecodedSessionCommand(ctx context.Context, request *sessionCommandRequest) (reply sessionCommandReply, hostCursor uint64, code string) {
	var arguments bytes.Buffer
	if request == nil || request.CommandID == "" || len(request.CommandID) > sessionCommandIDLimit ||
		json.Compact(&arguments, request.Arguments) != nil {
		return reply, h.currentRevision(), "invalid_request"
	}
	command, ok := sessionCommands[request.Operation]
	if !ok {
		return reply, h.currentRevision(), "unsupported_operation"
	}
	// The fingerprint is of the client's arguments, never the prepared ones.
	fingerprint := request.Operation + "\x00" + arguments.String()
	runArguments := request.Arguments

	if command.prepare != nil {
		// A retry returns its receipt without checking again. It returns here, so
		// run only ever receives what prepare produced.
		h.sessionMu.Lock()
		receipt, code, known := h.sessionReceipts.answer(request.CommandID, fingerprint)
		h.sessionMu.Unlock()
		if known {
			return receipt, h.currentRevision(), code
		}
		var err error
		timeoutCode := cmp.Or(command.timeoutCode, sessionPrepareTimeoutCode)
		if runArguments, err = runPrepare(ctx, h, command.prepare, request.Arguments, timeoutCode); err != nil {
			return reply, h.currentRevision(), sessionCommandFailureCode(err)
		}
	}

	release := func() {}
	h.sessionMu.Lock()
	defer func() {
		h.sessionMu.Unlock()
		release()
	}()
	if receipt, code, known := h.sessionReceipts.answer(request.CommandID, fingerprint); known {
		return receipt, h.currentRevision(), code
	}
	effect, sequence, hostCursor, release, err := h.commitSession(ctx, command.readsTerminals,
		func(tx *sql.Tx, now time.Time) (*sessionEffect, error) {
			return command.run(ctx, h, tx, runArguments, now)
		})
	if err != nil {
		return reply, hostCursor, sessionCommandFailureCode(err)
	}
	reply.CommandID, reply.Sequence = request.CommandID, sequence
	if effect != nil {
		reply.Created = effect.created
	}
	h.sessionReceipts.store(request.CommandID, sessionReceipt{fingerprint, reply})
	return reply, hostCursor, ""
}

// commitSession runs one write in one transaction and records its batch. It
// returns the batch's sequence (the current counter when nothing changed) and
// the host cursor after it. Requires sessionMu. readsTerminals as for
// sessionCommand. The caller runs release after unlocking sessionMu: closing a
// removed SSH pane can wait seconds on a remote cleanup. It is never nil.
func (h *hostServices) commitSession(ctx context.Context, readsTerminals bool,
	run func(tx *sql.Tx, now time.Time) (*sessionEffect, error)) (effect *sessionEffect, sequence, hostCursor uint64, release func(), err error) {
	release = func() {}
	if err = h.reconcilePendingSSHLedger(ctx); err != nil {
		return nil, 0, h.currentRevision(), release, err
	}
	var token string
	var remainingTabs []sessionWorkspaceTab
	var closed []*terminal
	var removedSSH []managedTerminalReference
	err = h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		generation := h.storage.Generation()
		if readsTerminals && h.owner != nil {
			// Terminal creation can write activity to this database, so take the
			// creation lock before SQLite's write lock.
			h.owner.mu.Lock()
			defer h.owner.mu.Unlock()
		}
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if effect, err = run(tx, time.Now()); err != nil || effect.writesNothing() {
			return err
		}
		stored, err := h.sessionRowsAfter(ctx, tx, generation, effect)
		if err != nil {
			return err
		}
		if token, err = h.sessionRevision(generation, stored, h.sessionCounter+1); err != nil {
			return err
		}
		if err = tx.Commit(); err != nil {
			return err
		}
		h.sessionCache = &sessionCache{generation, stored}
		remainingTabs = stored.WorkspaceTabs
		if readsTerminals && h.owner != nil {
			// Under owner.mu, retire the removed SSH bindings and fence local terminals.
			removedSSH = h.owner.retireRemovedSSHBindingsLocked(effect.removedPanes)
			// Before the batch that shows the pane, so no Mac can attach to it first.
			if effect.program != nil {
				h.owner.addPendingProgramLocked(effect.created["paneID"], *effect.program)
			}
			for _, pane := range effect.removedPanes {
				delete(h.owner.pendingPrograms, pane.ID)
				if pane.Kind != "terminal" {
					continue
				}
				if t := h.owner.close(pane.ID); t != nil {
					closed = append(closed, t)
				}
			}
		}
		return nil
	})
	if err != nil {
		return nil, 0, h.currentRevision(), release, err
	}
	if effect.writesNothing() {
		return effect, h.sessionCounter, h.currentRevision(), release, nil
	}
	if len(removedSSH)+len(closed) > 0 {
		release = func() { h.releaseRemovedTerminals(removedSSH, closed) }
	}
	if effect.afterCommit != nil {
		effect.afterCommit()
	}
	if slices.ContainsFunc(effect.deletes, func(key sessionRowKey) bool { return key.Table == sessionTableWorkspaceTabs }) {
		h.pruneComposerTabs(remainingTabs)
	}
	batch, hostCursor := h.recordSessionBatch(token, effect.upserts, effect.deletes, effect.reveal)
	return effect, batch.Sequence, hostCursor, release, nil
}

// sessionRowsAfter returns every session row as the transaction leaves them.
// Requires sessionMu. With a cache for this generation it applies the effect to
// the cached rows instead of reading five tables.
func (h *hostServices) sessionRowsAfter(ctx context.Context, tx *sql.Tx, generation string, effect *sessionEffect) (sessionSnapshot, error) {
	cache := h.sessionCache
	if cache == nil || cache.generation != generation {
		return readSessionSnapshot(ctx, tx)
	}
	stored := cache.snapshot.withEffect(effect.upserts, effect.deletes)
	if check := sessionCacheCheckForTesting; check != nil {
		fresh, err := readSessionSnapshot(ctx, tx)
		if err != nil {
			return stored, err
		}
		check(stored, fresh)
	}
	return stored, nil
}

// writeSession is a write the server starts itself. It takes sessionMu and has
// no commandId and no receipt: a second attempt finds its row gone and does
// nothing. The code is empty on success.
func (h *hostServices) writeSession(ctx context.Context, readsTerminals bool,
	run func(tx *sql.Tx, now time.Time) (*sessionEffect, error)) (*sessionEffect, string) {
	release := func() {}
	h.sessionMu.Lock()
	// Deferred so a panic the caller recovers from still frees the lock.
	defer func() {
		h.sessionMu.Unlock()
		release()
	}()
	effect, _, _, release, err := h.commitSession(ctx, readsTerminals, run)
	if err != nil {
		return nil, sessionCommandFailureCode(err)
	}
	return effect, ""
}

// runPrepare runs prepare under the prepare budget. It stops waiting at the
// deadline even if prepare ignores its context, as a stat on a hung mount does.
func runPrepare(ctx context.Context, h *hostServices, prepare sessionPrepareFunc, arguments json.RawMessage, timeoutCode string) (json.RawMessage, error) {
	ctx, cancel := context.WithTimeout(ctx, sessionPrepareTimeout)
	defer cancel()
	type outcome struct {
		arguments json.RawMessage
		err       error
	}
	done := make(chan outcome, 1)
	go func() {
		defer func() {
			if p := recover(); p != nil {
				logHandlerPanic("session command prepare", p)
				done <- outcome{nil, sessionRefusal("internal_error")}
			}
		}()
		prepared, err := prepare(ctx, h, arguments)
		done <- outcome{prepared, err}
	}()
	select {
	case o := <-done:
		// An answer that came after the budget is spent is no answer: a check
		// that could not be answered in time may have let the open go on.
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return nil, sessionRefusal(timeoutCode)
		}
		return o.arguments, o.err
	case <-ctx.Done():
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return nil, sessionRefusal(timeoutCode)
		}
		return nil, ctx.Err()
	}
}

func sessionCommandFailureCode(err error) string {
	var refusal sessionRefusal
	if errors.As(err, &refusal) {
		return string(refusal)
	}
	if code := storage.FailureCode(err); code != "" {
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
	return writePanePayload(ctx, tx, pane, payload, now)
}

func writePanePayload(ctx context.Context, tx *sql.Tx, pane sessionPaneTab, payload string, now time.Time) (*sessionEffect, error) {
	if payload == pane.Payload {
		return nil, nil
	}
	pane.Payload, pane.UpdatedAt = payload, activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
		pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
		return nil, err
	}
	return &sessionEffect{upserts: sessionSnapshot{PaneTabs: []sessionPaneTab{pane}}}, nil
}

var errPanePayloadNotObject = errors.New("pane payload is not a JSON object")

func setTitleOverride(payload string, title *string) (string, error) {
	return setPayloadField(payload, "titleOverride", title)
}

// setPayloadField edits one top-level string key and keeps every other value's
// bytes. A nil value removes the key. Go sorts keys by bytes, as Swift's
// sorted-keys encoders do for camelCase keys.
func setPayloadField(payload, key string, value *string) (string, error) {
	var raw json.RawMessage
	if value != nil {
		encoded, err := encodeJSON(*value)
		if err != nil {
			return "", err
		}
		raw = encoded
	}
	return setRawPayloadField(payload, key, raw)
}

func setRawPayloadField(payload, key string, raw json.RawMessage) (string, error) {
	var fields map[string]json.RawMessage
	if json.Unmarshal([]byte(payload), &fields) != nil || fields == nil {
		return "", errPanePayloadNotObject
	}
	if raw == nil {
		delete(fields, key)
	} else {
		fields[key] = raw
	}
	return encodePayloadFields(fields), nil
}

// Encode the keys and separators without re-encoding the values of untouched fields.
func encodePayloadFields(fields map[string]json.RawMessage) string {
	var payload strings.Builder
	payload.WriteByte('{')
	for i, key := range slices.Sorted(maps.Keys(fields)) {
		if i > 0 {
			payload.WriteByte(',')
		}
		encodedKey, _ := encodeJSON(key) // Encoding a string cannot fail.
		payload.Write(encodedKey)
		payload.WriteByte(':')
		payload.Write(fields[key])
	}
	payload.WriteByte('}')
	return payload.String()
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
