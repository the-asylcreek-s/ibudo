package server

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
	"ibudo-terminal-server/internal/storage"
)

func nativeSSHHost(t *testing.T) *hostServices {
	t.Helper()
	dir, _ := copyV12ForStartup(t)
	h, err := newHostServices(dir, "epoch")
	if err != nil {
		t.Fatal(err)
	}
	if h.storage.StartupFailure() != nil {
		t.Fatal(h.storage.StartupFailure())
	}
	return h
}

func TestSSHProfileAPIRejectsCredentialInjection(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	request := hostapi.Request{Version: 1, ID: "request", Identity: &h.identity, Method: "ssh.profiles.create"}
	for _, payload := range []string{
		`{"draft":{"displayName":"name","address":"host","credentialLinks":[]}}`,
		`{"draft":{"displayName":"name","address":"host"},"isLocal":true}`,
		`{"draft":{"displayName":"name","address":"host","sourceProvenance":{}}}`,
	} {
		request.Payload = json.RawMessage(payload)
		reply := h.execute(context.Background(), request)
		if reply.Error == nil || reply.Error.Code != "invalid_request" {
			t.Fatal("accepted owner metadata injection", reply.Error)
		}
	}
}

func TestSSHProfileAPIInvalidatesAfterCommittedMutation(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	request := hostapi.Request{Version: 1, ID: "request", Identity: &h.identity, Method: "ssh.profiles.create", Payload: json.RawMessage(`{"draft":{"displayName":"new","address":"example.invalid","identityFilePaths":[],"tags":[],"setEnv":[]}}`)}
	reply := h.execute(context.Background(), request)
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	if reply.Revision != 1 {
		t.Fatal("missing invalidation", reply.Revision)
	}
	var mutation sshprofile.MutationResult
	if err := json.Unmarshal(reply.Result, &mutation); err != nil {
		t.Fatal(err)
	}
	if mutation.Outcome != "succeeded" || mutation.Profile == nil {
		t.Fatal(mutation)
	}
	request.Method = "ssh.profiles.read"
	request.Payload, _ = json.Marshal(map[string]string{"id": strings.ToLower(mutation.Profile.ID)})
	reply = h.execute(context.Background(), request)
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	var read struct {
		Profile *sshprofile.ReadResult `json:"profile"`
	}
	if err := json.Unmarshal(reply.Result, &read); err != nil {
		t.Fatal(err)
	}
	if read.Profile == nil || read.Profile.Valid == nil || read.Profile.Valid.Value.ID != mutation.Profile.ID {
		t.Fatal("created profile missing")
	}
}

type sshStorageWaitContext struct {
	context.Context
	waiting chan struct{}
	once    sync.Once
}

func (c *sshStorageWaitContext) Done() <-chan struct{} {
	c.once.Do(func() { close(c.waiting) })
	return c.Context.Done()
}

func TestSSHProfileReadRetainsEntryInvalidationCursor(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	db, err := storage.OpenDatabase(h.storage.Path(), "rw")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("BEGIN EXCLUSIVE"); err != nil {
		t.Fatal(err)
	}
	ctx := &sshStorageWaitContext{Context: context.Background(), waiting: make(chan struct{})}
	done := make(chan hostapi.Response, 1)
	go func() {
		done <- h.execute(ctx, hostapi.Request{Version: 1, ID: "read", Identity: &h.identity, Method: "ssh.profiles.list", Payload: json.RawMessage(`{}`)})
	}()
	// The read captured its cursor and is waiting for the storage lease.
	select {
	case <-ctx.waiting:
	case <-time.After(5 * time.Second):
		t.Fatal("read did not reach storage barrier")
	}
	h.invalidate(hostapi.DomainSSHProfiles)
	if _, err = db.Exec("ROLLBACK"); err != nil {
		t.Fatal(err)
	}
	select {
	case reply := <-done:
		if reply.Error != nil {
			t.Fatal(reply.Error)
		}
		if reply.Revision != 0 || h.currentRevision() != 1 {
			t.Fatal("read adopted a later invalidation cursor", reply.Revision)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("read did not finish")
	}
}

func sshDirect(h *hostServices, method, payload string) hostapi.Response {
	return h.execute(context.Background(), hostapi.Request{Version: 1, ID: "direct", Identity: &h.identity, Method: method, Payload: json.RawMessage(payload)})
}

func TestSSHProfileDirectReadsNeedNoOwnerAndCapOversizedReplies(t *testing.T) {
	t.Parallel()
	h := nativeSSHHost(t)
	small, _ := json.Marshal(sshprofile.Mutation{Draft: &sshprofile.Draft{DisplayName: "small", Address: "example.invalid", IdentityFilePaths: []string{}, Tags: []string{}}})
	created := sshDirect(h, "ssh.profiles.create", string(small))
	var smallResult sshprofile.MutationResult
	if created.Error != nil || json.Unmarshal(created.Result, &smallResult) != nil || smallResult.Profile == nil {
		t.Fatal("small create failed", created.Error)
	}
	// The context has no direct owner, as for a forwarded client.
	smallID := smallResult.Profile.ID
	if reply := sshDirect(h, "ssh.profiles.list", `{}`); reply.Error != nil || !strings.Contains(string(reply.Result), smallID) {
		t.Fatal("direct list", reply.Error)
	}
	if reply := sshDirect(h, "ssh.profiles.read", `{"id":"`+smallID+`"}`); reply.Error != nil || !strings.Contains(string(reply.Result), smallID) {
		t.Fatal("direct read", reply.Error)
	}

	draft := sshprofile.Draft{DisplayName: "large", Address: "example.invalid", IdentityFilePaths: []string{}, Tags: []string{}}
	for i := 0; i < 256; i++ {
		draft.IdentityFilePaths = append(draft.IdentityFilePaths, "/"+strings.Repeat("k", 4095))
		draft.SetEnv = append(draft.SetEnv, sshprofile.EnvironmentAssignment{Name: "NAME", Value: strings.Repeat("v", 4096)})
	}
	payload, err := json.Marshal(sshprofile.Mutation{Draft: &draft})
	if err != nil {
		t.Fatal(err)
	}
	id := sshExchangeStage(t, h, "ssh.profiles.create", payload)
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: id}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	data, _ := sshExchangeResult(t, h, id)
	var large sshprofile.MutationResult
	if err = json.Unmarshal(data, &large); err != nil || large.Profile == nil {
		t.Fatal("large create failed", err)
	}
	for _, call := range [][2]string{{"ssh.profiles.list", `{}`}, {"ssh.profiles.read", `{"id":"` + large.Profile.ID + `"}`}} {
		if reply := sshDirect(h, call[0], call[1]); reply.Error == nil || reply.Error.Code != "too_large" {
			t.Fatal(call[0], "expected too_large", reply.Error)
		}
	}
	listID := sshExchangeStage(t, h, "ssh.profiles.list", []byte(`{}`))
	if reply := sshExchangeCall(t, h, "submit", sshExchangeRequest{ID: listID}); reply.Error != nil {
		t.Fatal(reply.Error)
	}
	if list, _ := sshExchangeResult(t, h, listID); len(list) <= hostapi.PayloadLimit {
		t.Fatal("exchange list should exceed the direct limit", len(list))
	}
}
