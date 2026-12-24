package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/gitrepository"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

const ownerSecret = "private-body-output-password-value"

func ownerActivityHost(t *testing.T) *hostServices {
	t.Helper()
	a, store, identity := activityFixture(t)
	return &hostServices{activity: a, storage: store, identity: identity, changed: make(chan struct{})}
}
func ownerActivityRows(t *testing.T, h *hostServices) []activity.Record {
	t.Helper()
	page := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(activity.Page)
	data, _ := json.Marshal(page)
	if bytes.Contains(data, []byte(ownerSecret)) {
		t.Fatal("private owner input entered Activity")
	}
	if health := h.activity.Health(); health.Failures != 0 {
		t.Fatalf("recording failure: %+v", health)
	}
	return page.Events
}

type ownerGitExecutor struct {
	finish                 chan struct{}
	interrupted, skipStart bool
	result                 *gitrepository.Result
}

func (*ownerGitExecutor) ValidateBinding(string, string) bool { return true }
func (*ownerGitExecutor) Close()                              {}
func (e *ownerGitExecutor) Execute(ctx context.Context, r gitrepository.Request, input *os.File, emit func(gitrepository.Event) error) gitrepository.Result {
	_ = emit(gitrepository.Event{Kind: "dispatched"})
	if !e.skipStart {
		_ = emit(gitrepository.Event{Kind: "started"})
	}
	select {
	case <-ctx.Done():
		return gitrepository.Result{DidStart: true, Cancelled: true, ExitCode: 1}
	case <-e.finish:
	}
	if e.interrupted {
		return gitrepository.Result{DidStart: !e.skipStart, ExitCode: 1, Code: "interrupted"}
	}
	if e.result != nil {
		return *e.result
	}
	_ = emit(gitrepository.Event{Kind: "stderr", Data: []byte(ownerSecret)})
	return gitrepository.Result{DidStart: true, ExitCode: 1, Code: ownerSecret}
}

func TestOwnerTransferCancellationAndUnconfirmedCommit(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		state        string
		byUser       bool
		status, code string
	}{
		"user cancel":     {"receiving", true, "blocked", "cancelled"},
		"idle or lost":    {"receiving", false, "failed", "transfer_failed"},
		"while finishing": {"finalizing", true, "blocked", "unconfirmed"},
	} {
		t.Run(name, func(t *testing.T) {
			h := ownerActivityHost(t)
			event := activity.OwnerEvent("transfer", "transfer", "ssh", "ssh.transfer", "started", map[string]any{"operation": "copy", "display_name": "archive.zip", "source_name": "Staging:/home/source/archive.zip", "destination_name": "/srv/uploads"})
			event.Context = activity.Context{HostAlias: activity.Text("Production"), CWD: activity.Text("/srv/uploads")}
			h.recordOwnerEvent(event)
			j := &sshUploadJob{status: sshUploadStatus{ID: "transfer", State: test.state, Received: 42}, activityCancelled: test.byUser, cancel: func() {}, activity: &event, activityStarted: time.Now(), recordOwnerEvent: h.recordOwnerEvent}
			j.failLocked(context.Canceled)
			j.failLocked(errors.New(ownerSecret))
			j.recordOwnerOutcomeLocked()
			rows := ownerActivityRows(t, h)
			if len(rows) != 1 || rows[0].Status != test.status || rows[0].Metadata["bytes"] != float64(42) || rows[0].Metadata["destination_name"] != "/srv/uploads" || !strings.Contains(rows[0].Summary, "Copy file: archive.zip") || rows[0].Metadata["source_name"] != "Staging:/home/source/archive.zip" || rows[0].Context.HostAlias == nil || *rows[0].Context.HostAlias != "Production" {
				t.Fatal(rows)
			}
			if rows[0].DiagnosticCode == nil || *rows[0].DiagnosticCode != test.code {
				t.Fatal(rows)
			}
		})
	}
}

