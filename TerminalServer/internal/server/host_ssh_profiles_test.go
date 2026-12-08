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
