package server

import (
	"context"
	"encoding/json"
	"slices"
	"testing"

	"ibudo-terminal-server/internal/github"
	"ibudo-terminal-server/internal/hostapi"
)

func TestHostGitHubMutationRPCs(t *testing.T) {
	t.Parallel()
	g, _ := gitFixture(t)
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.git = g
	h.github = github.NewService(h.storage, h.git, h.trace, func() { h.invalidate(hostapi.DomainGitHub) })
	for _, direct := range []bool{false, true} {
		ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: direct})
		r := hostapi.Request{Version: 1, ID: "request", Identity: &h.identity, Method: "server.info"}
		reply := h.execute(ctx, r)
		var info hostapi.Info
		if json.Unmarshal(reply.Result, &info) != nil || !slices.Contains(info.Methods, "github.mutation.begin") {
			t.Errorf("direct=%t: mutation capability missing", direct)
		}
	}
}
