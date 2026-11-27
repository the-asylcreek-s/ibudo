package main

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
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
		reply := h.execute(ctx, hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: method, Payload: json.RawMessage(`[]`)})
		if reply.Error != nil && reply.Error.Code == "unsupported_method" && hostExchangeRoute(method) == "" {
			t.Errorf("%s is advertised but not routed", method)
		}
	}
}

func TestExchangeOnlyMethodNamesItsRoute(t *testing.T) {
	h := freshHost(t)
	for method, route := range map[string]string{"snippets.list": "snippets.exchange.begin", "ssh.close": "ssh.exchange.begin"} {
		reply := h.execute(context.Background(), hostRequest{Version: 1, ID: "probe", Identity: &h.identity, Method: method, Payload: json.RawMessage(`{}`)})
		if reply.Error == nil || reply.Error.Code != "unsupported_method" || !strings.Contains(reply.Error.Message, route) {
			t.Fatal(method, reply.Error)
		}
	}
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
	_, err := decodeSSHConnectRequest(json.RawMessage(`{"profileID":"11111111-2222-3333-4444-555555555555"}`))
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
