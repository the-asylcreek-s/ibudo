package main

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

func TestHostTraceBoundsPrivacyAndIndependentHealth(t *testing.T) {
	trace := newHostTrace(t.TempDir(), hostIdentity{"owner", "epoch"})
	trace.serviceFailure(hostRequest{Method: "PRIVATE_METHOD", ID: "PRIVATE_REQUEST"}, "PRIVATE_ERROR", time.Second)
	trace.ownerEvent(hostActivityEvent{ID: "event", OperationID: "operation", Category: "git", EventType: "git.command", Severity: "info", Status: "succeeded", Metadata: map[string]any{"stdout": "PRIVATE_OUTPUT", "environment": "PRIVATE_ENV", "bytes": 32}}, false)
	data, err := os.ReadFile(trace.path)
	if err != nil || strings.Contains(string(data), "PRIVATE") {
		t.Fatalf("unsafe trace or read failure: %v", err)
	}
	lines := strings.Split(strings.TrimSpace(string(data)), "\n")
	if len(lines) != 2 {
		t.Fatalf("unexpected records: %d", len(lines))
	}
	var first hostTraceRecord
	if json.Unmarshal([]byte(lines[0]), &first) != nil || first.Method != "other" || first.Code != "operation_failed" || first.DurationMS != 1000 {
		t.Fatal("missing typed failure evidence")
	}
	trace.serviceFailure(hostRequest{Method: "files.list", ID: "request"}, "permission_denied", time.Second)
	if data, _ := os.ReadFile(trace.path); !strings.Contains(string(data), `"code":"permission_denied"`) {
		t.Fatal("file failure codes must stay distinguishable")
	}
	if info, err := os.Stat(trace.path); err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("trace must be private")
	}
	if err := os.Truncate(trace.path, hostTraceLimit); err != nil {
		t.Fatal(err)
	}
	trace.serviceFailure(hostRequest{Method: "files.read", ID: "request"}, "timeout", time.Millisecond)
	if info, err := os.Stat(trace.path + ".1"); err != nil || info.Size() != hostTraceLimit {
		t.Fatal("trace did not rotate")
	}
	trace.path = trace.path + "/unavailable"
	trace.serviceFailure(hostRequest{Method: "files.read", ID: "request"}, "timeout", time.Millisecond)
	if trace.failureCount() != 1 {
		t.Fatal("recording failure must remain observable without recursion")
	}
}

func TestHostTraceRecordsBoundaryFailuresWithoutPollingNoise(t *testing.T) {
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.execute(context.Background(), hostRequest{Version: 1, ID: "info", Method: "server.info"})
	if _, err := os.Stat(h.trace.path); !os.IsNotExist(err) {
		t.Fatal("successful handshake must not create trace noise")
	}
	h.execute(context.Background(), hostRequest{Version: 1, ID: "stale", Method: "files.list"})
	data, err := os.ReadFile(h.trace.path)
	if err != nil || !strings.Contains(string(data), `"code":"stale_identity"`) {
		t.Fatal("stale identity failure was not recorded")
	}
	before := len(data)
	h.trace.serviceFailure(hostRequest{Method: "changes.wait", ID: "poll"}, "cancelled", time.Second)
	data, _ = os.ReadFile(h.trace.path)
	if len(data) != before {
		t.Fatal("cancelled long polling created noise")
	}
}

func TestHostTraceLabelsGitLeaseRefusals(t *testing.T) {
	trace := newHostTrace(t.TempDir(), hostIdentity{})
	operationID := "12345678-1234-1234-1234-123456789abc"
	for _, purpose := range []string{"github.owner_refresh", "PRIVATE_PURPOSE"} {
		payload, err := json.Marshal(map[string]string{"purpose": purpose, "operationID": operationID})
		if err != nil {
			t.Fatal(err)
		}
		trace.serviceFailure(hostRequest{Method: "git.lease.acquire", Payload: payload}, "busy", time.Millisecond)
	}
	data, err := os.ReadFile(trace.path)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(string(data)), "\n")
	if len(lines) != 2 {
		t.Fatalf("expected 2 refusals, got %d", len(lines))
	}
	for i, purpose := range []string{"github.owner_refresh", "unknown"} {
		var record hostTraceRecord
		if err := json.Unmarshal([]byte(lines[i]), &record); err != nil {
			t.Fatal(err)
		}
		if record.Method != "git.lease.acquire" || record.Operation != operationID ||
			record.Code != "busy" || record.Metadata["purpose"] != purpose {
			t.Fatalf("unexpected trace record: %+v", record)
		}
	}
}
