package main

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestSessionTerminalMetadataIsSharedOutsideLayoutRevision(t *testing.T) {
	s, before, _ := sessionCleanupFixture(t)
	viewer, peer := connectTest(t, s), connectTest(t, s)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "kept", CWD: "/tmp", Command: &launchCommand{
		Kind: "direct", Arguments: []string{"/bin/sh", "-c", `
printf '\033]7;file://localhost/tmp\007\033]2;editor\007\nready\n'
while read -r command; do
  printf '\033]7;file://wrong-owner.invalid/var\007\033]2;/tmp\007\nunchanged\n'
done
`},
	}}
	viewer.send(t, attach)
	peer.send(t, attach)
	first, second := viewer.kind(t, "snapshot"), peer.kind(t, "snapshot")
	if first.PID != second.PID {
		t.Fatalf("viewers attached to different shells: %d and %d", first.PID, second.PID)
	}
	readMetadata := func() (string, map[string]map[string]string) {
		t.Helper()
		var output bytes.Buffer
		if _, code := s.host.writeSessionOperation(context.Background(), "read", strings.NewReader("{}"), &output, ""); code != "" {
			t.Fatal(code)
		}
		var data struct {
			SessionRevision  string                       `json:"sessionRevision"`
			TerminalMetadata map[string]map[string]string `json:"terminalMetadata"`
		}
		if err := json.Unmarshal(output.Bytes(), &data); err != nil {
			t.Fatal(err)
		}
		return data.SessionRevision, data.TerminalMetadata
	}
	deadline := time.Now().Add(time.Second)
	for {
		revision, metadata := readMetadata()
		if revision != before.SessionRevision {
			t.Fatal("metadata changed layout revision")
		}
		if metadata["kept"]["cwd"] == "/tmp" && metadata["kept"]["title"] == "editor" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("owner metadata missing: %v", metadata)
		}
		time.Sleep(time.Millisecond * 10)
	}
	viewer.send(t, request{Op: "input", Data: []byte("check\n")})
	viewer.output(t, "unchanged")
	before.Snapshot.PaneTabs[0].Payload = `{"titleOverride":"user title"}`
	if _, _, code := sessionReplace(t, s.host, before.SessionRevision, before.Snapshot); code != "" {
		t.Fatal(code)
	}
	_, metadata := readMetadata()
	if metadata["kept"]["cwd"] != "/tmp" || metadata["kept"]["title"] != "editor" {
		t.Fatalf("rejected reports or layout replacement overwrote metadata: %v", metadata)
	}
}
