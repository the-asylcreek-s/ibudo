package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

// TestSessionStreamExportFixtures writes one real line of each frame the session
// stream sends to testdata/session-stream, for the Swift decoder test in
// SwiftPMTests/IbudoServicesSwiftPMTests. Run with
// IBUDO_SESSION_STREAM_FIXTURE_DIR=$PWD/testdata/session-stream.
func TestSessionStreamExportFixtures(t *testing.T) {
	dir := os.Getenv("IBUDO_SESSION_STREAM_FIXTURE_DIR")
	if dir == "" {
		t.Skip("set IBUDO_SESSION_STREAM_FIXTURE_DIR to export the session stream fixtures")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(name string, frame streamFrame) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name+".json"), []byte(frame.raw), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	s := streamServer(t)
	h := s.host
	rows := batchTestSnapshot()
	rows.PaneTabs[0].Payload = `{"title":"a/b"}`
	if _, _, code := sessionReplace(t, h, sessionRead(t, h).SessionRevision, rows); code != "" {
		t.Fatal(code)
	}
	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"p1": {CWD: "/tmp", Title: "shell"}}
	s.mu.Unlock()

	c := dialStream(t, s)
	write("subscribe-ack", c.subscribe("s-1", nil))
	write("snapshot", c.expect("session.snapshot"))

	next := batchTestSnapshot()
	next.PaneTabs = next.PaneTabs[:2]
	next.PaneTabs[0].Payload = `{"title":"changed"}`
	if _, _, code := sessionReplace(t, h, sessionRead(t, h).SessionRevision, next); code != "" {
		t.Fatal(code)
	}
	write("batch", c.expect("session.batch"))

	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"p1": {CWD: "/var", Title: "vim"}}
	s.mu.Unlock()
	// The writer sends changed metadata before it answers a request.
	c.send(hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: "session.nope", Payload: json.RawMessage(`{}`)})
	write("metadata", c.expect("session.metadata"))

	stale := dialStream(t, s)
	stale.send(hostRequest{Version: 1, ID: "s-1", Identity: &hostIdentity{"owner", "other"}, Method: "session.subscribe", Payload: json.RawMessage(`{}`)})
	write("stale-identity", stale.next())

	exportCommandFixtures(t, write)
}

// exportCommandFixtures writes a `link.open` reply with `created` and a refused one.
func exportCommandFixtures(t *testing.T, write func(string, streamFrame)) {
	t.Helper()
	f := newLinkFixture(t)
	s := streamServer(t)
	h := linkHost(t, f)
	s.host = h
	h.owner = s
	c := dialStream(t, s)
	c.subscribe("s-1", nil)
	c.expect("session.snapshot")

	c.command("c-1", "link.open", linkArguments("t1", "p1", "a.txt:12", f.root))
	c.expect("session.batch")
	write("command-reply", c.expect("service"))

	c.command("c-2", "link.open", linkArguments("t1", "p1", "nowhere.txt", f.root))
	write("command-error", c.expect("service"))
}
