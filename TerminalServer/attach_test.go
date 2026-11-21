package main

import (
	"testing"
	"time"
)

func TestFailedAttachLeavesConnectionUnattached(t *testing.T) {
	s := testServer(t)
	first, retry := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "retry", Cols: 80, Rows: 24}
	first.send(t, attach)
	original := first.kind(t, "snapshot")

	badAttach := attach
	badAttach.Appearance = &appearance{}
	retry.send(t, badAttach)
	retry.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var failure event
	if err := retry.decoder.Decode(&failure); err != nil {
		t.Fatal(err)
	}

	retry.send(t, request{Op: "input", Data: []byte("unexpected input")})
	retry.send(t, request{Op: "status"})
	var inputReply event
	if err := retry.decoder.Decode(&inputReply); err != nil {
		t.Fatal(err)
	}
	if inputReply.Type != "error" || inputReply.Message != "attach first" {
		t.Fatalf("input was accepted after failed attach: %+v", inputReply)
	}
	if failure.Type != "error" || failure.Code != "" || failure.Message == "" {
		t.Fatalf("expected a non-retryable attach error, got %v", failure)
	}

	if err := retry.decoder.Decode(&inputReply); err != nil || inputReply.Message != "attach first" {
		t.Fatalf("status after failed attach: %+v, %v", inputReply, err)
	}
	retry.send(t, attach)
	if snapshot := retry.kind(t, "snapshot"); snapshot.PID != original.PID {
		t.Fatalf("retry changed the shell PID from %d to %d", original.PID, snapshot.PID)
	}
	retry.send(t, request{Op: "input", Data: []byte("printf '%s\\n' ATTACHED_AGAIN\r")})
	retry.output(t, "ATTACHED_AGAIN\r\n")
}
