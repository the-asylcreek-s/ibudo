package main

import (
	"context"
	"encoding/json"
	"testing"
)

func TestHostStorageStatusRequiresVerifiedOwnerAndBindingIsRemoved(t *testing.T) {
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	request := hostRequest{Version: 1, ID: "storage", Identity: &h.identity, Method: "storage.status", Payload: json.RawMessage(`{}`)}
	denied := h.execute(context.Background(), request)
	if denied.Error == nil || denied.Error.Code != "local_owner_required" {
		t.Fatal("untrusted storage status accepted", denied.Error)
	}
	trusted := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	if reply := h.execute(trusted, request); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	request.Method = "storage.bind"
	if reply := h.execute(trusted, request); reply.Error == nil || reply.Error.Code != "unsupported_method" {
		t.Fatal("legacy binding was accepted", reply.Error)
	}
}
