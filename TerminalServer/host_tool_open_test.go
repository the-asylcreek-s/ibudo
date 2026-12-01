package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"
)

func waitForToolOpen(t *testing.T, s *server, tabID string) toolOpenClaim {
	t.Helper()
	response := composerRPC(t, s, "tools.open.claim", fmt.Sprintf(`{"workspaceTabIDs":[%q]}`, tabID))
	var claim toolOpenClaim
	if response.Error != nil || json.Unmarshal(response.Result, &claim) != nil || claim.Request == nil || claim.Token == "" {
		t.Fatalf("invalid claim: %+v %s", response.Error, response.Result)
	}
	return claim
}

func replyToToolOpen(t *testing.T, s *server, claim toolOpenClaim, token, failure string) hostResponse {
	t.Helper()
	return composerRPC(t, s, "tools.open.reply",
		fmt.Sprintf(`{"id":%q,"claimToken":%q,"failure":%q}`, claim.Request.ID, token, failure))
}

func TestToolOpenFramedClaimIsExclusiveAndTabScoped(t *testing.T) {
	s := composerServer(t)
	entry := s.host.toolOpens.enqueue(toolOpenRequest{TabID: "tab", PaneID: "pane", Path: "/repo/file"}, nil)
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()
	if wrong := s.host.toolOpens.claim(ctx, []string{"other"}); wrong.Request != nil {
		t.Fatal("a different tab claimed the request", wrong)
	}

	winner := waitForToolOpen(t, s, "tab")
	if remaining := time.Until(entry.expires).Milliseconds(); winner.ExpiresInMS <= 0 || winner.ExpiresInMS < remaining {
		t.Fatalf("wrong claim validity: %dms, %dms remaining", winner.ExpiresInMS, remaining)
	}
	ctx, stop := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer stop()
	if second := s.host.toolOpens.claim(ctx, []string{"tab"}); second.Request != nil {
		t.Fatal("a second app claimed the request", second)
	}
	requireComposerCode(t, replyToToolOpen(t, s, winner, "wrong-token", ""), "stale_tool_open_claim")
	if response := replyToToolOpen(t, s, winner, winner.Token, "pane disappeared"); response.Error != nil {
		t.Fatal(response.Error)
	}
	if got := s.host.toolOpens.await(entry); got != "pane disappeared" {
		t.Fatal("wrong failure", got)
	}
	requireComposerCode(t, replyToToolOpen(t, s, winner, winner.Token, ""), "stale_tool_open_claim")
}

func TestToolOpenUnclaimedTimeoutAndWakeup(t *testing.T) {
	var queue toolOpenQueue
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	done := make(chan toolOpenClaim, 1)
	go func() { done <- queue.claim(ctx, []string{"tab"}) }()
	entry := queue.enqueue(toolOpenRequest{TabID: "tab"}, nil)
	claim := <-done
	if claim.Request == nil || !queue.reply(claim.Request.ID, claim.Token, "") || queue.await(entry) != "" {
		t.Fatal("waiting claimer did not complete the request", claim)
	}

	entry = queue.enqueue(toolOpenRequest{TabID: "absent"}, nil)
	if got := queue.await(entry); got != "no Ibudo app is showing this tab" {
		t.Fatal("wrong no-app failure", got)
	}
}

func TestHostToolOpenUsesHelperAndCommittedTab(t *testing.T) {
	s, home := hostToolFixture(t)
	seedCommentTabs(t, s.host)
	const id = "open-editor"
	launch := sessionCleanupRequest(id)
	launch.HostDefaults, launch.Command, launch.CWD = true, nil, home
	terminal, err := s.get(launch, 80, 24)
	if err != nil || terminal.tools == nil {
		t.Fatalf("start owner tools: %v", err)
	}
	report := func(request hosttools.Request) (string, error) {
		data, err := json.Marshal(request)
		if err != nil {
			return "", err
		}
		helper := exec.Command(filepath.Join(home, ".ibudo", "tool-helper"), "internal-tool-report")
		helper.Env = append(helper.Environ(), terminal.tools.Environment()...)
		helper.Stdin = strings.NewReader(string(data))
		output, err := helper.CombinedOutput()
		if err != nil {
			err = fmt.Errorf("%w: %s", err, output)
		}
		return string(output), err
	}
	file := filepath.Join(home, "to-open.txt")
	register := hosttools.Request{Method: "tool.register", CurrentFile: &file, CWD: &home,
		ProcessID: terminal.pid, RPCPath: filepath.Join(home, "nvim.sock")}
	register.Address.ToolKind, register.Address.ToolInstanceID, register.Address.ToolGeneration = "nvim", "editor", 1
	raw, err := report(register)
	var registered hosttools.Registration
	if err != nil || json.Unmarshal([]byte(raw), &registered) != nil {
		t.Fatalf("register: %v: %s", err, raw)
	}
	request := toolAction(hosttools.OpenInIbudoMethod, registered)
	request.Sequence, request.AbsoluteRemotePath = 1, file
	if _, err := report(request); err == nil || !strings.Contains(err.Error(), "stale_tool_context") {
		t.Fatal("accepted uncommitted source pane", err)
	}
	if code := s.openHostToolFile("stale-pty", terminal.tools, request); code != "stale_tool_identity" {
		t.Fatal("accepted stale PTY", code)
	}
	sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES (?, 'other',0,'terminal','{}','now')", id)
	request.Sequence++
	ack := make(chan error, 1)
	go func() {
		output, err := report(request)
		if err == nil && !strings.Contains(output, `"status":"ok"`) {
			err = fmt.Errorf("unexpected ack: %s", output)
		}
		ack <- err
	}()
	claim := waitForToolOpen(t, s, "other")
	if claim.Request.PaneID != id || claim.Request.Path != file || claim.Request.Root != home {
		t.Fatal(claim.Request)
	}
	if response := replyToToolOpen(t, s, claim, claim.Token, ""); response.Error != nil {
		t.Fatal(response.Error)
	}
	if err := <-ack; err != nil {
		t.Fatal(err)
	}
	request.Sequence++
	if _, err := report(request); err == nil || !strings.Contains(err.Error(), "no Ibudo app is showing this tab") {
		t.Fatal("no-app error did not reach the helper", err)
	}
}

