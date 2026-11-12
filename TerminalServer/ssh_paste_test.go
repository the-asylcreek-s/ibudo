package main

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestSSHPastePrivateDirectoryOpaqueCleanupAndRelease(t *testing.T) {
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: "helper"}
	helper := &sshHelperSession{filesystem: &sshFilesystem{}}
	c := &sshConnection{snapshot: snapshot, helper: helper}
	h := &hostServices{owner: &server{sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: c}}}
	calls := 0
	run := func(ctx context.Context, _ sshProfile, _, command string, _ []byte) ([]byte, error) {
		calls++
		return exec.CommandContext(ctx, "/bin/sh", "-c", command).Output()
	}
	call := func(method, id string) (any, string) {
		payload, _ := json.Marshal(map[string]string{"connectionID": snapshot.Resource.ConnectionID, "generation": snapshot.Resource.Generation, "sessionID": "helper", "id": id})
		return h.executeSSHPasteWithRunner(context.Background(), method, payload, run)
	}
	// Creation has no ID in the request.
	create := func() sshPasteResult {
		t.Helper()
		value, code := call("ssh.paste.create", "")
		if code != "" {
			t.Fatal(code)
		}
		return value.(sshPasteResult)
	}
	first := create()
	defer os.RemoveAll(first.Directory)
	info, err := os.Stat(first.Directory)
	if err != nil || info.Mode().Perm() != 0700 {
		t.Fatal("private directory", info, err)
	}
	if err := os.WriteFile(filepath.Join(first.Directory, "file"), []byte("paste"), 0600); err != nil {
		t.Fatal(err)
	}
	// An unknown opaque handle cannot nominate this path or invoke rm.
	before := calls
	if _, code := call("ssh.paste.cleanup", "00000000-0000-0000-0000-000000000000"); code != "missing_paste" {
		t.Fatal(code)
	}
	if calls != before {
		t.Fatal("unknown ID dispatched a command")
	}
	if _, code := call("ssh.paste.release", first.ID); code != "" {
		t.Fatal(code)
	}
	if _, err := os.Stat(filepath.Join(first.Directory, "file")); err != nil {
		t.Fatal("release deleted pasted file", err)
	}
	before = calls
	if _, code := call("ssh.paste.release", first.ID); code != "" || calls != before {
		t.Fatal("release replayed", code)
	}
	if _, code := call("ssh.paste.cleanup", first.ID); code != "missing_paste" || calls != before {
		t.Fatal("released directory reported removed", code)
	}
	second := create()
	defer os.RemoveAll(second.Directory)
	if _, code := call("ssh.paste.cleanup", second.ID); code != "" {
		t.Fatal(code)
	}
	if _, err := os.Stat(second.Directory); !os.IsNotExist(err) {
		t.Fatal("cleanup retained directory", err)
	}
	before = calls
	if _, code := call("ssh.paste.cleanup", second.ID); code != "" || calls != before {
		t.Fatal("cleanup replayed", code)
	}
	// A long-running batch retains authority while newer batches complete.
	active := create()
	defer os.RemoveAll(active.Directory)
	for i := 0; i < 10; i++ {
		completed := create()
		defer os.RemoveAll(completed.Directory)
		if _, code := call("ssh.paste.cleanup", completed.ID); code != "" {
			t.Fatal(code)
		}
	}
	if len(c.pastes) != 9 {
		t.Fatal("unbounded completed receipts", len(c.pastes))
	}
	before = calls
	if _, code := call("ssh.paste.cleanup", second.ID); code != "missing_paste" || calls != before {
		t.Fatal("evicted receipt reported successful cleanup", code)
	}
	if _, code := call("ssh.paste.cleanup", active.ID); code != "" {
		t.Fatal("active authority lost", code)
	}
	if _, err := os.Stat(active.Directory); !os.IsNotExist(err) {
		t.Fatal("active batch cleanup retained directory", err)
	}
	// Changed session authority cannot run commands against retained receipts.
	third := create()
	defer os.RemoveAll(third.Directory)
	snapshot.Helper.SessionID = "replacement"
	before = calls
	if _, code := call("ssh.paste.cleanup", third.ID); code != "helper_unavailable" || calls != before {
		t.Fatal("stale session dispatched", code)
	}
}

func TestSSHPastePathCannotEscapeOwnedDirectory(t *testing.T) {
	id := "11111111-2222-3333-4444-555555555555"
	valid := "/tmp/ibudo-paste-" + id + "-AbCd123456"
	if !validSSHPastePath(valid, id) {
		t.Fatal("valid path rejected")
	}
	for _, path := range []string{valid + "/..", valid + "\n", strings.ReplaceAll(valid, id, "22222222-2222-3333-4444-555555555555"), "/tmp"} {
		if validSSHPastePath(path, id) {
			t.Fatal("unsafe path accepted", path)
		}
	}
}
