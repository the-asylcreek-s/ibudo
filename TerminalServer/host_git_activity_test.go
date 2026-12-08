package main

import (
	"encoding/json"
	"os"
	"strings"
	"testing"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/trace"
)

func TestOwnerGitHubReadPostDoesNotLeaseOrRecordMutation(t *testing.T) {
	for _, failure := range []string{"", "authenticationRequired"} {
		t.Run("failure-"+failure, func(t *testing.T) {
			h := ownerActivityHost(t)
			g := newHostGit()
			g.service.Close()
			executor := &ownerGitExecutor{finish: make(chan struct{}), skipStart: true,
				result: &gitrepository.Result{Outcome: "responseReceived", Failure: failure}}
			close(executor.finish)
			g.service, g.recordOwnerEvent = executor, h.recordOwnerEvent
			request := hostGitRequest{ID: "read", Owner: "viewer", Request: gitrepository.Request{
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
			g := newHostGit()
			g.service.Close()
			executor := &ownerGitExecutor{finish: make(chan struct{}), skipStart: true, result: &tc.result}
			close(executor.finish)
			g.service, g.recordOwnerEvent = executor, h.recordOwnerEvent
			lease := gitLease(t, g, gitrepository.Repository{Token: "repo", Root: "/repo"}, "viewer")
			t.Cleanup(func() {
				if g.leases["/repo"].timer != nil {
					g.leases["/repo"].timer.Stop()
				}
			})
			request := hostGitRequest{ID: "operation", Owner: "viewer", Lease: lease, Request: gitrepository.Request{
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
