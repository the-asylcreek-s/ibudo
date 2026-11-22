package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func nativeSSHHost(t *testing.T) *hostServices {
	t.Helper()
	db := nativeSSHDatabase(t)
	var sequence int
	var name, path string
	if err := db.QueryRow("PRAGMA database_list").Scan(&sequence, &name, &path); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Dir(path)
	h, err := newHostServices(dir, "epoch")
	if err != nil {
		t.Fatal(err)
	}
	b := hostStorageBinding{path, h.identity.ServerID, 12, "native-generation"}
	data, _ := json.Marshal(b)
	for suffix, contents := range map[string][]byte{".access-lock": {}, ".generation": []byte(b.DatabaseGeneration), ".readiness.json": data} {
		if err = os.WriteFile(path+suffix, contents, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err = h.storage.bind(context.Background(), b); err != nil {
		t.Fatal(err)
	}
	return h
}

func TestSSHProfileAPIRejectsCredentialInjection(t *testing.T) {
	h := nativeSSHHost(t)
	request := hostRequest{Version: 1, ID: "request", Identity: &h.identity, Method: "ssh.profiles.create"}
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
	h := nativeSSHHost(t)
	request := hostRequest{Version: 1, ID: "request", Identity: &h.identity, Method: "ssh.profiles.create", Payload: json.RawMessage(`{"draft":{"displayName":"new","address":"example.invalid","identityFilePaths":[],"tags":[],"setEnv":[]}}`)}
	reply := h.execute(context.Background(), request)
	if reply.Error != nil {
		t.Fatal(reply.Error)
	}
	if reply.Revision != 1 {
		t.Fatal("missing invalidation", reply.Revision)
	}
	var mutation sshProfileMutationResult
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
		Profile *sshProfileReadResult `json:"profile"`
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
	h := nativeSSHHost(t)
	lock, err := os.OpenFile(h.storage.binding.DatabasePath+".access-lock", os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	ctx := &sshStorageWaitContext{Context: context.Background(), waiting: make(chan struct{})}
	done := make(chan hostResponse, 1)
	go func() {
		done <- h.execute(ctx, hostRequest{Version: 1, ID: "read", Identity: &h.identity, Method: "ssh.profiles.list", Payload: json.RawMessage(`{}`)})
	}()
	// The read captured its cursor and is waiting for the storage lease.
	select {
	case <-ctx.waiting:
	case <-time.After(5 * time.Second):
		t.Fatal("read did not reach storage barrier")
	}
	h.invalidate()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_UN); err != nil {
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
