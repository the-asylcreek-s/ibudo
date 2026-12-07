package main

import (
	"context"
	"encoding/json"
	"slices"
	"testing"
)

func TestHostGitHubMutationRPCs(t *testing.T) {
	g, _ := gitFixture(t)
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
	}
}
