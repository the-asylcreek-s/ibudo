package server

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

type streamFrame struct {
	Type             string                      `json:"type"`
	Cause            string                      `json:"cause"`
	Sequence         uint64                      `json:"sequence"`
	SessionRevision  string                      `json:"sessionRevision"`
	Lineage          *sessionLineage             `json:"lineage"`
	Snapshot         *sessionSnapshot            `json:"snapshot"`
	ResetTerminals   []string                    `json:"resetTerminals"`
	Upserts          *sessionSnapshot            `json:"upserts"`
	Deletes          []sessionRowKey             `json:"deletes"`
	Reveal           *sessionReveal              `json:"reveal"`
	TerminalMetadata map[string]terminalMetadata `json:"terminalMetadata"`
	Service          *hostapi.Response           `json:"service"`
	raw              string
}

func (f streamFrame) mode() string {
	var result struct{ Mode string }
	json.Unmarshal(f.Service.Result, &result)
	return result.Mode
}

type streamClient struct {
	t      *testing.T
	conn   net.Conn
	reader *bufio.Reader
	h      *hostServices
}

func streamServer(t *testing.T) *server {
	t.Helper()
	// Storage first: cleanups run in reverse, so its TempDir outlives the
	// server teardown that waits for shells still writing exit activity.
	host := sessionFixture(t)
	s := testServer(t)
	s.host = host
	s.host.owner = s
	return s
}

func dialStream(t *testing.T, s *server) *streamClient {
	t.Helper()
	client, peer := net.Pipe()
	done := make(chan struct{})
	go func() { defer close(done); s.handle(peer) }()
	t.Cleanup(func() { client.Close(); <-done })
	return &streamClient{t: t, conn: client, reader: bufio.NewReader(client), h: s.host}
}

func (c *streamClient) send(req hostapi.Request) {
	c.t.Helper()
	c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
	if err := json.NewEncoder(c.conn).Encode(request{Op: "session", Service: &req}); err != nil {
		c.t.Fatal(err)
	}
}

func (c *streamClient) subscribe(id string, after *uint64) streamFrame {
	c.t.Helper()
	payload := `{}`
	if after != nil {
		payload = `{"afterSequence":` + strconv.FormatUint(*after, 10) + `}`
	}
	c.send(hostapi.Request{Version: 1, ID: id, Identity: &c.h.identity, Method: "session.subscribe", Payload: json.RawMessage(payload)})
	return c.next()
}

func (c *streamClient) next() streamFrame {
	c.t.Helper()
	c.conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	line, err := c.reader.ReadBytes('\n')
	if err != nil {
		c.t.Fatal(err)
	}
	frame := streamFrame{raw: string(line)}
	if err := json.Unmarshal(line, &frame); err != nil {
		c.t.Fatal(err, string(line))
	}
	return frame
}

// closed reports whether the server has closed the connection.
func (c *streamClient) closed() bool {
	c.conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	_, err := c.reader.ReadBytes('\n')
	return err == io.EOF || err == io.ErrClosedPipe
}

func (c *streamClient) expect(frameType string) streamFrame {
	c.t.Helper()
	frame := c.next()
	if frame.Type != frameType {
		c.t.Fatalf("got %s, want %s", frame.raw, frameType)
	}
	return frame
}

func (c *streamClient) expectBatch(sequence uint64, revision string) {
	c.t.Helper()
	batch := c.expect("session.batch")
	if batch.Sequence != sequence || (revision != "" && batch.SessionRevision != revision) {
		c.t.Fatalf("batch %d %s, want %d %s", batch.Sequence, batch.SessionRevision, sequence, revision)
	}
}

// expectOnlyReply proves no other frame was pending: the writer drains before
// it writes a reply, so a pending batch or metadata frame would come first.
func (c *streamClient) expectOnlyReply(id string) {
	c.t.Helper()
	c.send(hostapi.Request{Version: 1, ID: id, Identity: &c.h.identity, Method: "session.nope", Payload: json.RawMessage(`{}`)})
	reply := c.expect("service")
	if reply.Service.ID != id || reply.Service.Error == nil || reply.Service.Error.Code != "unsupported_method" {
		c.t.Fatal(reply.raw)
	}
}

func recordBatches(h *hostServices, count int) {
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	for range count {
		h.recordSessionBatch("r", sessionSnapshot{}, nil, nil)
	}
}

func renameStreamPane(t *testing.T, h *hostServices, title string) string {
	t.Helper()
	if _, code := runCommand(h, "rename-"+title, "pane.rename", renameArguments("p1", title)); code != "" {
		t.Fatal(code)
	}
	return sessionRead(t, h).SessionRevision
}

