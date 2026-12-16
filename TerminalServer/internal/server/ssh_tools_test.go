package server

import (
	"context"
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/hostapi"
)

func TestSSHToolCommentAcknowledgesOnlyAfterCommittedAppend(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	const paneID = "ssh-pane"
	var fixture composerComment
	if err := json.Unmarshal([]byte(composerSSHFixture), &fixture); err != nil {
		t.Fatal(err)
	}
	resource := sshConnectionResource{
		Owner: s.host.identity, ConnectionID: "connection", Generation: fixture.Location.SourceTarget.RemoteConnectionGeneration,
		TerminalID: "ssh-connection", ProfileID: fixture.Location.LaunchIdentity["profileID"].(string), ProfileRevision: 1,
	}
	address := sshclient.ToolSessionAddress{
		RemoteCapabilitySessionID: "session", PaneContentID: resource.TerminalID, ConnectionGeneration: resource.Generation,
	}
	bridge := &sshToolBridge{address: address}
	helper := &sshHelperSession{tools: bridge}
	connection := &sshConnection{
		helper: helper,
		snapshot: &sshConnectionSnapshot{Resource: resource, State: sshConnected,
			Helper: &sshHelperSnapshot{SessionID: address.RemoteCapabilitySessionID, State: "ready"}},
	}
	s.sshConnections = map[string]*sshConnection{resource.ConnectionID: connection}
	root := "/repo"
	request := sshclient.ToolRequest{Method: "tool.nvim.comment", CWD: &root, RegistrationGeneration: 7,
		RegistrationID: "registration", CapabilityID: "capability"}
	request.Address.SessionAddress = address
	request.Address.ToolKind, request.Address.ToolInstanceID, request.Address.ToolGeneration = "nvim", "editor", 3
	request.Comment = &hosttools.Comment{CommentID: "original", Path: "/repo/file", StartLine: 1, EndLine: 1,
		SelectedText: "text", CommentText: "note"}
	submit := func(wantCode string, wantCount int) {
		t.Helper()
		payload, err := json.Marshal(request)
		if err != nil {
			t.Fatal(err)
		}
		frame := sshclient.Frame{Channel: sshclient.RemoteToolChannel, RequestID: "request", MessageKind: "request", Payload: payload}
		replied := false
		err = bridge.replyToEditorRequest(frame, func(request sshclient.ToolRequest) string {
			return s.appendSSHToolComment(connection, helper, request)
		}, func(id, code string) error {
			replied = true
			if id != "request" || code != wantCode {
				t.Errorf("reply = (%s, %s), want (request, %s)", id, code, wantCode)
			}
			comments := listToolComments(t, s, "tab")
			if len(comments) != wantCount {
				t.Fatalf("at reply: got %d comments, want %d", len(comments), wantCount)
			}
			if wantCount == 1 {
				location := comments[0].Location
				if comments[0].ID != "original" || location.Kind != "ssh" || location.SourcePaneContentID != paneID ||
					location.RootPath != root || location.SourceTarget.PaneContentID != paneID ||
					location.SourceTarget.RemoteTool["paneContentID"] != paneID ||
					*location.SourceTarget.RegistrationGeneration != request.RegistrationGeneration {
					t.Fatalf("wrong SSH source: %+v", comments[0])
				}
			}
			return nil
		})
		if err != nil || !replied {
			t.Fatalf("missing reply: %v", err)
		}
	}
	submit("stale_tool_context", 0)
	panePayload, err := json.Marshal(map[string]any{"sshTerminalContext": map[string]any{
		"serverResource": resource, "launchIdentity": fixture.Location.LaunchIdentity,
	}})
	if err != nil {
		t.Fatal(err)
	}
	sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES (?, 'tab',0,'sshTerminal',?,'now')", paneID, string(panePayload))
	submit("", 1)
	submit("", 1)
	request.Comment.CommentText = "changed"
	submit("id_conflict", 1)
	connection.helper = &sshHelperSession{}
	submit("stale_tool_identity", 1)
}

func TestSSHToolReadKeepsSnapshotUntilReplaced(t *testing.T) {
	t.Parallel()
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "terminal", ConnectionGeneration: "generation"}
	bridge := &sshToolBridge{address: address}
	defer bridge.close()
	accept := func(revision int) {
		t.Helper()
		payload, _ := json.Marshal(map[string]any{"method": "tool.snapshot", "address": address, "revision": revision, "registrations": []any{}})
		frame := sshclient.Frame{Channel: sshclient.RemoteToolChannel, MessageKind: "event", Payload: payload}
		if _, err := bridge.acceptSnapshot(frame); err != nil {
			t.Fatal(err)
		}
	}
	revision := func() uint64 {
		t.Helper()
		read, code := bridge.read()
		if code != "" || read.Snapshot == nil {
			t.Fatalf("read = %+v, %q", read, code)
		}
		return read.Snapshot.Revision
	}
	accept(1)
	if revision() != 1 || revision() != 1 {
		t.Fatal("a read changed or dropped the snapshot")
	}
	accept(1)
	accept(3)
	accept(2)
	if got := revision(); got != 3 {
		t.Fatalf("revision %d, want the newest, 3", got)
	}
}

