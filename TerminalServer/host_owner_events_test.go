package main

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
)

const ownerSecret = "private-body-output-password-value"

func ownerActivityHost(t *testing.T) *hostServices {
	t.Helper()
	a, _ := activityFixture(t)
	return &hostServices{activity: a, storage: a.storage, identity: a.identity, changed: make(chan struct{})}
}
func ownerActivityRows(t *testing.T, h *hostServices) []hostActivityRecord {
	t.Helper()
	page := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(hostActivityPage)
	data, _ := json.Marshal(page)
	if bytes.Contains(data, []byte(ownerSecret)) {
		t.Fatal("private owner input entered Activity")
	}
	if health := h.activity.health(); health.Failures != 0 {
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

func TestOwnerGitAcceptedAndFinalIgnoreViewersAndReceiptRetries(t *testing.T) {
	for _, scope := range []string{"", "connection/generation/session"} {
		t.Run(fmt.Sprintf("scope-%s", scope), func(t *testing.T) {
			h := ownerActivityHost(t)
			executor := &ownerGitExecutor{finish: make(chan struct{})}
			g := &hostGit{service: executor, leaseIdle: time.Hour, recordOwnerEvent: h.recordOwnerEvent, activityScope: scope, leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
			lease := &hostGitLease{owner: "viewer", token: "lease", touched: time.Now()}
			g.leases["/repo"] = lease
			t.Cleanup(func() {
				if lease.timer != nil {
					lease.timer.Stop()
				}
			})
			request := hostGitRequest{ID: "accepted", Owner: "viewer", OperationID: "workflow", Lease: "lease", Request: gitrepository.Request{Method: "git.run", Repository: "repo", Root: "/repo", Arguments: []string{"add", "--", ownerSecret}, StderrLimit: 1024}}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			started := ownerActivityRows(t, h)
			if len(started) != 1 || started[0].Status != "started" || started[0].Summary != "Stage files: repo · in progress" || started[0].Context.RepoPath == nil || *started[0].Context.RepoPath != "/repo" {
				t.Fatal(started)
			}
			if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
				_, err := db.Exec(`UPDATE activity_events SET attention_state='unread'`)
				return err
			}); err != nil {
				t.Fatal(err)
			}
			// Two visible readers and a repeated accepted request do not produce rows.
			for range 2 {
				_ = ownerActivityRows(t, h)
				if _, code := gitCall(g, "git.command.start", request); code != "" {
					t.Fatal(code)
				}
			}
			close(executor.finish)
			status := gitWait(t, g, request)
			if status.Result == nil || status.Result.ExitCode != 1 {
				t.Fatal(status)
			}
			receipt := hostGitRequest{ID: request.ID, Owner: request.Owner, Repository: "repo", Root: "/repo", Stream: "stderr"}
			for _, method := range []string{"git.command.status", "git.command.page", "git.command.ack", "git.command.status"} {
				if _, code := gitCall(g, method, receipt); code != "" {
					t.Fatal(method, code)
				}
			}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			rows := ownerActivityRows(t, h)
			if len(rows) != 1 || rows[0].Status != "failed" || rows[0].OccurredAt != started[0].OccurredAt || rows[0].AttentionState != "unread" || rows[0].Metadata["operation_id"] != "workflow" {
				t.Fatal(rows)
			}
			if rows[0].Metadata["transport"] != map[bool]string{true: "local", false: "ssh"}[scope == ""] {
				t.Fatal(rows)
			}
		})
	}
	for _, request := range []gitrepository.Request{{Method: "git.run", Arguments: []string{"status"}, GitHubContext: "context"}, {Method: "github.inspect", GitHubContext: "context"}, {Method: "github.http", HTTPMethod: "GET", GitHubContext: "context"}} {
		if gitOwnerMutation(request) {
			t.Fatal("read classified as mutation", request.Method)
		}
	}
}

func TestOwnerTransferCancellationAndUnconfirmedCommit(t *testing.T) {
	for _, state := range []string{"receiving", "finalizing"} {
		t.Run(state, func(t *testing.T) {
			h := ownerActivityHost(t)
			event := ownerEvent("transfer", "transfer", "ssh", "ssh.transfer", "started", map[string]any{"operation": "copy", "display_name": "archive.zip", "source_name": "Staging:/home/source/archive.zip", "destination_name": "/srv/uploads"})
			event.Context = hostActivityContext{HostAlias: activityText("Production"), CWD: activityText("/srv/uploads")}
			h.recordOwnerEvent(event)
			j := &sshUploadJob{status: sshUploadStatus{ID: "transfer", State: state, Received: 42}, cancel: func() {}, activity: &event, activityStarted: time.Now(), recordOwnerEvent: h.recordOwnerEvent}
			j.failLocked(context.Canceled)
			j.failLocked(errors.New(ownerSecret))
			j.recordOwnerOutcomeLocked()
			rows := ownerActivityRows(t, h)
			if len(rows) != 1 || rows[0].Status != "blocked" || rows[0].Metadata["bytes"] != float64(42) || rows[0].Metadata["destination_name"] != "/srv/uploads" || !strings.Contains(rows[0].Summary, "Copy file: archive.zip") || rows[0].Metadata["source_name"] != "Staging:/home/source/archive.zip" || rows[0].Context.HostAlias == nil || *rows[0].Context.HostAlias != "Production" {
				t.Fatal(rows)
			}
			expected := "cancelled"
			if state == "finalizing" {
				expected = "unconfirmed"
			}
			if rows[0].DiagnosticCode == nil || *rows[0].DiagnosticCode != expected {
				t.Fatal(rows)
			}
		})
	}
}

func TestOwnerSSHTransitionsExcludeRepeatedHelperCWD(t *testing.T) {
	h := ownerActivityHost(t)
	s := &server{host: h}
	c := &sshConnection{profile: sshProfile{DisplayName: "Production"}, snapshot: &sshConnectionSnapshot{State: sshAccepted, Resource: sshConnectionResource{ConnectionID: "connection", Generation: "generation", OperationID: "workflow"}}}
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

func TestOwnerTerminalLossPendingBeforeBindingAndRepeatedStartup(t *testing.T) {
	h := ownerActivityHost(t)
	previous := &server{id: "prior-epoch", host: h}
	previous.recordTerminalOwnerEvent(ownerSecret, "created", nil, false, hostActivityContext{CWD: activityText("/Users/test/work")})
	storage := h.storage
	storage.mu.Lock()
	binding := storage.binding
	storage.binding = nil
	storage.mu.Unlock()
	dir := t.TempDir()
	data, _ := json.Marshal([]ledgerEntry{{ID: ownerSecret}})
	if err := os.WriteFile(filepath.Join(dir, "terminals.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	s := &server{id: "new-epoch", host: h, dir: dir}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}
	if health := h.activity.health(); health.Pending != 1 {
		t.Fatal(health)
	}
	storage.mu.Lock()
	storage.binding = binding
	storage.mu.Unlock()
	if err := h.activity.storageReady(context.Background()); err != nil {
		t.Fatal(err)
	}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}
	page := activityRead(t, h.activity, "activity.history", `{"limit":100}`).(hostActivityPage)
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
	if err := storage.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec("DELETE FROM activity_events WHERE event_type='terminal.created'")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	before := h.activity.health().Failures
	s.recordTerminalOwnerEvent(ownerSecret, "lost", nil, false)
	if h.activity.health().Failures != before {
		t.Fatal("loss replay conflicted after source receipt retention")
	}
	data, _ = json.Marshal(page)
	if bytes.Contains(data, []byte(ownerSecret)) {
		t.Fatal("terminal identifier leaked")
	}
}

func TestOwnerSnippetRecordsCommittedMutationAndFailedAttempt(t *testing.T) {
	h := ownerActivityHost(t)
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec(`CREATE TABLE snippets(id TEXT PRIMARY KEY,title TEXT NOT NULL,body TEXT NOT NULL,created_at TEXT NOT NULL,updated_at TEXT NOT NULL)`)
		return err
	}); err != nil {
		t.Fatal(err)
	}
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

func TestOwnerSSHGitDispatchedInterruptedOutcomeRemainsUnconfirmed(t *testing.T) {
	for _, didStart := range []bool{false, true} {
		t.Run(fmt.Sprintf("started-%t", didStart), func(t *testing.T) {
			h := ownerActivityHost(t)
			executor := &ownerGitExecutor{finish: make(chan struct{}), interrupted: true, skipStart: !didStart}
			g := &hostGit{service: executor, leaseIdle: time.Hour, recordOwnerEvent: h.recordOwnerEvent, activityScope: "ssh/generation/session", leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
			lease := &hostGitLease{owner: "viewer", token: "lease", touched: time.Now()}
			g.leases["/repo"] = lease
			t.Cleanup(func() {
				if lease.timer != nil {
					lease.timer.Stop()
				}
			})
			request := hostGitRequest{ID: "accepted", Owner: "viewer", OperationID: "workflow", Lease: "lease", Request: gitrepository.Request{Method: "git.run", Repository: "repo", Root: "/repo", Arguments: []string{"add", "--", ownerSecret}}}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			close(executor.finish)
			_ = gitWait(t, g, request)
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			rows := ownerActivityRows(t, h)
			if len(rows) != 1 || rows[0].Status != "blocked" || rows[0].DiagnosticCode == nil || *rows[0].DiagnosticCode != "unconfirmed" || rows[0].Metadata["uncertain"] != true || rows[0].Metadata["dispatched"] != true || rows[0].Metadata["did_start"] != didStart || rows[0].Metadata["outcome"] != "unconfirmed" {
				t.Fatal(rows)
			}
		})
	}
}

func TestOwnerGitHubHTTPStatusAndUncertainOutcome(t *testing.T) {
	for _, tc := range []struct {
		result     gitrepository.Result
		status     string
		diagnostic string
	}{
		{gitrepository.Result{StatusCode: 201, Outcome: "responseReceived"}, "succeeded", ""},
		{gitrepository.Result{StatusCode: 422, Outcome: "responseReceived"}, "failed", "http_status"},
		{gitrepository.Result{StatusCode: 502, Outcome: "responseReceived"}, "failed", "http_status"},
		{gitrepository.Result{Outcome: "uncertain", Failure: "transport"}, "blocked", "unconfirmed"},
	} {
		t.Run(fmt.Sprintf("%d-%s", tc.result.StatusCode, tc.result.Outcome), func(t *testing.T) {
			h := ownerActivityHost(t)
			executor := &ownerGitExecutor{finish: make(chan struct{}), skipStart: true, result: &tc.result}
			close(executor.finish)
			g := &hostGit{service: executor, leaseIdle: time.Hour, recordOwnerEvent: h.recordOwnerEvent, leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
			lease := &hostGitLease{owner: "viewer", token: "lease", touched: time.Now()}
			g.leases["/repo"] = lease
			t.Cleanup(func() {
				if lease.timer != nil {
					lease.timer.Stop()
				}
			})
			request := hostGitRequest{ID: "http", Owner: "viewer", Lease: "lease", Request: gitrepository.Request{Method: "github.http", HTTPMethod: "POST", Repository: "repo", Root: "/repo", ResponseLimit: 1024}}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			_ = gitWait(t, g, request)
			rows := ownerActivityRows(t, h)
			diagnostic := ""
			if len(rows) == 1 && rows[0].DiagnosticCode != nil {
				diagnostic = *rows[0].DiagnosticCode
			}
			if len(rows) != 1 || rows[0].Status != tc.status || diagnostic != tc.diagnostic {
				t.Fatal(rows)
			}
		})
	}
}

func TestOwnerSSHNeverAuthenticatedAttemptCannotSucceed(t *testing.T) {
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
