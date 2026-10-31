package main

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestProbeServerRejectsIncompatibleEndpoint(t *testing.T) {
	for _, version := range []int{0, protocolVersion, protocolVersion + 1} {
		t.Run(string(rune('0'+version)), func(t *testing.T) {
			dir, err := os.MkdirTemp("", "ib-svc-")
			if err != nil {
				t.Fatal(err)
			}
			defer os.RemoveAll(dir)
			path := filepath.Join(dir, "s")
			listener, err := net.Listen("unix", path)
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			go func() {
				conn, err := listener.Accept()
				if err != nil {
					return
				}
				defer conn.Close()
				var r request
				json.NewDecoder(conn).Decode(&r)
				json.NewEncoder(conn).Encode(event{Type: "hello", ProtocolVersion: version, ServerPID: 42})
			}()
			pid, err := probeServer(path)
			if version == protocolVersion {
				if err != nil || pid != 42 {
					t.Fatalf("pid=%d err=%v", pid, err)
				}
			} else if err == nil {
				t.Fatal("accepted incompatible server")
			}
		})
	}
}

func TestReplacementServerReportsLostTerminals(t *testing.T) {
	first := testServer(t)
	for _, id := range []string{"kept", "closed"} {
		c := connectTest(t, first)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24})
		c.until(t, func(e event) bool { return e.Type == "snapshot" })
	}
	control := connectTest(t, first)
	control.send(t, request{Op: "terminate", TerminalID: "closed"})
	control.until(t, func(e event) bool { return e.Type == "terminated" })

	replacement := testServer(t)
	replacement.dir = first.dir
	if err := replacement.loadLedger(); err != nil {
		t.Fatal(err)
	}
	client := connectTest(t, replacement)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "kept", Cols: 80, Rows: 24})
	if e := client.until(t, func(event) bool { return true }); e.Type != "lost" || e.TerminalID != "kept" {
		t.Fatalf("unexpected response: %+v", e)
	}
	replacement.mu.Lock()
	created := len(replacement.terminals)
	replacement.mu.Unlock()
	if created != 0 {
		t.Fatal("lost terminal silently created a shell")
	}
	// A pane closed before the restart is unknown, not lost.
	if replacement.lost["closed"] {
		t.Fatal("closed terminal was reported lost")
	}

	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "kept", Cols: 80, Rows: 24, Recreate: true})
	if e := client.until(t, func(e event) bool { return e.Type == "snapshot" || e.Type == "error" }); e.Type != "snapshot" || e.PID <= 0 {
		t.Fatalf("recreate failed: %+v", e)
	}
}

func TestTerminatingLostTerminalForgetsIt(t *testing.T) {
	s := testServer(t)
	if err := os.WriteFile(filepath.Join(s.dir, "terminals.json"), []byte(`["gone"]`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}
	client := connectTest(t, s)
	client.send(t, request{Op: "terminate", TerminalID: "gone"})
	client.until(t, func(e event) bool { return e.Type == "missing" })
	data, err := os.ReadFile(filepath.Join(s.dir, "terminals.json"))
	if err != nil || string(data) != "[]" {
		t.Fatalf("ledger=%q err=%v", data, err)
	}
}

func TestUnrecordableTerminalIsNotCreated(t *testing.T) {
	s := testServer(t)
	// A directory at the temp path makes every ledger write fail.
	if err := os.Mkdir(filepath.Join(s.dir, "terminals.json.tmp"), 0700); err != nil {
		t.Fatal(err)
	}
	client := connectTest(t, s)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "unrecorded", Cols: 80, Rows: 24})
	var response event
	if err := client.decoder.Decode(&response); err != nil || response.Type != "error" {
		t.Fatalf("response=%+v err=%v", response, err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.terminals) != 0 || s.ledger["unrecorded"] {
		t.Fatal("created a shell the ledger does not record")
	}
}