func TestSessionStreamSubscribeWithoutCursorSendsSnapshot(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	seedSession(t, h, batchTestSnapshot())
	revision := sessionRead(t, h).SessionRevision
	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"p1": {CWD: "/tmp", Title: "shell"}}
	s.mu.Unlock()

	c := dialStream(t, s)
	ack := c.subscribe("s-1", nil)
	if ack.Type != "service" || ack.Service.ID != "s-1" || ack.Service.Error != nil || ack.Service.Identity != h.identity || ack.mode() != "snapshot" {
		t.Fatal(ack.raw)
	}
	snapshot := c.expect("session.snapshot")
	want := sessionReadPayload(t, h, `{"includeLineage":true}`)
	if snapshot.Cause != "subscribe" || snapshot.Sequence != 1 || snapshot.Sequence != want.Sequence || snapshot.SessionRevision != revision ||
		snapshot.SessionRevision != want.SessionRevision || !reflect.DeepEqual(snapshot.Lineage, want.Lineage) ||
		!reflect.DeepEqual(*snapshot.Snapshot, want.Snapshot) || !strings.Contains(snapshot.raw, `"resetTerminals":[]`) {
		t.Fatal(snapshot.raw)
	}
	if got := snapshot.TerminalMetadata["p1"]; got.Title != "shell" || got.CWD != "/tmp" {
		t.Fatal(snapshot.TerminalMetadata)
	}
	// The snapshot already carried the metadata, so only the reply follows.
	c.expectOnlyReply("probe")
}

func TestSessionStreamResumesFromReadSequence(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	if fresh := sessionRead(t, h); fresh.Sequence != 0 {
		t.Fatal(fresh.Sequence)
	}
	seedSession(t, h, batchTestSnapshot())
	read := sessionRead(t, h)
	h.sessionMu.Lock()
	counter := h.sessionCounter
	h.sessionMu.Unlock()
	if read.Sequence != counter || counter == 0 {
		t.Fatalf("read sequence %d, counter %d", read.Sequence, counter)
	}

	c := dialStream(t, s)
	if ack := c.subscribe("rs-1", &read.Sequence); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	c.expect("session.metadata") // no snapshot frame between the reply and the metadata
	c.expectOnlyReply("probe")
	renamed := renameStreamPane(t, h, "renamed")
	c.expectBatch(read.Sequence+1, renamed)

	// A read taken before a write replays exactly that write's batch.
	before := sessionRead(t, h)
	after := renameStreamPane(t, h, "later")
	late := dialStream(t, s)
	if ack := late.subscribe("rs-2", &before.Sequence); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	late.expectBatch(before.Sequence+1, after)
	late.expect("session.metadata")
	late.expectOnlyReply("probe")
}

func TestSessionStreamResumeReplaysMissedBatches(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	seedSession(t, h, batchTestSnapshot())
	second := renameStreamPane(t, h, "second")
	third := renameStreamPane(t, h, "third")

	c := dialStream(t, s)
	one := uint64(1)
	if ack := c.subscribe("r-1", &one); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	c.expectBatch(2, second)
	c.expectBatch(3, third)
	c.expect("session.metadata") // a resume always gets the current map
	c.expectOnlyReply("probe")

	live := renameStreamPane(t, h, "live")
	c.expectBatch(4, live)

	// A cursor at the current sequence replays nothing.
	current := uint64(4)
	caughtUp := dialStream(t, s)
	if ack := caughtUp.subscribe("r-2", &current); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	caughtUp.expect("session.metadata")
	caughtUp.expectOnlyReply("probe")
}

func TestSessionStreamResumePastKeptBatchesSendsSnapshot(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	recordBatches(s.host, 300)
	for _, cursor := range []uint64{10, 100000} {
		c := dialStream(t, s)
		if ack := c.subscribe("k-1", &cursor); ack.mode() != "snapshot" {
			t.Fatal(cursor, ack.raw)
		}
		if snapshot := c.expect("session.snapshot"); snapshot.Cause != "subscribe" || snapshot.Sequence != 300 {
			t.Fatal(cursor, snapshot.raw)
		}
	}
}

func TestSessionStreamTwoSubscribersReceiveSameBatches(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	seedSession(t, h, batchTestSnapshot())
	first, second := dialStream(t, s), dialStream(t, s)
	for _, c := range []*streamClient{first, second} {
		c.subscribe("t-1", nil)
		c.expect("session.snapshot")
	}
	var written []string
	for i := range 20 {
		written = append(written, renameStreamPane(t, h, strconv.Itoa(i)))
	}
	for _, c := range []*streamClient{first, second} {
		for i, want := range written {
			c.expectBatch(uint64(i+2), want)
		}
	}
}

