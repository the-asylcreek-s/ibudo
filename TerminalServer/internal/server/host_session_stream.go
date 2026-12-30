package server

import (
	"bufio"
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"maps"
	"net"
	"reflect"
	"slices"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

// A session stream is one long-lived connection: a snapshot (or a resume), then
// numbered row batches and terminal metadata. One writer goroutine owns every
// write and pulls from the session batch ring through its own cursor, so a slow
// subscriber costs the recorder nothing and falls back to a snapshot.

var (
	sessionStreamWriteTimeout = 5 * time.Second
	sessionStreamReplyQueue   = 16
)

var errSessionSnapshotTooLarge = errors.New("snapshot_too_large")

type sessionSubscribeRequest struct {
	AfterSequence *uint64 `json:"afterSequence"`
}

type sessionStreamSnapshot struct {
	Type             string                           `json:"type"`
	Cause            string                           `json:"cause"`
	Sequence         uint64                           `json:"sequence"`
	SessionRevision  string                           `json:"sessionRevision"`
	Lineage          sessionLineage                   `json:"lineage"`
	Snapshot         sessionSnapshot                  `json:"snapshot"`
	ResetTerminals   []string                         `json:"resetTerminals"`
	TerminalMetadata map[string]terminalMetadata      `json:"terminalMetadata,omitempty"`
	ProgramStatus    map[string][]programStatusRecord `json:"programStatus,omitempty"`
}

type sessionStreamBatch struct {
	Type string `json:"type"`
	sessionBatch
}

type sessionStreamMetadata struct {
	Type             string                           `json:"type"`
	TerminalMetadata map[string]terminalMetadata      `json:"terminalMetadata"`
	ProgramStatus    map[string][]programStatusRecord `json:"programStatus"`
}

type sessionStreamReply struct {
	Type    string           `json:"type"`
	Service hostapi.Response `json:"service"`
}

// sessionStream's fields belong to the writer goroutine once it runs.
type sessionStream struct {
	h        *hostServices
	conn     net.Conn
	replies  chan hostapi.Response
	sent     uint64
	metadata map[string]terminalMetadata
	status   map[string][]programStatusRecord
}

// paneReports is local terminals' reports by terminal id and ssh panes' by pane id.
func (h *hostServices) paneReports() (map[string]terminalMetadata, map[string][]programStatusRecord) {
	local, ssh := h.metadataSources()
	metadata := make(map[string]terminalMetadata, len(local.metadata)+len(ssh.metadata))
	maps.Copy(metadata, local.metadata)
	maps.Copy(metadata, ssh.metadata)
	status := make(map[string][]programStatusRecord, len(local.programStatus)+len(ssh.programStatus))
	maps.Copy(status, local.programStatus)
	maps.Copy(status, ssh.programStatus)
	return metadata, status
}

// sessionSnapshotFrame reads rows, revision, sequence, lineage and reset keys
// under one sessionMu hold, as a session read does. The caller sets Cause.
func (h *hostServices) sessionSnapshotFrame(ctx context.Context) (sessionStreamSnapshot, error) {
	frame := sessionStreamSnapshot{Type: "session.snapshot"}
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	if err := h.reconcilePendingSSHLedger(ctx); err != nil {
		return frame, err
	}
	frame.TerminalMetadata, frame.ProgramStatus = h.paneReports()
	err := h.storage.WithReadDatabase(ctx, func(db *sql.DB) error {
		generation := h.storage.Generation()
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if frame.Snapshot, err = readSessionSnapshot(ctx, tx); err != nil {
			return err
		}
		h.sessionCache = &sessionCache{generation, frame.Snapshot}
		if frame.SessionRevision, err = h.sessionRevision(generation, frame.Snapshot, h.sessionCounter); err != nil {
			return err
		}
		if frame.ResetTerminals, err = readSessionResetKeys(ctx, tx); err != nil {
			return err
		}
		frame.Sequence = h.sessionCounter
		frame.Lineage = sessionLineage{generation, h.sessionResets}
		return nil
	})
	return frame, err
}

func (st *sessionStream) writeLine(data []byte) error {
	st.conn.SetWriteDeadline(time.Now().Add(sessionStreamWriteTimeout))
	_, err := st.conn.Write(append(data, '\n'))
	return err
}

func (st *sessionStream) write(v any) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return st.writeLine(data)
}

func (st *sessionStream) response() hostapi.Response {
	return hostapi.Response{Version: hostapi.Version, Identity: st.h.identity, Revision: st.h.currentRevision()}
}

func failedResponse(base hostapi.Response, id, code, message, phase string) hostapi.Response {
	base.ID = id
	base.Error = &hostapi.Error{Code: code, Message: message, Phase: phase}
	return base
}

// snapshot encodes a fresh snapshot without writing it, so a failure can still
// be reported as the first frame.
func (st *sessionStream) snapshot(ctx context.Context, cause string) (sessionStreamSnapshot, []byte, error) {
	frame, err := st.h.sessionSnapshotFrame(ctx)
	if err != nil {
		return frame, nil, err
	}
	frame.Cause = cause
	if frame.ResetTerminals == nil {
		frame.ResetTerminals = []string{}
	}
	data, err := json.Marshal(frame)
	if err == nil && len(data)+1 > snapshotFrameBudget {
		err = errSessionSnapshotTooLarge
	}
	return frame, data, err
}