func sshToolSnapshotFrame(t *testing.T, address sshclient.ToolSessionAddress, revision int) sshclient.Frame {
	t.Helper()
	payload, err := json.Marshal(map[string]any{"method": "tool.snapshot", "address": address, "revision": revision, "registrations": []any{}})
	if err != nil {
		t.Fatal(err)
	}
	return sshclient.Frame{Channel: sshclient.RemoteToolChannel, MessageKind: "event", Payload: payload}
}

func requireHostWaitResult(t *testing.T, reply hostapi.Response, revision uint64, result string) {
	t.Helper()
	if reply.Error != nil || reply.Revision != revision || string(reply.Result) != result {
		t.Fatalf("want revision %d and result %s, got %+v (%s)", revision, result, reply, reply.Result)
	}
}

// A tool snapshot moves only its terminal's tools stamp: no host revision, no sshConnections wake.
func TestSSHToolSnapshotWakesOnlyItsTerminal(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	h := s.host
	h.waitTimeout = 100 * time.Millisecond
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "ssh-x", ConnectionGeneration: "generation"}
	bridge := &sshToolBridge{address: address}
	defer bridge.close()
	before := h.currentRevision()
	wait := func(payload string) (func(), <-chan hostapi.Response) {
		return startHostWait(t, h, fmt.Sprintf(payload, before))
	}
	awaitX, x := wait(`{"after":%d,"domains":["tools"],"toolsTerminals":[{"terminalID":"ssh-x","after":0}]}`)
	awaitY, y := wait(`{"after":%d,"domains":["tools"],"toolsTerminals":[{"terminalID":"ssh-y","after":0}]}`)
	awaitConnections, connections := wait(`{"after":%d,"domains":["sshConnections"]}`)
	awaitX()
	awaitY()
	awaitConnections()

	if err := bridge.accept(s, nil, nil, sshToolSnapshotFrame(t, address, 1)); err != nil {
		t.Fatal(err)
	}
	requireHostWaitResult(t, <-x, before, `{"toolsTerminalIDs":["ssh-x"]}`)
	requireHostWaitResult(t, <-y, before, `{"toolsTerminalIDs":[]}`)
	requireHostWaitResult(t, <-connections, before, `{}`)
	if got := h.currentRevision(); got != before {
		t.Fatalf("host revision moved from %d to %d", before, got)
	}
}

func TestSSHToolStaleSnapshotDoesNotStamp(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	h := s.host
	h.waitTimeout = 20 * time.Millisecond
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "ssh-x", ConnectionGeneration: "generation"}
	bridge := &sshToolBridge{address: address}
	defer bridge.close()
	for _, revision := range []int{2, 1} {
		if err := bridge.accept(s, nil, nil, sshToolSnapshotFrame(t, address, revision)); err != nil {
			t.Fatal(err)
		}
	}
	if got := h.currentToolsRevision(); got != 1 {
		t.Fatalf("tools revision %d, want 1: the stale snapshot stamped", got)
	}
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsTerminals":[{"terminalID":"ssh-x","after":1}]}`)
	awaitWait()
	requireHostWaitResult(t, <-reply, 0, `{"toolsTerminalIDs":[]}`)
}

func TestSSHToolsReadCarriesToolsRevision(t *testing.T) {
	t.Parallel()
	s := composerServer(t)
	s.host.owner = s
	id := func() string {
		value, err := hostapi.NewUUID()
		if err != nil {
			t.Fatal(err)
		}
		return value
	}
	connectionID, generation, sessionID := id(), id(), id()
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: sessionID, PaneContentID: "ssh-" + connectionID, ConnectionGeneration: generation}
	bridge := &sshToolBridge{address: address}
	defer bridge.close()
	s.sshConnections = map[string]*sshConnection{connectionID: {
		helper: &sshHelperSession{tools: bridge, primary: &sshclient.Client{}, filesystem: &sshFilesystem{}},
		snapshot: &sshConnectionSnapshot{
			Resource: sshConnectionResource{ConnectionID: connectionID, Generation: generation, TerminalID: address.PaneContentID},
			State:    sshConnected, Helper: &sshHelperSnapshot{SessionID: sessionID, State: "ready"},
		},
	}}
	if err := bridge.accept(s, nil, nil, sshToolSnapshotFrame(t, address, 1)); err != nil {
		t.Fatal(err)
	}
	payload := fmt.Sprintf(`{"connectionID":%q,"generation":%q,"sessionID":%q}`, connectionID, generation, sessionID)
	reply := s.host.execute(context.Background(), hostapi.Request{
		Version: 1, ID: "read", Identity: &s.host.identity, Method: "ssh.tools.read", Payload: json.RawMessage(payload),
	})
	var result struct {
		Snapshot      *sshclient.ToolSnapshot `json:"snapshot"`
		ToolsRevision uint64                  `json:"toolsRevision"`
	}
	if reply.Error != nil || json.Unmarshal(reply.Result, &result) != nil || result.Snapshot == nil || result.ToolsRevision != 1 {
		t.Fatalf("read = %+v (%s)", reply, reply.Result)
	}
}