func TestSessionStreamStalledSubscriberIsResynced(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	stalled, healthy := dialStream(t, s), dialStream(t, s)
	for _, c := range []*streamClient{stalled, healthy} {
		c.subscribe("x-1", nil)
		c.expect("session.snapshot")
	}
	// The healthy subscriber keeps up while the stalled one reads nothing.
	for i := uint64(1); i <= 300; i++ {
		recordBatches(h, 1)
		healthy.expectBatch(i, "r")
	}

	var last uint64
	var snapshot streamFrame
	for {
		frame := stalled.next()
		if frame.Type == "session.snapshot" {
			snapshot = frame
			break
		}
		if frame.Type != "session.batch" || frame.Sequence != last+1 {
			t.Fatal(frame.raw)
		}
		last = frame.Sequence
	}
	if snapshot.Cause != "behind" || snapshot.Sequence != 300 {
		t.Fatal(snapshot.raw)
	}
	recordBatches(h, 1)
	stalled.expectBatch(301, "r")
	healthy.expectBatch(301, "r")
}

func TestSessionStreamResetSendsSnapshot(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	seedSession(t, h, batchTestSnapshot())
	revision := sessionRead(t, h).SessionRevision

	live := dialStream(t, s)
	live.subscribe("z-1", nil)
	live.expect("session.snapshot")

	data, _ := json.Marshal(sessionResetRequest{ExpectedSessionRevision: revision, sessionResetKeys: sessionResetKeys{ResetTerminals: []string{"orphan"}}})
	var output bytes.Buffer
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(data), &output, ""); code != "" {
		t.Fatal(code)
	}
	want := sessionReadPayload(t, h, `{"includeLineage":true}`)
	check := func(c *streamClient) {
		t.Helper()
		snapshot := c.expect("session.snapshot")
		if snapshot.Cause != "reset" || snapshot.Sequence != 2 || snapshot.Lineage.ResetCounter != 1 ||
			!reflect.DeepEqual(snapshot.Lineage, want.Lineage) || !reflect.DeepEqual(snapshot.ResetTerminals, []string{"orphan"}) ||
			snapshot.SessionRevision != want.SessionRevision {
			t.Fatal(snapshot.raw)
		}
		// No batch was sent for the reset's sequence.
		c.expectOnlyReply("probe")
	}
	check(live)

	one := uint64(1)
	resumed := dialStream(t, s)
	if ack := resumed.subscribe("z-2", &one); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	check(resumed)
}

func TestSessionStreamRejectsBadSubscribe(t *testing.T) {
	t.Parallel()
	good := func(s *server) hostapi.Request {
		return hostapi.Request{Version: 1, ID: "b-1", Identity: &s.host.identity, Method: "session.subscribe", Payload: json.RawMessage(`{}`)}
	}
	for _, tc := range []struct {
		name   string
		code   string
		phase  string
		mutate func(*server, *hostapi.Request)
	}{
		{"nil identity", "stale_identity", "before_execution", func(_ *server, r *hostapi.Request) { r.Identity = nil }},
		{"wrong epoch", "stale_identity", "before_execution", func(_ *server, r *hostapi.Request) { r.Identity = &hostapi.Identity{ServerID: "owner", Epoch: "other"} }},
		{"wrong server", "stale_identity", "before_execution", func(_ *server, r *hostapi.Request) { r.Identity = &hostapi.Identity{ServerID: "other", Epoch: "epoch"} }},
		{"version 2", "incompatible", "", func(_ *server, r *hostapi.Request) { r.Version = 2 }},
		{"wrong method", "invalid_request", "", func(_ *server, r *hostapi.Request) { r.Method = "session.command" }},
		{"unknown field", "invalid_request", "", func(_ *server, r *hostapi.Request) { r.Payload = json.RawMessage(`{"after":1}`) }},
		{"array payload", "invalid_request", "", func(_ *server, r *hostapi.Request) { r.Payload = json.RawMessage(`[]`) }},
		{"no payload", "invalid_request", "", func(_ *server, r *hostapi.Request) { r.Payload = nil }},
		{"storage busy", string(storage.ErrBusy), "", func(s *server, _ *hostapi.Request) { s.host.storage.SetStartupError(storage.ErrBusy) }},
		{"storage unavailable", "storage_unavailable", "", func(s *server, _ *hostapi.Request) { s.host.storage.SetStartupError(storage.ErrUnavailable) }},
		{"no host", "unavailable", "", func(s *server, _ *hostapi.Request) { s.host = nil }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := streamServer(t)
			req := good(s)
			tc.mutate(s, &req)
			identity := hostapi.Identity{}
			if s.host != nil {
				identity = s.host.identity
			}
			c := dialStream(t, s)
			c.send(req)
			reply := c.expect("service")
			if reply.Service.Error == nil || reply.Service.Error.Code != tc.code || reply.Service.Error.Phase != tc.phase ||
				reply.Service.ID != "b-1" || reply.Service.Identity != identity {
				t.Fatal(reply.raw)
			}
			if !c.closed() {
				t.Fatal("connection stayed open")
			}
		})
	}
}