func (st *sessionStream) sendSnapshot(frame sessionStreamSnapshot, data []byte) error {
	if err := st.writeLine(data); err != nil {
		return err
	}
	log.Printf("session snapshot sent: cause=%s sequence=%d bytes=%d", frame.Cause, frame.Sequence, len(data)+1)
	st.sent = frame.Sequence
	st.metadata, st.status = frame.TerminalMetadata, frame.ProgramStatus
	return nil
}

func (st *sessionStream) resync(ctx context.Context, cause string) error {
	frame, data, err := st.snapshot(ctx, cause)
	if err != nil {
		return err
	}
	return st.sendSnapshot(frame, data)
}

// drain writes every batch after the cursor, then metadata if it changed. A
// reset, a cursor the ring no longer covers, or an oversize batch becomes a
// snapshot, so batches never cross a reset. replay is the first drain of a
// resume: those batches are old news, so they go without their reveal.
func (st *sessionStream) drain(ctx context.Context, replay bool) error {
	batches, err := st.h.sessionBatchesAfter(st.sent)
	switch {
	case errors.Is(err, errSessionSnapshotRequired):
		err = st.resync(ctx, "behind")
	case slices.ContainsFunc(batches, func(b sessionBatch) bool { return b.reset }):
		err = st.resync(ctx, "reset")
	default:
		for _, batch := range batches {
			if replay {
				batch.Reveal = nil // a copy: the log's own batch keeps its reveal
			}
			var data []byte
			if data, err = json.Marshal(sessionStreamBatch{"session.batch", batch}); err != nil {
				break
			}
			if len(data)+1 > snapshotFrameBudget {
				err = st.resync(ctx, "behind")
				break
			}
			if err = st.writeLine(data); err != nil {
				break
			}
			st.sent = batch.Sequence
		}
	}
	if err != nil {
		return err
	}
	return st.sendMetadata()
}

func (st *sessionStream) sendMetadata() error {
	if st.h.owner == nil {
		return nil
	}
	metadata, status := st.h.paneReports()
	// A resume has no baseline (nil), so its first drain always sends the maps,
	// even empty ones: the client may hold entries that have since gone.
	if st.metadata != nil && maps.Equal(metadata, st.metadata) && reflect.DeepEqual(status, st.status) {
		return nil
	}
	if err := st.write(sessionStreamMetadata{"session.metadata", metadata, status}); err != nil {
		return err
	}
	st.metadata, st.status = metadata, status
	return nil
}

// reply queues a response for the writer, which drains batches first so every
// batch up to the reply's sequence is on the wire before it.
func (st *sessionStream) reply(ctx context.Context, resp hostapi.Response) {
	select {
	case st.replies <- resp:
	case <-ctx.Done():
	}
}

// command runs one session.command and queues its reply. The writer drains
// batches before it writes the reply, so every batch up to the reply's sequence
// is on the wire first.
func (st *sessionStream) command(ctx context.Context, req hostapi.Request) {
	resp := st.response()
	resp.ID = req.ID
	reply, revision, code := st.h.runSessionCommand(ctx, req.Payload)
	resp.Revision = revision
	if code != "" {
		resp = failedResponse(resp, req.ID, code, "Session command: "+code, "")
	} else {
		resp.Result, _ = json.Marshal(reply)
	}
	st.reply(ctx, resp)
}

// dispatch runs on the read goroutine, so commands stay ordered, except a
// command with a check that can be slow: it runs on its own goroutine so a slow check
// does not hold up the connection. Its reply, matched by request id, may come
// after the replies of commands sent later.
func (st *sessionStream) dispatch(ctx context.Context, req hostapi.Request) {
	resp := st.response()
	resp.ID = req.ID
	if code, message, phase := st.h.envelopeFailure(req); code != "" {
		st.reply(ctx, failedResponse(resp, req.ID, code, message, phase))
		return
	}
	switch req.Method {
	case "session.subscribe":
		resp = failedResponse(resp, req.ID, "invalid_request", "Already subscribed.", "")
	case "session.command":
		if runsOffReader(req.Payload) {
			go func() {
				defer func() {
					if p := recover(); p != nil {
						logHandlerPanic("session command", p)
						st.conn.Close() // as a panic on the reader ends the connection
					}
				}()
				st.command(ctx, req)
			}()
		} else {
			st.command(ctx, req)
		}
		return
	default:
		resp = failedResponse(resp, req.ID, "unsupported_method", "This stream does not support the requested method.", "")
	}
	st.reply(ctx, resp)
}

