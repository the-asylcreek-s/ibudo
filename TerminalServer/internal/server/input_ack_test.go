package server

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"testing"
	"time"

	"ibudo-terminal-server/internal/vt"
)

func TestTaggedInputAcknowledgesAfterOrderedPTYWrite(t *testing.T) {
	t.Parallel()
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()
	emu, err := vt.New(80, 24, -1)
	if err != nil {
		t.Fatal(err)
	}
	defer emu.Close()
	const id = "input-ack"
	s := &server{terminals: map[string]*terminal{
		id: {id: id, master: writer, emu: emu, viewers: make(map[*viewer]bool)},
	}}
	c := connectTest(t, s)
	defer c.conn.Close()
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24})
	if snapshot := c.kind(t, "snapshot"); !snapshot.InputAcknowledgements {
		t.Fatal("attach did not advertise input acknowledgements")
	}
	c.kind(t, "status")

	first := []byte("earlier input")
	// This cannot fit in a pipe without an active reader.
	paste := bytes.Repeat([]byte("paste"), 1<<16)
	c.send(t, request{Op: "input", Data: first})
	c.send(t, request{Op: "input", InputID: "paste", Data: paste})
	c.conn.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	var ack event
	if err := c.decoder.Decode(&ack); err == nil {
		t.Fatalf("event arrived before the PTY write could finish: %+v", ack)
	} else if e, ok := err.(interface{ Timeout() bool }); !ok || !e.Timeout() {
		t.Fatal(err)
	}

	r := make([]byte, len(first)+len(paste))
	reader.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.ReadFull(reader, r); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(r[:len(first)], first) || !bytes.Equal(r[len(first):], paste) {
		t.Fatal("PTY bytes differ from the ordered input")
	}
	// The timed-out decoder retains its prior error.
	c.decoder = json.NewDecoder(c.conn)
	if ack := c.kind(t, "inputAck"); ack.InputID != "paste" {
		t.Fatalf("ack ID = %q", ack.InputID)
	}
}
