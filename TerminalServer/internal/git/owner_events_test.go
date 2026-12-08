package git

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
	"ibudo-terminal-server/internal/trace"
)

func TestOwnerGitHubReadPostDoesNotLeaseOrRecordMutation(t *testing.T) {
	t.Parallel()
	for _, failure := range []string{"", "authenticationRequired"} {
		t.Run("failure-"+failure, func(t *testing.T) {
			h := ownerActivityHost(t)
			g := New()
			g.Executor.Close()
			executor := &ownerGitExecutor{finish: make(chan struct{}), skipStart: true,
				result: &gitrepository.Result{Outcome: "responseReceived", Failure: failure}}
			close(executor.finish)
			g.Executor, g.RecordOwnerEvent = executor, h.recordOwnerEvent
			request := Request{ID: "read", Owner: "viewer", Request: gitrepository.Request{
				Method: "github.http", HTTPMethod: "POST", Semantics: "read", Path: "graphql",
				Repository: "repo", Root: "/repo", ResponseLimit: 1024,
			}}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal("read required a mutation lease:", code)
			}
			status := gitWait(t, g, request)
			if status.Result.Failure != failure {
				t.Fatal("read outcome changed", status)
			}
			if rows := ownerActivityRows(t, h); len(rows) != 0 {
				t.Fatal("read created mutation activity:", rows)
			}
			request.ID, request.Request.Semantics = "mutation", "mutation"
			if _, code := gitCall(g, "git.command.start", request); code != "lease_lost" {
				t.Fatal("mutation bypassed lease:", code)
			}
		})
	}
}

func TestOwnerGitFailureDetailsReachActivityAndTrace(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, method string
		result       gitrepository.Result
		expected     map[string]any
	}{
		{"git-code", "git.run", gitrepository.Result{ExitCode: 127, Code: "start_failed"}, map[string]any{"git_method": "git.run", "git_code": "start_failed"}},
		{"github-auth", "github.http", gitrepository.Result{Outcome: "notDispatched", Failure: "authenticationRequired"}, map[string]any{"git_method": "github.http", "github_outcome": "notDispatched", "github_failure": "authenticationRequired"}},
		{"github-http", "github.http", gitrepository.Result{Outcome: "responseReceived", StatusCode: 422}, map[string]any{"github_outcome": "responseReceived", "http_status": float64(422)}},
		{"github-uncertain", "github.http", gitrepository.Result{Outcome: "uncertain", Failure: "transport"}, map[string]any{"github_outcome": "uncertain", "github_failure": "transport", "outcome": "unconfirmed"}},
		{"private-fields", "github.http", gitrepository.Result{Code: ownerSecret, Outcome: ownerSecret, Failure: ownerSecret}, map[string]any{"git_code": "other", "github_outcome": "other", "github_failure": "other"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := ownerActivityHost(t)
			h.trace = trace.New(t.TempDir(), h.identity)
			g := New()
			g.Executor.Close()
			executor := &ownerGitExecutor{finish: make(chan struct{}), skipStart: true, result: &tc.result}
			close(executor.finish)
			g.Executor, g.RecordOwnerEvent = executor, h.recordOwnerEvent
			lease := gitLease(t, g, gitrepository.Repository{Token: "repo", Root: "/repo"}, "viewer")
			t.Cleanup(func() {
				if g.leases["/repo"].timer != nil {
					g.leases["/repo"].timer.Stop()
				}
			})
			request := Request{ID: "operation", Owner: "viewer", Lease: lease, Request: gitrepository.Request{
				Method: tc.method, HTTPMethod: "POST", Semantics: "mutation", Repository: "repo", Root: "/repo", Arguments: []string{"add", "--", ownerSecret},
			}}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			_ = gitWait(t, g, request)
			rows := ownerActivityRows(t, h)
			if len(rows) != 1 {
				t.Fatal(rows)
			}
			for key, want := range tc.expected {
				if got := rows[0].Metadata[key]; got != want {
					t.Errorf("Activity %s: got %v want %v", key, got, want)
				}
			}
			data, err := os.ReadFile(h.trace.Path())
			if err != nil || strings.Contains(string(data), ownerSecret) {
				t.Fatal("trace privacy/read failure", err)
			}
			if tc.name == "private-fields" {
				lines := strings.Split(strings.TrimSpace(string(data)), "\n")
				var final trace.Record
				if err := json.Unmarshal([]byte(lines[len(lines)-1]), &final); err != nil {
					t.Fatal(err)
				}
				for key, want := range tc.expected {
					if got := final.Metadata[key]; got != want {
						t.Errorf("Trace %s: got %v want %v", key, got, want)
					}
				}
			}
		})
	}
}

