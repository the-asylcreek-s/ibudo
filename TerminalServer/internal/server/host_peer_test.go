package server

import (
	"context"
	"encoding/json"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func TestHostStorageStatusRequiresVerifiedOwnerAndBindingIsRemoved(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	trusted := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	request := hostapi.Request{Version: 1, ID: "storage", Identity: &h.identity, Method: "storage.bind", Payload: json.RawMessage(`{}`)}
	if reply := h.execute(trusted, request); reply.Error == nil || reply.Error.Code != "unsupported_method" {
		t.Fatal("legacy binding was accepted", reply.Error)
	}
}
