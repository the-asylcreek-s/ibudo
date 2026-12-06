package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestServerInfoAdvertisesOnlyRoutedMethods(t *testing.T) {
	h := freshHost(t)
	s := testServer(t)
	s.host, h.owner = h, s
	h.remoteServers = &remoteServers{}
	if h.githubReader() == nil || h.githubMutator() == nil {
		t.Fatal("GitHub method groups are not advertised")
	}
	reply := h.execute(context.Background(), hostRequest{Version: 1, ID: "info", Method: "server.info", Payload: json.RawMessage(`{}`)})
	var info hostInfo
	if reply.Error != nil || json.Unmarshal(reply.Result, &info) != nil {
		t.Fatal(reply.Error)
	}
	// A cancelled context and a non-object payload keep handlers from acting.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, method := range info.Methods {
		if method == "relay.open" || method == "session.subscribe" {
			continue // served by a stream op, not the host service
		}
		reply := h.execute(ctx, hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: method, Payload: json.RawMessage(`[]`)})
		if reply.Error != nil && reply.Error.Code == "unsupported_method" && hostExchangeRoute(method) == "" {
			t.Errorf("%s is advertised but not routed", method)
		}
	}
}

func TestExchangeOnlyMethodNamesItsRoute(t *testing.T) {
	h := freshHost(t)
	for method, route := range map[string]string{"ssh.connect": "ssh.exchange.begin", "ssh.close": "ssh.exchange.begin"} {
		reply := h.execute(context.Background(), hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: method, Payload: json.RawMessage(`{}`)})
		if reply.Error == nil || reply.Error.Code != "unsupported_method" || !strings.Contains(reply.Error.Message, route) {
			t.Fatal(method, reply.Error)
		}
	}
	if hostExchangeRoute("snippets.list") != "" {
		t.Fatal("snippets are routed directly")
	}
}

func TestExchangeInvalidRequestsNameTheProblem(t *testing.T) {
	h := freshHost(t)
	call := func(method string, payload any) *hostServiceError {
		data, _ := json.Marshal(payload)
		return h.execute(context.Background(), hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: method, Payload: data}).Error
	}
	body := []byte(`{"id":"x","title":"t","body":"b"}`)
	digest := sha256.Sum256(body)
	goodDigest := hex.EncodeToString(digest[:])
	const secret = "hunter2-secret"
	for _, tc := range []struct {
		method  string
		payload any
		want    string
	}{
		{"ssh.exchange.begin", map[string]any{"method": "connect", "size": 2, "digest": goodDigest}, `method "connect" is not allowed`},
		{"ssh.exchange.begin", map[string]any{"method": "ssh.connect", "size": 2, "digest": secret}, `field "digest" must be`},
		{"ssh.exchange.begin", map[string]any{"method": "ssh.connect", "size": 1 << 30, "digest": goodDigest}, `field "size" exceeds`},
		{"ssh.exchange.begin", map[string]any{"method": "ssh.connect", "digest": goodDigest}, `field "size" must be at least 2`},
		{"ssh.exchange.begin", map[string]any{"method": "ssh.connect", "size": 2, "digest": goodDigest, "token": secret}, `field "token" is not allowed`},
		{"ssh.exchange.status", map[string]any{"id": "x", "method": "ssh.connect"}, `field "method" is only allowed on begin`},
		{"snippets.exchange.begin", map[string]any{"method": "snippets.list", "size": 2, "digest": goodDigest}, `method "snippets.list" is not allowed`},
		{"snippets.exchange.begin", map[string]any{"size": 2, "digest": goodDigest}, `field "method" is required`},
		{"snippets.exchange.begin", map[string]any{"method": "list", "size": "2"}, `field "size" has the wrong type`},
		{"session.exchange.begin", map[string]any{"method": "write", "size": 2, "digest": goodDigest}, `method "write" is not allowed`},
	} {
		failure := call(tc.method, tc.payload)
		if failure == nil || failure.Code != "invalid_request" || !strings.Contains(failure.Message, tc.want) || strings.Contains(failure.Message, secret) {
			t.Errorf("%s %v: %+v", tc.method, tc.payload, failure)
		}
	}

	for _, service := range []string{"snippets", "ssh"} {
		inner := "create"
		if service == "ssh" {
			inner = "ssh.profiles.list"
		}
		reply := h.execute(context.Background(), hostRequest{Version: 1, ID: "begin", Identity: &h.identity, Method: service + ".exchange.begin", Payload: mustJSON(t, map[string]any{"method": inner, "size": len(body), "digest": goodDigest})})
		var receipt struct{ ID string }
		if reply.Error != nil || json.Unmarshal(reply.Result, &receipt) != nil {
			t.Fatal(service, reply.Error)
		}
		appendChunk := func(offset int, data []byte) *hostServiceError {
			return call(service+".exchange.append", map[string]any{"id": receipt.ID, "offset": offset, "data": data})
		}
		if failure := appendChunk(5, body); failure == nil || !strings.Contains(failure.Message, `field "offset" must`) {
			t.Error(service, failure)
		}
		if failure := appendChunk(0, []byte(`{"id":"y","title":"t","body":"b"}`)); failure != nil {
			t.Fatal(service, failure)
		}
		if failure := call(service+".exchange.submit", map[string]any{"id": receipt.ID}); failure == nil || !strings.Contains(failure.Message, `field "digest" does not match`) {
			t.Error(service, failure)
		}
	}
}