func TestSessionStreamMetadataFrame(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	c := dialStream(t, s)
	c.subscribe("m-1", nil)
	c.expect("session.snapshot")

	setMetadata := func(m map[string]terminalMetadata) {
		s.mu.Lock()
		s.terminalMetadata = m
		s.mu.Unlock()
		s.host.invalidate(hostapi.DomainSession)
	}
	setMetadata(map[string]terminalMetadata{"p1": {CWD: "/tmp", Title: "shell"}})
	frame := c.expect("session.metadata")
	if got := frame.TerminalMetadata; len(got) != 1 || got["p1"] != (terminalMetadata{CWD: "/tmp", Title: "shell"}) {
		t.Fatal(frame.raw)
	}

	// The same map again sends nothing; the next frame is the probe's reply.
	setMetadata(map[string]terminalMetadata{"p1": {CWD: "/tmp", Title: "shell"}})
	c.expectOnlyReply("probe")

	// Replacing with nothing is still a frame, with an empty object.
	setMetadata(nil)
	if frame := c.expect("session.metadata"); !strings.Contains(frame.raw, `"terminalMetadata":{}`) {
		t.Fatal(frame.raw)
	}

	// An ssh connection change alters the map without a session write and still wakes the stream.
	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"p1": {CWD: "/var", Title: "ssh"}}
	s.mu.Unlock()
	s.host.invalidate(hostapi.DomainSSHConnections)
	if frame := c.expect("session.metadata"); frame.TerminalMetadata["p1"].CWD != "/var" {
		t.Fatal(frame.raw)
	}
}

// A resumed client may hold metadata from its earlier connection, so the first
// drain sends the current map even when it is empty.
func TestSessionStreamResumeSendsMetadataEvenWhenEmpty(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	after := uint64(0)
	c := dialStream(t, s)
	if ack := c.subscribe("r-1", &after); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	if frame := c.expect("session.metadata"); !strings.Contains(frame.raw, `"terminalMetadata":{}`) {
		t.Fatal(frame.raw)
	}
}

// A resume that has to fall back to a snapshot it cannot send says so before closing.
func TestSessionStreamResumeReportsOversizeSnapshot(t *testing.T) {
	s := streamServer(t)
	h := s.host
	seedSession(t, h, batchTestSnapshot())
	renameStreamPane(t, h, "one")
	renameStreamPane(t, h, "two")
	budget := snapshotFrameBudget
	snapshotFrameBudget = 64
	t.Cleanup(func() { snapshotFrameBudget = budget })

	after := uint64(1)
	c := dialStream(t, s)
	if ack := c.subscribe("r-1", &after); ack.mode() != "resume" {
		t.Fatal(ack.raw)
	}
	frame := c.next()
	if frame.Type != "service" || !strings.Contains(frame.raw, `"snapshot_too_large"`) {
		t.Fatal(frame.raw)
	}
	if !c.closed() {
		t.Fatal("stream stayed open after snapshot_too_large")
	}
}

func TestSessionStreamUnknownMethodKeepsConnection(t *testing.T) {
	t.Parallel()
	s := streamServer(t)
	h := s.host
	seedSession(t, h, batchTestSnapshot())
	c := dialStream(t, s)
	c.subscribe("u-1", nil)
	c.expect("session.snapshot")

	// A batch recorded before the request is on the wire before its reply.
	revision := renameStreamPane(t, h, "before-reply")
	c.send(hostapi.Request{Version: 1, ID: "u-2", Identity: &h.identity, Method: "session.nope", Payload: json.RawMessage(`{}`)})
	c.expectBatch(2, revision)
	if reply := c.expect("service"); reply.Service.ID != "u-2" || reply.Service.Error == nil || reply.Service.Error.Code != "unsupported_method" {
		t.Fatal(reply.raw)
	}

	c.send(hostapi.Request{Version: 1, ID: "u-3", Identity: &h.identity, Method: "session.subscribe", Payload: json.RawMessage(`{}`)})
	if reply := c.expect("service"); reply.Service.ID != "u-3" || reply.Service.Error == nil || reply.Service.Error.Code != "invalid_request" {
		t.Fatal(reply.raw)
	}
	c.send(hostapi.Request{Version: 1, ID: "u-4", Method: "session.nope", Payload: json.RawMessage(`{}`)})
	if reply := c.expect("service"); reply.Service.ID != "u-4" || reply.Service.Error == nil || reply.Service.Error.Code != "stale_identity" {
		t.Fatal(reply.raw)
	}
}
