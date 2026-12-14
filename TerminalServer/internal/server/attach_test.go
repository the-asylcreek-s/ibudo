package server

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestAttachReplaysLastReportedWorkingDirectory(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	attach := request{
		Op: "attach", Backend: "ghostty", TerminalID: "reporting", Cols: 80, Rows: 24,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", `
/bin/stty -echo
printf 'ready\n'
read start
printf '\033]7;file://localhost/old\007\033]7;file://local'
read finish
printf 'host/repo%%20name\033\\\nreported\n'
read stop
`}},
	}
	first := connectTest(t, s)
	first.send(t, attach)
	initial := first.kind(t, "snapshot")
	if strings.Contains(string(initial.Data), "\x1b]7;") {
		t.Fatal("snapshot advertised a directory before the shell reported one")
	}
	seen := string(initial.Data)
	if !strings.Contains(seen, "ready") {
		first.until(t, func(e event) bool {
			seen += string(e.Data)
			return strings.Contains(seen, "ready")
		})
	}
	first.send(t, request{Op: "input", Data: []byte("start\n")})
	first.output(t, "\x1b]7;file://local")
	first.send(t, request{Op: "input", Data: []byte("finish\n")})
	first.output(t, "reported")

	checkAttach := func() *wireClient {
		t.Helper()
		viewer := connectTest(t, s)
		viewer.send(t, attach)
		snapshot := viewer.kind(t, "snapshot")
		if snapshot.PID != initial.PID {
			t.Fatalf("attach replaced the shell: PID %d, want %d", snapshot.PID, initial.PID)
		}
		data := string(snapshot.Data)
		const prefix, uri, terminator = "\x1b]7;", "file://localhost/repo%20name", "\x1b\\"
		_, tail, found := strings.Cut(data, prefix)
		report, _, terminated := strings.Cut(tail, terminator)
		if !found || !terminated || report != uri || strings.Count(data, prefix) != 1 || strings.Count(data, uri) != 1 {
			t.Fatalf("attach snapshot should contain one OSC 7 with %q, got %q", uri, report)
		}
		return viewer
	}
	second := checkAttach() // Another viewer attaches while the first is still connected.
	second.conn.Close()
	first.conn.Close()
	checkAttach() // A fresh connection needs no new prompt or prior viewer state.

	other := connectTest(t, s)
	attach.TerminalID = "not-reporting"
	attach.Command = &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}}
	other.send(t, attach)
	if snapshot := other.kind(t, "snapshot"); strings.Contains(string(snapshot.Data), "\x1b]7;") {
		t.Fatal("snapshot advertised another terminal's directory")
	}
}

func TestFailedAttachLeavesConnectionUnattached(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	first, retry := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "retry", Cols: 80, Rows: 24}
	first.send(t, attach)
	original := first.kind(t, "snapshot")

	badAttach := attach
	badAttach.Backend = "bogus"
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

func TestSharedTerminalBroadcastsGridChanges(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	first, second := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "shared-grid", Cols: 80, Rows: 24}

	expectSize := func(client *wireClient, cols, rows int) {
		t.Helper()
		status := client.kind(t, "status")
		if status.TerminalID != attach.TerminalID || status.Cols != cols || status.Rows != rows {
			t.Fatalf("expected status for %s at %dx%d, got %+v", attach.TerminalID, cols, rows, status)
		}
	}
	expectNoExtraStatus := func(client *wireClient) {
		t.Helper()
		// The hello response follows any status already queued for this viewer.
		client.send(t, request{Op: "hello"})
		event := client.until(t, func(e event) bool { return e.Type == "hello" || e.Type == "status" })
		if event.Type != "hello" {
			t.Fatalf("unexpected status: %+v", event)
		}
	}

	first.send(t, attach)
	first.kind(t, "snapshot")
	expectSize(first, 80, 24)
	attach.Cols, attach.Rows = 100, 30
	second.send(t, attach)
	second.kind(t, "snapshot")
	expectSize(second, 80, 24)
	expectNoExtraStatus(first)
	expectNoExtraStatus(second)

	resize := request{Op: "resize", Cols: 90, Rows: 25}
	first.send(t, resize)
	expectSize(first, 90, 25)
	expectSize(second, 90, 25)
	expectNoExtraStatus(first)

	resize.CellWidth, resize.CellHeight = 8, 16
	first.send(t, resize)
	expectSize(first, 90, 25)
	expectNoExtraStatus(first)
	expectNoExtraStatus(second)
}

func TestOversizedSnapshotsKeepServerUsable(t *testing.T) {
	originalBudget := snapshotFrameBudget
	snapshotFrameBudget = 16 << 10
	t.Cleanup(func() { snapshotFrameBudget = originalBudget })
	s := testServer(t)
	first, retry := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "oversized", Cols: 80, Rows: 24}
	first.send(t, attach)
	first.kind(t, "snapshot")

	s.mu.Lock()
	term := s.terminals[attach.TerminalID]
	s.mu.Unlock()
	term.mu.Lock()
	term.emu.Write([]byte(strings.Repeat(strings.Repeat("a", 70)+"\r\n", 600)))
	term.mu.Unlock()

	expectError := func(c *wireClient, code, message string) {
		t.Helper()
		c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		for {
			var e event
			if err := c.decoder.Decode(&e); err != nil {
				t.Fatal(err)
			}
			if e.Type == "output" || e.Type == "status" {
				continue
			}
			if e.Type != "error" || e.Code != code || e.Message == "" || (message != "" && e.Message != message) {
				t.Fatalf("expected error %q (%q), got type=%q code=%q message=%q", code, message, e.Type, e.Code, e.Message)
			}
			return
		}
	}

	first.send(t, request{Op: "snapshot"})
	expectError(first, "snapshot_too_large", "")
	first.send(t, request{Op: "status"})
	first.kind(t, "status")

	retry.send(t, attach)
	expectError(retry, "snapshot_too_large", "")
	retry.send(t, request{Op: "status"})
	expectError(retry, "", "attach first")
	// Mark the first viewer stale without relying on PTY or socket timings.
	term.mu.Lock()
	for v := range term.viewers {
		v.mu.Lock()
		v.stale = true
		status := term.event("status", nil)
		v.out <- &status
		v.mu.Unlock()
	}
	term.mu.Unlock()
	expectError(first, "snapshot_too_large", "")
	if err := first.decoder.Decode(&event{}); !errors.Is(err, io.EOF) {
		t.Fatalf("expected resync to close the viewer, got %v", err)
	}

	retry.send(t, request{Op: "list"})
	retry.kind(t, "list")
}

func TestConcurrentLostShellRecoveryAttachesBothViewersToOnePTY(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	policyPath := filepath.Join(s.dir, "terminal-policy.json")
	if err := saveTerminalPolicy(policyPath, []byte(`{"version":1,"command":{"kind":"direct","arguments":["/bin/sleep","60"]}}`)); err != nil {
		t.Fatal(err)
	}
	s.host = &hostServices{terminalPolicyPath: policyPath}
	const id = "lost-shared-shell"
	s.ledger = map[string]*int{id: nil}
	s.lost = map[string]bool{id: true}
	s.terminalMetadata = map[string]terminalMetadata{id: {CWD: s.dir}}
	owner, viewer := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true, CWD: "/tmp"}
	owner.send(t, attach)
	viewer.send(t, attach)
	owner.kind(t, "lost")
	viewer.kind(t, "lost")
	attach.Recreate = true
	owner.send(t, attach)
	viewer.send(t, attach)
	first := owner.kind(t, "snapshot")
	second := viewer.kind(t, "snapshot")
	if first.PID == 0 || first.PID != second.PID {
		t.Fatalf("viewers attached to different replacement shells: %d and %d", first.PID, second.PID)
	}
	s.mu.Lock()
	children := len(s.children)
	cwd := s.terminals[id].cmd.Dir
	s.mu.Unlock()
	if cwd != s.dir {
		t.Fatalf("replacement used viewer directory %q, want saved directory %q", cwd, s.dir)
	}
	if children != 1 {
		t.Fatalf("expected one replacement shell, got %d", children)
	}
}

func TestFailedRecreatePreservesLostTerminalAndSavedDirectory(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	policyPath := filepath.Join(s.dir, "terminal-policy.json")
	if err := saveTerminalPolicy(policyPath, []byte(`{"version":1,"command":{"kind":"direct","arguments":["/bin/sleep","60"]}}`)); err != nil {
		t.Fatal(err)
	}
	s.host = &hostServices{terminalPolicyPath: policyPath}
	const id = "recover-after-failure"
	s.ledger = map[string]*int{id: nil}
	s.lost = map[string]bool{id: true}
	s.terminalMetadata = map[string]terminalMetadata{id: {CWD: s.dir}}
	if err := s.saveLedger(); err != nil {
		t.Fatal(err)
	}
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true, CWD: "/tmp"}
	viewer := connectTest(t, s)
	failed := attach
	failed.Recreate = true
	// An unreadable policy makes the host-default launch fail before any shell starts.
	if err := os.WriteFile(policyPath, []byte(`{"version":2}`), 0600); err != nil {
		t.Fatal(err)
	}
	viewer.send(t, failed)
	var reply event
	if err := viewer.decoder.Decode(&reply); err != nil || reply.Type != "error" {
		t.Fatalf("expected recreate failure, got %+v (%v)", reply, err)
	}
	entries, parseErr, err := readLedger(s.ledgerPath())
	if err != nil || parseErr != nil || len(entries) != 1 || !entries[0].Lost ||
		entries[0].Metadata == nil || entries[0].Metadata.CWD != s.dir {
		t.Fatalf("failed recreate changed the ledger: %+v (%v, %v)", entries, parseErr, err)
	}
	if err := saveTerminalPolicy(policyPath, []byte(`{"version":1,"command":{"kind":"direct","arguments":["/bin/sleep","60"]}}`)); err != nil {
		t.Fatal(err)
	}
	viewer.send(t, attach)
	viewer.kind(t, "lost")
	attach.Recreate = true
	viewer.send(t, attach)
	viewer.kind(t, "snapshot")
	s.mu.Lock()
	cwd := s.terminals[id].cmd.Dir
	s.mu.Unlock()
	if cwd != s.dir {
		t.Fatalf("replacement cwd = %q, want %q", cwd, s.dir)
	}
	entries, parseErr, err = readLedger(s.ledgerPath())
	if err != nil || parseErr != nil || len(entries) != 1 || entries[0].Lost {
		t.Fatalf("successful recreate did not clear persisted lost status: %+v (%v, %v)", entries, parseErr, err)
	}
}