func TestToolOpenFromManagedSSHClaimsTheCommittedPane(t *testing.T) {
	s := composerServer(t)
	resource := sshConnectionResource{
		Owner: s.host.identity, ConnectionID: "connection", Generation: "generation",
		TerminalID: "ssh-process", ProfileID: "profile", ProfileRevision: 1,
	}
	address := sshclient.ToolSessionAddress{
		RemoteCapabilitySessionID: "ssh-session", PaneContentID: resource.TerminalID, ConnectionGeneration: resource.Generation,
	}
	bridge := &sshToolBridge{address: address}
	helper := &sshHelperSession{tools: bridge}
	connection := &sshConnection{
		helper: helper, snapshot: &sshConnectionSnapshot{
			Resource: resource, State: sshConnected,
			Helper: &sshHelperSnapshot{SessionID: address.RemoteCapabilitySessionID, State: "ready"},
		},
	}
	s.sshConnections = map[string]*sshConnection{resource.ConnectionID: connection}
	panePayload, err := json.Marshal(map[string]any{"sshTerminalContext": map[string]any{
		"serverResource": resource, "launchIdentity": map[string]string{"kind": "profile"},
	}})
	if err != nil {
		t.Fatal(err)
	}
	sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES ('view-pane','other',0,'sshTerminal',?,'now')", string(panePayload))
	root := "/remote"
	request := sshclient.ToolRequest{
		Method: sshclient.ToolOpenInIbudoMethod, CWD: &root, AbsoluteRemotePath: "/remote/file",
		RegistrationGeneration: 1, RegistrationID: "registration", CapabilityID: "capability", Sequence: 1,
	}
	request.Address.SessionAddress = address
	request.Address.ToolKind, request.Address.ToolInstanceID, request.Address.ToolGeneration = "nvim", "editor", 1
	payload, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	ack := make(chan string, 1)
	frame := sshclient.Frame{Channel: sshclient.RemoteToolChannel, RequestID: "request", MessageKind: "request", Payload: payload}
	if err := bridge.replyToEditorRequest(frame, func(request sshclient.ToolRequest) string {
		return s.openSSHToolFile(connection, helper, request)
	}, func(_ string, code string) error {
		ack <- code
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	claim := waitForToolOpen(t, s, "other")
	open := claim.Request
	if open.PaneID != "view-pane" || open.SSH == nil || *open.SSH != resource || open.SessionID != address.RemoteCapabilitySessionID {
		t.Fatalf("wrong SSH target: %+v", open)
	}
	if response := replyToToolOpen(t, s, claim, claim.Token, ""); response.Error != nil {
		t.Fatal(response.Error)
	}
	if code := <-ack; code != "" {
		t.Fatal(code)
	}
}

func TestHostToolOpenRejectsSourceThatChangedWhileQueued(t *testing.T) {
	for _, change := range []string{"moved", "exited"} {
		t.Run(change, func(t *testing.T) {
			s, home := hostToolFixture(t)
			seedCommentTabs(t, s.host)
			const id = "queued-editor"
			launch := sessionCleanupRequest(id)
			launch.HostDefaults, launch.Command, launch.CWD = true, nil, home
			terminal, err := s.get(launch, 80, 24)
			if err != nil || terminal.tools == nil {
				t.Fatalf("start owner tools: %v", err)
			}
			sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES (?, 'other',0,'terminal','{}','now')", id)

			q := &s.host.toolOpens
			q.changed = make(chan struct{})
			queued := q.changed
			result := make(chan string, 1)
			go func() {
				result <- s.openHostToolFile(id, terminal.tools, hosttools.Request{
					AbsoluteRemotePath: filepath.Join(home, "file"),
				})
			}()
			select {
			case <-queued:
			case code := <-result:
				t.Fatalf("open did not enqueue: %s", code)
			case <-time.After(time.Second):
				t.Fatal("open did not enqueue")
			}

			want := "stale_tool_context"
			if change == "moved" {
				sessionSQL(t, s.host, "UPDATE session_pane_tabs SET workspace_tab_id = 'tab' WHERE id = ?", id)
			} else {
				if err := terminal.cmd.Process.Kill(); err != nil {
					t.Fatal(err)
				}
				for deadline := time.Now().Add(time.Second); ; {
					terminal.mu.Lock()
					exited := terminal.exited
					terminal.mu.Unlock()
					if exited {
						break
					}
					if time.Now().After(deadline) {
						t.Fatal("source PTY did not exit")
					}
					time.Sleep(time.Millisecond)
				}
				want = "stale_tool_identity"
			}
			ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
			defer cancel()
			if got := q.claim(ctx, []string{"other", "tab"}); got.Request != nil {
				t.Fatalf("claimed an open after the source %s: %+v", change, got.Request)
			}
			select {
			case got := <-result:
				if got != want {
					t.Fatalf("got %q, want %q", got, want)
				}
			case <-time.After(time.Second):
				t.Fatal("source did not receive an immediate failure")
			}
		})
	}
}
