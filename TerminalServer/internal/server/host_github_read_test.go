package server

import (
	"context"
	"encoding/json"
	"fmt"
	"slices"
	"testing"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/hostapi"
)

func TestHostGitHubForwardedRawFence(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	h := &hostServices{git: g}
	body := []byte(`{"query":"mutation { closePullRequest }"}`)
	input := git.Request{ID: "raw", Owner: "viewer", Root: repo.Root, Repository: repo.Token, Data: body}
	if _, code := gitCall(g, "git.command.input", input); code != "" {
		t.Fatal(code)
	}
	for _, method := range []string{"github.begin", "github.inspect", "github.avatar", "github.end", "github.http", "git.run"} {
		request := git.Request{ID: "other", Owner: "viewer", Request: gitrepository.Request{
			Method: method, Repository: repo.Token, Root: repo.Root,
			HTTPMethod: "POST", Path: "graphql", Semantics: "read", InputBytes: int64(len(body)),
		}}
		if method == "github.http" {
			request.ID = input.ID
		}
		if method == "git.run" {
			request.Request.GitHubContext = "direct-context"
		}
		payload, err := json.Marshal(request)
		if err != nil {
			t.Fatal(err)
		}
		req := hostapi.Request{Version: 1, ID: "raw", Identity: &h.identity, Method: "git.command.start", Payload: payload}
		if reply := h.execute(context.Background(), req); reply.Error == nil || reply.Error.Code != "local_owner_required" {
			t.Fatalf("forwarded %s: %+v", method, reply.Error)
		}
		if jobs, _, _ := g.Counts(); jobs != 0 {
			t.Fatalf("forwarded %s admitted a job", method)
		}
	}
	ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	request := git.Request{ID: input.ID, Owner: input.Owner, Request: gitrepository.Request{
		Method: "github.http", Repository: repo.Token, Root: repo.Root,
		HTTPMethod: "POST", Path: "graphql", Semantics: "read", InputBytes: int64(len(body)),
	}}
	payload, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	req := hostapi.Request{Version: 1, ID: "raw", Identity: &h.identity, Method: "git.command.start", Payload: payload}
	if reply := h.execute(ctx, req); reply.Error != nil {
		t.Fatalf("direct admission: %+v", reply.Error)
	}
	if status := gitWait(t, g, request); status.Result.Failure != "environmentUnavailable" {
		t.Fatalf("direct call without a workflow context: %+v", status.Result)
	}
}

func TestHostGitHubReadCapabilitiesAndPayloadValidation(t *testing.T) {
	t.Parallel()
	g, repo := gitFixture(t)
	h := &hostServices{git: g, terminalPolicyPath: t.TempDir() + "/policy.json"}
	for _, direct := range []bool{false, true} {
		ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: direct})
		req := hostapi.Request{Version: 1, ID: "read", Identity: &h.identity, Method: "server.info"}
		reply := h.execute(ctx, req)
		var info hostapi.Info
		if reply.Error != nil || json.Unmarshal(reply.Result, &info) != nil || !slices.Contains(info.Methods, "github.pr.list") {
			t.Fatalf("peer direct=%t lacks typed reads: %+v", direct, reply.Error)
		}
		for _, extra := range []string{`,"host":"evil.example"`, `,"path":"graphql"`, `,"body":{"query":"mutation {}"}`, `,"environment":{"GH_TOKEN":"viewer"}`} {
			req.Method = "github.pr.list"
			req.Payload = json.RawMessage(fmt.Sprintf(`{"root":%q,"repository":%q,"filter":"open","selection":"repository"%s}`, repo.Root, repo.Token, extra))
			reply := h.execute(ctx, req)
			if reply.Error == nil || reply.Error.Code != "invalid_request" || len(reply.Result) != 0 {
				t.Fatalf("peer direct=%t accepted raw fields: %+v", direct, reply.Error)
			}
		}
		req.Payload = json.RawMessage(fmt.Sprintf(`{"root":%q,"repository":"unbound","filter":"open","selection":"repository"}`, repo.Root))
		reply = h.execute(ctx, req)
		if reply.Error == nil || reply.Error.Code != "invalid_repository" {
			t.Fatalf("peer direct=%t accepted unbound request: %+v", direct, reply.Error)
		}
	}
}