func TestOwnerGitAcceptedAndFinalIgnoreViewersAndReceiptRetries(t *testing.T) {
	t.Parallel()
	for _, scope := range []string{"", "connection/generation/session"} {
		t.Run(fmt.Sprintf("scope-%s", scope), func(t *testing.T) {
			h := ownerActivityHost(t)
			executor := &ownerGitExecutor{finish: make(chan struct{})}
			g := &Service{Executor: executor, LeaseIdle: time.Hour, RecordOwnerEvent: h.recordOwnerEvent, ActivityScope: scope, leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
			lease := &hostGitLease{owner: "viewer", token: "lease", touched: time.Now()}
			g.leases["/repo"] = lease
			t.Cleanup(func() {
				if lease.timer != nil {
					lease.timer.Stop()
				}
			})
			request := Request{ID: "accepted", Owner: "viewer", OperationID: "workflow", Lease: "lease", Request: gitrepository.Request{Method: "git.run", Repository: "repo", Root: "/repo", Arguments: []string{"add", "--", ownerSecret}, StderrLimit: 1024}}
			if _, code := gitCall(g, "git.command.start", request); code != "" {
				t.Fatal(code)
			}
			started := ownerActivityRows(t, h)
			if len(started) != 1 || started[0].Status != "started" || started[0].Summary != "Stage files: repo · in progress" || started[0].Context.RepoPath == nil || *started[0].Context.RepoPath != "/repo" {
				t.Fatal(started)
			}
			if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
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
			receipt := Request{ID: request.ID, Owner: request.Owner, Repository: "repo", Root: "/repo", Stream: "stderr"}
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

func TestOwnerSSHGitDispatchedInterruptedOutcomeRemainsUnconfirmed(t *testing.T) {
	t.Parallel()
	for _, didStart := range []bool{false, true} {
		t.Run(fmt.Sprintf("started-%t", didStart), func(t *testing.T) {
			h := ownerActivityHost(t)
			executor := &ownerGitExecutor{finish: make(chan struct{}), interrupted: true, skipStart: !didStart}
			g := &Service{Executor: executor, LeaseIdle: time.Hour, RecordOwnerEvent: h.recordOwnerEvent, ActivityScope: "ssh/generation/session", leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
			lease := &hostGitLease{owner: "viewer", token: "lease", touched: time.Now()}
			g.leases["/repo"] = lease
			t.Cleanup(func() {
				if lease.timer != nil {
					lease.timer.Stop()
				}
			})
			request := Request{ID: "accepted", Owner: "viewer", OperationID: "workflow", Lease: "lease", Request: gitrepository.Request{Method: "git.run", Repository: "repo", Root: "/repo", Arguments: []string{"add", "--", ownerSecret}}}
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
	t.Parallel()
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
			g := &Service{Executor: executor, LeaseIdle: time.Hour, RecordOwnerEvent: h.recordOwnerEvent, leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
			lease := &hostGitLease{owner: "viewer", token: "lease", touched: time.Now()}
			g.leases["/repo"] = lease
			t.Cleanup(func() {
				if lease.timer != nil {
					lease.timer.Stop()
				}
			})
			request := Request{ID: "http", Owner: "viewer", Lease: "lease", Request: gitrepository.Request{Method: "github.http", HTTPMethod: "POST", Repository: "repo", Root: "/repo", ResponseLimit: 1024}}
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

const ownerSecret = "private-body-output-password-value"

type ownerGitExecutor struct {
	finish                 chan struct{}
	interrupted, skipStart bool
	result                 *gitrepository.Result
}

func (*ownerGitExecutor) ValidateBinding(string, string) bool { return true }

func (*ownerGitExecutor) Close() {}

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

// ownerRecorder stands in for the server's owner-event recording: it copies
// hostServices.recordOwnerEvent, which writes the event and then traces it.
type ownerRecorder struct {
	activity *activity.Log
	storage  *storage.Store
	identity hostapi.Identity
	trace    *trace.Trace
}

func ownerActivityHost(t *testing.T) *ownerRecorder {
	t.Helper()
	a, store, identity := activityFixture(t)
	return &ownerRecorder{activity: a, storage: store, identity: identity}
}

func (h *ownerRecorder) recordOwnerEvent(event activity.Event) {
	ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
	defer cancel()
	err := h.activity.Write(ctx, event)
	h.trace.OwnerEvent(event, err != nil)
}

func ownerActivityRows(t *testing.T, h *ownerRecorder) []activity.Record {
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

func activityFixture(t *testing.T) (*activity.Log, *storage.Store, hostapi.Identity) {
	t.Helper()
	store := storage.New(t.TempDir(), false)
	if store.StartupFailure() != nil {
		t.Fatal(store.StartupFailure())
	}
	identity := hostapi.Identity{ServerID: "owner", Epoch: "epoch"}
	return activity.New(store, identity), store, identity
}

func activityRead(t *testing.T, a *activity.Log, method, payload string) any {
	t.Helper()
	result, code := a.Execute(context.Background(), method, json.RawMessage(payload))
	if code != "" {
		t.Fatal(code)
	}
	return result
}
