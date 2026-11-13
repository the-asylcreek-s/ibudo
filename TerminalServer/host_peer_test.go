package main

import (
	"context"
	"encoding/json"
	"testing"
)

func TestHostStorageBindingRequiresTrustedPeerNotPayloadClaims(t *testing.T) {
	h := nativeSSHHost(t)
	binding := *h.storage.binding
	payload, _ := json.Marshal(binding)
	request := hostRequest{Version: 1, ID: "bind", Identity: &h.identity, Method: "storage.bind", Payload: payload}
	denied := h.execute(context.Background(), request)
	if denied.Error == nil || denied.Error.Code != "local_owner_required" {
		t.Fatal("untrusted binding accepted")
	}
	request.Payload = json.RawMessage(`{"directOwnerGUI":true,"uid":501,"isLocal":true}`)
	denied = h.execute(context.Background(), request)
	if denied.Error == nil || denied.Error.Code != "local_owner_required" {
		t.Fatal("payload claimed trusted identity")
	}
	trusted := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	request.Payload = payload
	allowed := h.execute(trusted, request)
	if allowed.Error != nil || allowed.Revision != 1 {
		t.Fatal("trusted readiness binding failed", allowed.Error)
	}
	binding.DatabaseGeneration = "replaced"
	request.Payload, _ = json.Marshal(binding)
	stale := h.execute(trusted, request)
	if stale.Error == nil || stale.Error.Code != "storage_bootstrap_required" {
		t.Fatal("stale bootstrap accepted")
	}
	if h.storage.binding.DatabaseGeneration == "replaced" {
		t.Fatal("failed binding replaced active storage")
	}
	info := h.execute(context.Background(), hostRequest{Version: 1, ID: "info", Method: "server.info", Payload: json.RawMessage(`{}`)})
	var value hostInfo
	if json.Unmarshal(info.Result, &value) != nil || value.DirectOwnerGUI {
		t.Fatal("untrusted caller advertised native assistance")
	}
}
