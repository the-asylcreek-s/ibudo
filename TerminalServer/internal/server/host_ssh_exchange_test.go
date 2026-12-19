package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func sshExchangeCall(t *testing.T, h *hostServices, method string, request sshExchangeRequest) hostapi.Response {
	t.Helper()
	payload, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	if len(payload) > 63*1024 {
		t.Fatal("unbounded request", len(payload))
	}
	reply := h.execute(context.Background(), hostapi.Request{Version: 1, ID: "test", Identity: &h.identity, Method: "ssh.exchange." + method, Payload: payload})
	return reply
}
func sshExchangeStage(t *testing.T, h *hostServices, method string, payload []byte) string {
	t.Helper()
	digest := sha256.Sum256(payload)
	reply := sshExchangeCall(t, h, "begin", sshExchangeRequest{Method: method, Size: len(payload), Digest: hex.EncodeToString(digest[:])})
	var receipt sshExchangeReceipt
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	if err := json.Unmarshal(reply.Result, &receipt); err != nil {
		t.Fatal(err)
	}
	for offset := 0; offset < len(payload); offset += sshExchangeChunk {
		end := min(offset+sshExchangeChunk, len(payload))
		request := sshExchangeRequest{ID: receipt.ID, Offset: offset, Data: payload[offset:end]}
		reply = sshExchangeCall(t, h, "append", request)
		if reply.Error != nil {
			t.Fatal(reply.Error)
		}
		// An acknowledgement loss can safely resend exactly the same byte range.
		reply = sshExchangeCall(t, h, "append", request)
		if reply.Error != nil {
			t.Fatal(reply.Error)
		}
	}
	return receipt.ID
}
func sshExchangeResult(t *testing.T, h *hostServices, id string) ([]byte, sshExchangeReceipt) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	var receipt sshExchangeReceipt
	for {
		reply := sshExchangeCall(t, h, "status", sshExchangeRequest{ID: id})
		if reply.Error != nil {
			t.Fatal(reply.Error)
		}
		if err := json.Unmarshal(reply.Result, &receipt); err != nil {
			t.Fatal(err)
		}
		if receipt.State == "completed" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("operation did not settle")
		}
		time.Sleep(time.Millisecond)
	}
	if receipt.Error != "" {
		t.Fatal(receipt.Error)
	}
	var data []byte
	for int64(len(data)) < receipt.Size {
		reply := sshExchangeCall(t, h, "page", sshExchangeRequest{ID: id, Offset: len(data)})
		if reply.Error != nil {
			t.Fatal(reply.Error)
		}
		var page struct {
			Offset int
			Data   []byte
			Size   int64
		}
		if err := json.Unmarshal(reply.Result, &page); err != nil {
			t.Fatal(err)
		}
		if page.Offset != len(data) || len(page.Data) == 0 || len(page.Data) > sshExchangeChunk || page.Size != receipt.Size {
			t.Fatal("invalid page")
		}
		data = append(data, page.Data...)
	}
	return data, receipt
}
func TestSSHExchangeLargeMutationSurvivesLostSubmitAndCannotReplay(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	draft := sshprofile.Draft{DisplayName: "large exchange", Address: "example.invalid", IdentityFilePaths: []string{}, Tags: []string{}}
	for i := 0; i < 256; i++ {
		draft.IdentityFilePaths = append(draft.IdentityFilePaths, "/"+strings.Repeat("k", 4095))
		draft.SetEnv = append(draft.SetEnv, sshprofile.EnvironmentAssignment{Name: "NAME", Value: strings.Repeat("v", 4096)})
	}
	payload, err := json.Marshal(sshprofile.Mutation{Draft: &draft})
	if err != nil {
		t.Fatal(err)
	}
	if len(payload) <= hostapi.PayloadLimit {
		t.Fatal("fixture is not oversized")
	}
	id := sshExchangeStage(t, h, "ssh.profiles.create", payload)
	submit, _ := json.Marshal(sshExchangeRequest{ID: id})
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	reply := h.execute(ctx, hostapi.Request{Version: 1, ID: "lost", Identity: &h.identity, Method: "ssh.exchange.submit", Payload: submit})
	if reply.Error == nil || reply.Error.Code != "cancelled" {
		t.Fatal("expected lost acknowledgement", reply.Error)
	}
	data, receipt := sshExchangeResult(t, h, id)
	if len(data) <= hostapi.PayloadLimit || receipt.Revision == 0 {
		t.Fatal("large result or commit missing", len(data), receipt)
	}
	var mutation sshprofile.MutationResult
	if err = json.Unmarshal(data, &mutation); err != nil {
		t.Fatal(err)
	}
	if mutation.Outcome != "succeeded" || mutation.Profile == nil {
		t.Fatal("mutation did not succeed", mutation.Outcome)
	}
	// Repeated submit resolves the original receipt, without creating another row.
	revision := h.currentRevision()
	reply = sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id})
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	again, _ := sshExchangeResult(t, h, id)
	if !bytes.Equal(data, again) || h.currentRevision() != revision {
		t.Fatal("submit replayed mutation")
	}
	reply = sshExchangeCall(t, h, "release", sshExchangeRequest{ID: id})
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	reply = sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id})
	if reply.Error == nil || reply.Error.Code != "missing_operation" {
		t.Fatal("released receipt recreated")
	}
}
func TestSSHExchangeSnapshotMatchesNativeListAndRemainsImmutable(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	id := sshExchangeStage(t, h, "ssh.profiles.list", []byte(`{}`))
	reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id})
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	data, receipt := sshExchangeResult(t, h, id)
	direct, code := h.executeSSHProfiles(context.Background(), "ssh.profiles.list", json.RawMessage(`{}`))
	if code != "" {
		t.Fatal(code)
	}
	encoded, _ := json.Marshal(direct)
	var list struct {
		Profiles []json.RawMessage `json:"profiles"`
	}
	if err := json.Unmarshal(encoded, &list); err != nil {
		t.Fatal(err)
	}
	records := bytes.Split(bytes.TrimSuffix(data, []byte("\n")), []byte("\n"))
	if len(records) != len(list.Profiles) {
		t.Fatal("snapshot lost rows")
	}
	for i := range records {
		if !bytes.Equal(records[i], list.Profiles[i]) {
			t.Fatal("snapshot row differs", i)
		}
	}
	_, code = h.executeSSHProfiles(context.Background(), "ssh.profiles.create", json.RawMessage(`{"draft":{"displayName":"later","address":"host"}}`))
	if code != "" {
		t.Fatal(code)
	}
	again, after := sshExchangeResult(t, h, id)
	if !bytes.Equal(data, again) || after.Revision != receipt.Revision || after.Revision >= h.currentRevision() {
		t.Fatal("snapshot adopted later mutation")
	}
	h.sshExchanges.expire(id)
	reply = sshExchangeCall(t, h, "status", sshExchangeRequest{ID: id})
	if reply.Error == nil || reply.Error.Code != "missing_operation" {
		t.Fatal("expired snapshot retained")
	}
}

func TestSSHExchangeFastSubmitCompletesInline(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	id := sshExchangeStage(t, h, "ssh.profiles.read", []byte(`{"id":"11111111-2222-3333-4444-555555555555"}`))
	reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id})
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	var receipt sshExchangeReceipt
	if err := json.Unmarshal(reply.Result, &receipt); err != nil {
		t.Fatal(err)
	}
	if receipt.State != "completed" {
		t.Fatalf("expected fast exchange submit to return completed inline, got %+v", receipt)
	}
}
