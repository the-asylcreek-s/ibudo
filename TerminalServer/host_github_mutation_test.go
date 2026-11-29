package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"slices"
	"strings"
	"testing"
)

func TestHostGitHubMutationRPCs(t *testing.T) {
	g, repo := gitFixture(t)
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.git = g
	for _, direct := range []bool{false, true} {
		ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: direct})
		r := hostRequest{Version: 1, ID: "request", Identity: &h.identity, Method: "server.info"}
		reply := h.execute(ctx, r)
		var info hostInfo
		if json.Unmarshal(reply.Result, &info) != nil || !slices.Contains(info.Methods, "github.mutation.begin") {
			t.Errorf("direct=%t: mutation capability missing", direct)
		}
		r.Method = "github.mutation.begin"
		r.Payload, _ = json.Marshal(map[string]any{"operationID": "fixture", "root": repo.Root, "repository": "unbound", "kind": "close", "number": 1, "expectedHost": "github.com", "expectedRepository": "test/base",
			"close": githubCloseInput{BaseRef: "refs/heads/main", HeadRepository: "test/base", Head: githubMutationRef{"refs/heads/topic", strings.Repeat("a", 40)}}})
		if reply = h.execute(ctx, r); reply.Error == nil || reply.Error.Code != "invalid_repository" {
			t.Errorf("direct=%t unbound mutation: %+v", direct, reply.Error)
		}
	}
}

func TestGitHubMutationMergeBeginTiming(t *testing.T) {
	f := newGitHubWorkflowFixture(t)
	f.transport = func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/graphql" {
			return fixtureHTTP(http.StatusOK, f.fixturePR("OPEN"))
		}
		return fixtureHTTP(http.StatusForbidden, "{}")
	}
	h, repo := f.host("epoch", false)
	h.trace = newHostTrace(f.state, h.identity)
	scope := githubMutationScope{Root: repo.Root, Repository: repo.Token, OperationID: "00000000-0000-4000-8000-000000000309"}
	input := githubMutationInput{Kind: "merge", Number: 7, ExpectedHost: "github.com", ExpectedRepository: "fixture/project",
		Merge: &githubMergeInput{BaseRef: "refs/heads/main", Mode: "immediate", Method: "squash", HeadRepository: "fixture/project",
			Head: githubMutationRef{"refs/heads/topic", f.oid}}}

	status := fixtureStatus(t, fixtureMutationRPC(t, h, context.Background(), "begin", scope, input))
	if status.Phase != "admitted" {
		t.Fatalf("merge begin phase = %q, want admitted", status.Phase)
	}
	fixtureAwait(t, h, scope, func(status githubMutationStatus) bool { return status.Result != nil })

	data, err := os.ReadFile(h.trace.path)
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		var record struct {
			Name, OperationID, Method, Status string
			Metadata                          struct{ StepsMS map[string]int64 }
		}
		if err := json.Unmarshal([]byte(line), &record); err != nil {
			t.Fatal(err)
		}
		if record.Name != "github.merge.begin_timing" {
			continue
		}
		if record.OperationID != scope.OperationID || record.Method != "github.mutation.begin" || record.Status != "succeeded" {
			t.Fatalf("unexpected merge begin timing: %s", line)
		}
		for _, step := range []string{"receipt_read", "validate_checkout_binding", "acquire_workflow_lease", "open_mutation_checkout", "prepare_mutation", "journal_begin"} {
			if ms, ok := record.Metadata.StepsMS[step]; !ok || ms < 0 {
				t.Errorf("missing or invalid duration for %q: %s", step, line)
			}
		}
		return
	}
	t.Fatalf("missing merge begin timing: %s", data)
}
