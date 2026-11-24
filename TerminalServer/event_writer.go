package main

import (
	"bufio"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
)

var snapshotFrameBudget = 60 << 20

var errSnapshotTooLarge = errors.New("Scrollback is too large to restore. Lower scrollback-limit and start a new terminal.")

// Requires t.mu. Measure the entire NDJSON frame before allocating replay data.
func (t *terminal) snapshotEvent(cause string, sizeOwner bool) (event, error) {
	e := t.event("snapshot", nil)
	e.SizeOwner = &sizeOwner
	e.snapshotCause = cause
	metadata, err := json.Marshal(e)
	if err != nil {
		return event{}, err
	}
	// A base64 quartet represents at most three raw bytes. Include the
	// data field and the newline in the frame budget.
	remaining := snapshotFrameBudget - len(metadata) - len(`,"data":""`+"\n")
	if remaining < 0 {
		return event{}, errSnapshotTooLarge
	}
	e.Data, err = t.emu.snapshotWithLimit(remaining / 4 * 3)
	return e, err
}

func snapshotError(err error, code string) event {
	if errors.Is(err, errSnapshotTooLarge) {
		code = "snapshot_too_large"
	}
	return event{Type: "error", Code: code, Message: err.Error()}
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
	buffer := bufio.NewWriterSize(w, 32<<10)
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