func TestOwnerSSHTransitionsExcludeRepeatedHelperCWD(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	s := &server{host: h}
	c := &sshConnection{profile: sshprofile.Profile{DisplayName: "Production"}, snapshot: &sshConnectionSnapshot{State: sshAccepted, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", OperationID: "workflow"}}}
	s.recordSSHConnectionOwnerEvent(c)
	s.recordSSHConnectionOwnerEvent(c)
	c.snapshot.State = sshConnected
	s.recordSSHConnectionOwnerEvent(c)
	helper := &sshHelperSession{}
	c.helper = helper
	snapshot := sshHelperSnapshot{Generation: "helper-generation", State: "ready", CWD: &sshclient.CWDEvent{}}
	s.publishSSHHelper(c, helper, snapshot)
	s.publishSSHHelper(c, helper, snapshot)
	s.failSSHHelper(c, helper, snapshot)
	s.failSSHHelper(c, helper, snapshot)
	rows := ownerActivityRows(t, h)
	if len(rows) != 3 {
		t.Fatal(rows)
	}
	count := map[string]int{}
	for _, row := range rows {
		count[row.EventType]++
		if row.Context.HostAlias == nil || *row.Context.HostAlias != "Production" || !strings.Contains(row.Summary, "Production") {
			t.Fatal("SSH owner lost its host", row)
		}
	}
	if count["ssh.connection.connected"] != 1 || count["ssh.helper.ready"] != 1 || count["ssh.helper.unavailable"] != 1 {
		t.Fatal(count)
	}
}

func TestOwnerTerminalLossRecordedOnceAcrossRepeatedStartup(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	previous := &server{id: "prior-epoch", host: h}
	previous.recordTerminalOwnerEvent(ownerSecret, "created", nil, false, activity.Context{CWD: activity.Text("/Users/test/work")})

	dir := t.TempDir()
	data, _ := json.Marshal([]ledgerEntry{{ID: ownerSecret}})
	if err := os.WriteFile(filepath.Join(dir, "terminals.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	s := &server{id: "new-epoch", host: h, dir: dir}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}

	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(activity.Page)
	if len(page.Events) != 2 {
		t.Fatal(page)
	}
	foundLost := false
	for _, row := range page.Events {
		if row.EventType == "terminal.lost" {
			foundLost = true
			if row.Context.CWD == nil || *row.Context.CWD != "/Users/test/work" || !strings.Contains(row.Summary, "work") {
				t.Fatal("lost terminal context was not recovered after binding", row)
			}
		}
	}
	if !foundLost {
		t.Fatal("missing lost terminal event")
	}
	// Retention can remove the original creation row after loss is recorded.
	// A replay still recovers the already recorded context and remains a no-op.
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec("DELETE FROM activity_events WHERE event_type='terminal.created'")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	before := h.activity.Health().Failures
	s.recordTerminalOwnerEvent(ownerSecret, "lost", nil, false)
	if h.activity.Health().Failures != before {
		t.Fatal("loss replay conflicted after source receipt retention")
	}
	data, _ = json.Marshal(page)
	if bytes.Contains(data, []byte(ownerSecret)) {
		t.Fatal("terminal identifier leaked")
	}
}

func TestOwnerSnippetRecordsCommittedMutationAndFailedAttempt(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	input := `{"id":"id","title":"Deploy preview","body":"` + ownerSecret + `"}`
	if _, code := h.writeSnippetOperation(context.Background(), "create", strings.NewReader(input), io.Discard, "exchange"); code != "" {
		t.Fatal(code)
	}
	for index, method := range []string{"read", "delete", "delete"} {
		if _, code := h.writeSnippetOperation(context.Background(), method, strings.NewReader(`{"id":"id"}`), io.Discard, fmt.Sprintf("exchange-%s-%d", method, index)); code != "" {
			t.Fatal(code)
		}
	}
	rows := ownerActivityRows(t, h)
	if len(rows) != 3 {
		t.Fatal(rows)
	}
	for _, row := range rows {
		if row.Category != "system" {
			t.Fatal(row)
		}
	}
	if _, code := h.writeSnippetOperation(context.Background(), "create", strings.NewReader(input), snippetFailWriter{}, "rollback"); code != "storage_unavailable" {
		t.Fatal(code)
	}
	rows = ownerActivityRows(t, h)
	if len(rows) != 4 || rows[0].Status != "failed" || !strings.Contains(rows[0].Summary, "Deploy preview") {
		t.Fatalf("rollback must record failure, never success: %+v", rows)
	}
}

func TestOwnerSSHNeverAuthenticatedAttemptCannotSucceed(t *testing.T) {
	t.Parallel()
	for _, initial := range []sshConnectionState{sshAccepted, sshAuthenticating} {
		for _, code := range []int{0, 1} {
			t.Run(fmt.Sprintf("%s-exit-%d", initial, code), func(t *testing.T) {
				h := ownerActivityHost(t)
				c := &sshConnection{snapshot: &sshConnectionSnapshot{State: sshAccepted, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", OperationID: "workflow", TerminalID: "terminal"}}}
				s := &server{host: h, sshConnections: map[string]*sshConnection{"connection": c}}
				s.recordSSHConnectionOwnerEvent(c)
				c.snapshot.State = initial
				s.recordSSHConnectionOwnerEvent(c)
				s.sshTerminalExitedLocked(&terminal{id: "terminal", managed: &managedTerminalReference{ConnectionID: "connection", Generation: "generation"}}, code)
				rows := ownerActivityRows(t, h)
				expected := "blocked"
				if code != 0 {
					expected = "failed"
				}
				if len(rows) != 1 || rows[0].Status != expected || rows[0].Metadata["exit_code"] != float64(code) {
					t.Fatal(rows)
				}
			})
		}
	}
	h := ownerActivityHost(t)
	c := &sshConnection{snapshot: &sshConnectionSnapshot{State: sshAccepted, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", OperationID: "workflow"}}}
	s := &server{host: h}
	s.recordSSHConnectionOwnerEvent(c)
	c.snapshot.State = sshAuthenticating
	s.recordSSHConnectionOwnerEvent(c)
	c.snapshot.State = sshDisconnecting
	s.recordSSHConnectionOwnerEvent(c)
	c.snapshot.State = sshDisconnected
	s.recordSSHConnectionOwnerEvent(c)
	rows := ownerActivityRows(t, h)
	if len(rows) != 1 || rows[0].Status != "blocked" || rows[0].DiagnosticCode == nil || *rows[0].DiagnosticCode != "cancelled" {
		t.Fatal(rows)
	}
}

func TestManagedCloseHelperActivityPreservesUnexpectedLoss(t *testing.T) {
	t.Parallel()
	for _, requested := range []bool{false, true} {
		t.Run(fmt.Sprint(requested), func(t *testing.T) {
			h := ownerActivityHost(t)
			c := &sshConnection{snapshot: &sshConnectionSnapshot{State: sshConnected, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", TerminalID: "terminal"}, Helper: &sshHelperSnapshot{Generation: "helper", SessionID: "session", State: "ready"}}}
			s := &server{host: h, sshConnections: map[string]*sshConnection{"connection": c}}
			s.recordSSHConnectionOwnerEvent(c)
			if requested {
				c.snapshot.State = sshDisconnecting
				c.snapshot.Closed = true
			}
			term := &terminal{id: "terminal", managed: &managedTerminalReference{ConnectionID: "connection", Generation: "generation"}}
			code := 130
			s.recordTerminalOwnerEvent(term.id, "exited", &code, requested)
			s.sshTerminalExitedLocked(term, code)
			found := false
			for _, row := range ownerActivityRows(t, h) {
				if row.Category == "terminal" {
					expected := "failed"
					if requested {
						expected = "succeeded"
					}
					if row.Status != expected {
						t.Fatalf("terminal classification: %+v", row)
					}
				}
				if row.Category != "remote_helper" {
					continue
				}
				found = true
				if requested && (row.Status != "succeeded" || row.EventType != "ssh.helper.ended") {
					t.Fatalf("intentional close: %+v", row)
				}
				if !requested && (row.Status != "failed" || row.DiagnosticCode == nil || *row.DiagnosticCode != "helper_unavailable") {
					t.Fatalf("unexpected loss: %+v", row)
				}
			}
			if !found {
				t.Fatal("missing helper outcome")
			}
		})
	}
}

func TestOwnerTerminalExitClassifiesAppCloseAsSucceeded(t *testing.T) {
	t.Parallel()
	for _, closedByApp := range []bool{true, false} {
		t.Run(fmt.Sprint(closedByApp), func(t *testing.T) {
			s := testServer(t)
			h := ownerActivityHost(t)
			s.host = h
			client := connectTest(t, s)
			env := map[string]string{"HOME": filepath.Join(s.dir, "shell-home"), "PATH": "/usr/bin:/bin", "PS1": "ready> "}
			client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "pane", Cols: 80, Rows: 24, Environment: env})
			client.kind(t, "snapshot")
			if closedByApp {
				client.send(t, request{Op: "terminate"})
			} else {
				client.send(t, request{Op: "input", Data: []byte("exit 3\r")})
			}
			client.kind(t, "exited")
			expected := map[bool]string{true: "succeeded", false: "failed"}[closedByApp]
			for deadline := time.Now().Add(3 * time.Second); ; {
				for _, row := range ownerActivityRows(t, h) {
					if row.EventType == "terminal.exited" {
						if row.Status != expected || row.Context.CWD == nil || *row.Context.CWD == "" || !strings.Contains(row.Summary, "Terminal exited:") {
							t.Fatalf("terminal exit classification: %+v", row)
						}
						return
					}
				}
				if time.Now().After(deadline) {
					t.Fatal("missing terminal exit activity")
				}
				time.Sleep(10 * time.Millisecond)
			}
		})
	}
}

func TestOwnerEventInvalidatesActivity(t *testing.T) {
	t.Parallel()
	h := ownerActivityHost(t)
	h.activity.Committed = func() { h.invalidate(hostapi.DomainActivity) }
	s := &server{host: h, id: "owner-event-epoch"}
	after, _, _ := h.changeWaitState(0, []hostapi.Domain{hostapi.DomainActivity})
	code := 0
	s.recordTerminalOwnerEvent("terminal", "exited", &code, false)
	if _, _, relevant := h.changeWaitState(after, []hostapi.Domain{hostapi.DomainActivity}); !relevant {
		t.Fatal("owner event did not invalidate Activity")
	}
}
