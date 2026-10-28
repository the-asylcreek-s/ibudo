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

func TestServerReplacementDoesNotCreateTerminal(t *testing.T) {
	client, conn := net.Pipe()
	defer client.Close()
	s := &server{terminals: make(map[string]*terminal)}
	go s.handle(conn)
	json.NewEncoder(client).Encode(request{Op: "attach", Backend: "ghostty", TerminalID: "lost", ExpectedServerPID: -1})
	var response event
	if err := json.NewDecoder(client).Decode(&response); err != nil {
		t.Fatal(err)
	}
	if response.Type != "server-replaced" {
		t.Fatalf("unexpected response: %+v", response)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.terminals) != 0 {
		t.Fatal("replacement silently created a terminal")
	}
}
