package server

import (
	"encoding/json"
	"testing"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"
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
		RegistrationID: "registration", CapabilityID: "capability", Sequence: 1}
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
		request.Sequence++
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

func TestSSHToolReadPreservesOriginalSnapshotFreshness(t *testing.T) {
	t.Parallel()
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "terminal", ConnectionGeneration: "generation"}
	bridge := &sshToolBridge{address: address}
	defer bridge.close()
	payload, _ := json.Marshal(map[string]any{"method": "tool.snapshot", "address": address, "revision": 1, "registrations": []any{}})
	frame := sshclient.Frame{Channel: sshclient.RemoteToolChannel, MessageKind: "event", Payload: payload}
	if err := bridge.acceptSnapshot(frame); err != nil {
		t.Fatal(err)
	}
	original := time.Now().Add(-20 * time.Second)
	bridge.mu.Lock()
	bridge.receivedAt = original
	bridge.mu.Unlock()
	if err := bridge.acceptSnapshot(frame); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		read, code := bridge.read()
		if code != "" || read.SnapshotReceivedAt == nil || *read.SnapshotReceivedAt != original.UnixMilli() || read.SnapshotAgeMilliseconds == nil || *read.SnapshotAgeMilliseconds < 20000 {
			t.Fatal("cached snapshot revived by replay or read", read, code)
		}
	}
}