// run is the writer goroutine. rev and changed were captured before any read.
func (st *sessionStream) run(ctx context.Context, rev uint64, changed <-chan struct{}) {
	defer st.conn.Close()
	for {
		var err error
		select {
		case <-changed:
			var relevant bool
			// Closing an ssh connection drops its pane's metadata without a session write.
			rev, changed, relevant = st.h.changeWaitState(rev, []hostapi.Domain{hostapi.DomainSession, hostapi.DomainSSHConnections})
			if relevant {
				err = st.drain(ctx, false)
			}
		case resp := <-st.replies:
			if err = st.drain(ctx, false); err == nil {
				err = st.write(sessionStreamReply{"service", resp})
			}
		case <-ctx.Done():
			return
		}
		if err != nil {
			st.reportFailure(err)
			return
		}
	}
}

// reportFailure tells the client why the stream is about to close, when the
// protocol has a code for it. A write error or a storage error just closes.
func (st *sessionStream) reportFailure(err error) {
	if errors.Is(err, errSessionSnapshotTooLarge) {
		st.write(sessionStreamReply{"service", failedResponse(st.response(), "", "snapshot_too_large", "The session snapshot is too large to send.", "")})
	}
}

// refuse answers a subscribe with an error as the first frame.
func (st *sessionStream) refuse(req *hostapi.Request, code, message, phase string) {
	id := ""
	if req != nil {
		id = req.ID
	}
	st.write(sessionStreamReply{"service", failedResponse(st.response(), id, code, message, phase)})
}

// subscribe validates the first frame and sends the ack and the initial
// snapshot or replay. It reports whether the stream may start.
func (st *sessionStream) subscribe(ctx context.Context, req *hostapi.Request, size int) bool {
	if req == nil || size > hostapi.RequestSizeLimit(req.Method) {
		st.refuse(req, "invalid_request", "Invalid service envelope.", "")
		return false
	}
	if code, message, phase := st.h.envelopeFailure(*req); code != "" {
		st.refuse(req, code, message, phase)
		return false
	}
	payload := decodeSessionRequest[sessionSubscribeRequest](bytes.NewReader(req.Payload))
	if req.Method != "session.subscribe" || payload == nil {
		st.refuse(req, "invalid_request", "Subscribe with session.subscribe and an object payload.", "")
		return false
	}
	if err := st.h.storage.StartupFailure(); err != nil {
		code := storage.FailureCode(err)
		if code == "" {
			code = "storage_unavailable"
		}
		st.refuse(req, code, "Session storage is not ready.", "")
		return false
	}
	mode := "snapshot"
	if payload.AfterSequence != nil {
		if _, err := st.h.sessionBatchesAfter(*payload.AfterSequence); err == nil {
			mode, st.sent = "resume", *payload.AfterSequence
		}
	}
	var frame sessionStreamSnapshot
	var data []byte
	if mode == "snapshot" {
		var err error
		if frame, data, err = st.snapshot(ctx, "subscribe"); err != nil {
			code := storage.FailureCode(err)
			switch {
			case errors.Is(err, errSessionSnapshotTooLarge):
				code = "snapshot_too_large"
			case code == "":
				code = "storage_unavailable"
			}
			st.refuse(req, code, "The session snapshot is unavailable.", "")
			return false
		}
	}
	ack := st.response()
	ack.ID = req.ID
	ack.Result = json.RawMessage(`{"mode":"` + mode + `"}`)
	if st.write(sessionStreamReply{"service", ack}) != nil {
		return false
	}
	if mode == "snapshot" {
		return st.sendSnapshot(frame, data) == nil
	}
	if err := st.drain(ctx, true); err != nil {
		st.reportFailure(err)
		return false
	}
	return true
}

// serveSessionStream takes over a connection until it closes. The read loop
// stays here; the writer goroutine owns every write once the stream starts.
func (s *server) serveSessionStream(conn net.Conn, scan *bufio.Scanner, first *hostapi.Request, size int) {
	if s.host == nil {
		id := ""
		if first != nil {
			id = first.ID
		}
		(&sessionStream{conn: conn}).write(sessionStreamReply{"service",
			failedResponse(hostapi.Response{Version: hostapi.Version}, id, "unavailable", "Host services are unavailable.", "")})
		return
	}
	ctx, cancel := context.WithCancel(context.WithValue(context.Background(), hostPeerKey{}, authenticateHostPeer(conn)))
	st := &sessionStream{h: s.host, conn: conn, replies: make(chan hostapi.Response, sessionStreamReplyQueue)}
	rev, changed, _ := s.host.changeWaitState(0, nil) // before any read, so no change is missed
	writerDone := make(chan struct{})
	started := false
	defer func() {
		cancel()
		conn.Close()
		if started {
			<-writerDone
		}
	}()
	if !st.subscribe(ctx, first, size) {
		return
	}
	started = true
	go func() {
		defer close(writerDone)
		defer cancel() // a failed writer must not leave the read loop blocked on a reply
		st.run(ctx, rev, changed)
	}()
	for scan.Scan() {
		var r request
		if json.Unmarshal(scan.Bytes(), &r) != nil || r.Op != "session" || r.Service == nil ||
			len(scan.Bytes()) > hostapi.RequestSizeLimit(r.Service.Method) {
			return
		}
		st.dispatch(ctx, *r.Service)
	}
}
