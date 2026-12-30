package server

import (
	"bufio"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"time"

	"ibudo-terminal-server/internal/vt"
)

var snapshotFrameBudget = 60 << 20

// Requires t.mu. Measure the entire NDJSON frame before allocating replay data.
func (t *terminal) snapshotEvent(cause string, sizeOwner bool, resizeSnapshotID string) (event, error) {
	e := t.event("snapshot", nil)
	e.SizeOwner = &sizeOwner
	e.snapshotCause = cause
	e.ResizeSnapshotID = resizeSnapshotID
	e.InputAcknowledgements = cause == "attach"
	metadata, err := json.Marshal(e)
	if err != nil {
		return event{}, err
	}
	// A base64 quartet represents at most three raw bytes. Include the
	// data field and the newline in the frame budget.
	remaining := snapshotFrameBudget - len(metadata) - len(`,"data":""`+"\n")
	if remaining < 0 {
		return event{}, vt.ErrSnapshotTooLarge
	}
	e.Data, err = t.emu.SnapshotWithLimit(remaining / 4 * 3)
	return e, err
}

// Requires t.mu. The normal status reply is sufficient if this best-effort
// request is stale or its snapshot cannot be replayed. Followers always get the
// snapshot. The owner gets it only when output raced its resize: a snapshot
// resets its viewport, which would otherwise throw away where the user is reading.
func (t *terminal) sendResizeSnapshot(v *viewer, r request) {
	if r.ResizeSnapshotID == "" || len(r.ResizeSnapshotID) > 36 ||
		t.sizeOwner != v || t.cols != r.Cols || t.rows != r.Rows || t.exited || t.emu == nil {
		return
	}
	raced := t.ownerResizeRaced
	if !raced && len(t.viewers) <= 1 {
		return
	}
	// Budget for the longer follower metadata and share the replay bytes.
	snapshot, err := t.snapshotEvent("owner_resize", false, r.ResizeSnapshotID)
	if err != nil {
		return
	}
	t.ownerResizeRaced = false
	if raced {
		owner := snapshot
		owner.SizeOwner = new(true)
		v.send(owner)
	}
	for peer := range t.viewers {
		if peer != v {
			peer.send(snapshot)
		}
	}
}

func snapshotError(err error, code string) event {
	if errors.Is(err, vt.ErrSnapshotTooLarge) {
		code = "snapshot_too_large"
	}
	return event{Type: "error", Code: code, Message: err.Error()}
}

// pacedWriter cuts a peer that does not take the next 32 KB within the limit. A limit on a whole
// history or reply would also cut a peer that is only slow.
type pacedWriter struct {
	net.Conn
	limit time.Duration
}

func (w pacedWriter) Write(p []byte) (written int, err error) {
	for err == nil && written < len(p) {
		w.SetWriteDeadline(time.Now().Add(w.limit))
		var n int
		n, err = w.Conn.Write(p[written:min(len(p), written+32<<10)])
		written += n
	}
	return written, err
}

func writeEvent(w io.Writer, e event) error {
	if len(e.Data) <= 64<<10 {
		return json.NewEncoder(w).Encode(e)
	}

	// Large snapshots otherwise leave a full base64 copy in encoding/json's
	// shared pool. Stream only the payload; metadata still uses the wire schema.
	data := e.Data
	e.Data = nil
	metadata, err := json.Marshal(e)
	if err != nil {
		return err
	}
	buffer, ok := w.(*bufio.Writer)
	if !ok {
		buffer = bufio.NewWriterSize(w, 32<<10)
	}
	if _, err := buffer.Write(metadata[:len(metadata)-1]); err != nil {
		return err
	}
	if _, err := buffer.WriteString(`,"data":"`); err != nil {
		return err
	}
	encoded := base64.NewEncoder(base64.StdEncoding, buffer)
	if _, err := encoded.Write(data); err != nil {
		return err
	}
	if err := encoded.Close(); err != nil {
		return err
	}
	if _, err := buffer.WriteString("\"}\n"); err != nil {
		return err
	}
	return buffer.Flush()
}
