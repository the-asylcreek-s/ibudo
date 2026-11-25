package main

import (
	"context"
	"encoding/json"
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