// The receipt keeps only the wire code; diagnostics stay in the live reply.
func TestSnippetExchangeReceiptStoresOnlyTheCode(t *testing.T) {
	h := freshHost(t)
	body := []byte(`{"id":"x","secret":"hunter2"}`)
	digest := sha256.Sum256(body)
	call := func(method string, payload any) hostResponse {
		reply := h.execute(context.Background(), hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: "snippets.exchange." + method, Payload: mustJSON(t, payload)})
		if reply.Error != nil {
			t.Fatal(method, reply.Error)
		}
		return reply
	}
	var receipt hostExchangeReceipt
	json.Unmarshal(call("begin", map[string]any{"method": "create", "size": len(body), "digest": hex.EncodeToString(digest[:])}).Result, &receipt)
	call("append", map[string]any{"id": receipt.ID, "offset": 0, "data": body})
	call("submit", map[string]any{"id": receipt.ID})
	for deadline := time.Now().Add(5 * time.Second); receipt.State != "completed" && time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		json.Unmarshal(call("status", map[string]any{"id": receipt.ID}).Result, &receipt)
	}
	if receipt.State != "completed" || receipt.Error != "invalid_request" {
		t.Fatalf("%+v", receipt)
	}
}

func mustJSON(t *testing.T, value any) json.RawMessage {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestInvalidRequestMessagesNameFieldsWithoutValues(t *testing.T) {
	h := freshHost(t)
	s := testServer(t)
	s.host, h.owner = h, s
	const secret = "hunter2-secret"
	for _, tc := range []struct{ method, payload, want string }{
		{"ssh.profiles.read", `{"id":"11111111-2222-3333-4444-555555555555","password":"` + secret + `"}`, `field "password" is not allowed`},
		{"ssh.profiles.read", `{}`, `field "id" is required`},
		{"ssh.profiles.read", `{"id":"` + secret + `"}`, `field "id" must be a UUID`},
		{"ssh.profiles.read", `{"id":7}`, `field "id" has the wrong type`},
		{"ssh.profiles.create", `{}`, `field "draft" is required`},
		{"ssh.profiles.list", `{"x":1}`, `field "x" is not allowed`},
		{"ssh.profiles.list", `[`, `not valid JSON`},
		{"ssh.connections.read", `{"connectionID":"11111111-2222-3333-4444-555555555555"}`, `field "generation" is required`},
		{"ssh.connections.read", `{"connectionID":"` + secret + `","generation":"22222222-2222-3333-4444-555555555555"}`, `field "connectionID" must be a UUID`},
		{"ssh.connections.operation", `{"operationID":"11111111-2222-3333-4444-555555555555","token":"` + secret + `"}`, `field "token" is not allowed`},
		{"ssh.connections.list", `{"all":true}`, `field "all" is not allowed`},
		{"ssh.tools.read", `{"terminalID":"` + secret + `"}`, `field "terminalID" is not allowed`},
		{"ssh.tools.read", `{"connectionID":"11111111-2222-3333-4444-555555555555","generation":"22222222-2222-3333-4444-555555555555"}`, `field "sessionID" is required`},
		{"tools.read", `{}`, `field "terminalID" must be a non-empty terminal ID`},
		{"tools.action", `{"terminalID":"pane-1"}`, `field "incarnation" is required`},
	} {
		reply := h.execute(context.Background(), hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: tc.method, Payload: json.RawMessage(tc.payload)})
		if reply.Error == nil || reply.Error.Code != "invalid_request" {
			t.Fatalf("%s %s: %+v", tc.method, tc.payload, reply.Error)
		}
		if !strings.Contains(reply.Error.Message, tc.want) || strings.Contains(reply.Error.Message, secret) {
			t.Errorf("%s %s: %q", tc.method, tc.payload, reply.Error.Message)
		}
	}
}

func TestSSHConnectRequestNamesMissingRevision(t *testing.T) {
	_, err := decodeSSHConnectRequest(json.RawMessage(`{"paneID":"pane","profileID":"11111111-2222-3333-4444-555555555555"}`), false)
	if requestErrorDetail(err) != `field "expectedRevision" is required` {
		t.Fatal(err)
	}
}

func freshHost(t *testing.T) *hostServices {
	t.Helper()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	if h.storage.startupError != nil {
		t.Fatal(h.storage.startupError)
	}
	return h
}
