package server

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

// sweepOnly points the sweep in a create command at root, away from the real /tmp.
func sweepOnly(t *testing.T, command, root string) string {
	quoted := func(root string) string { return strings.Trim(sshPasteQuote(sshPasteSweep(root)), "'") }
	swept := strings.ReplaceAll(command, quoted("/tmp"), quoted(root))
	if strings.Contains(command, "mktemp") && swept == command {
		t.Error("the create command's sweep was not redirected")
	}
	return swept
}

func TestSSHPastePrivateDirectoryOpaqueCleanupAndRelease(t *testing.T) {
	t.Parallel()
	sweepRoot := t.TempDir()
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: "helper"}
	helper := &sshHelperSession{filesystem: &sshFilesystem{}}
	c := &sshConnection{snapshot: snapshot, helper: helper}
	h := &hostServices{owner: &server{sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: c}}}
	calls := 0
	run := func(ctx context.Context, _ sshprofile.Profile, _, command string, _ []byte) ([]byte, error) {
		calls++
		return exec.CommandContext(ctx, "/bin/sh", "-c", sweepOnly(t, command, sweepRoot)).Output()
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

func TestSSHPasteCloseRemovesStagedDirectory(t *testing.T) {
	t.Parallel()
	sweepRoot := t.TempDir()
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: "helper"}
	c := &sshConnection{snapshot: snapshot, helper: &sshHelperSession{filesystem: &sshFilesystem{}}}
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	s := &server{sshConnections: map[string]*sshConnection{ref.ConnectionID: c}}
	h := &hostServices{owner: s}
	ctx := context.Background()
	createPayload, _ := json.Marshal(map[string]string{
		"connectionID": ref.ConnectionID, "generation": ref.Generation, "sessionID": "helper",
	})
	createStarted, resumeCreate := make(chan struct{}), make(chan struct{})
	createResult := make(chan string, 1)
	var removals []string
	run := func(ctx context.Context, _ sshprofile.Profile, _, command string, _ []byte) ([]byte, error) {
		if strings.HasPrefix(command, "rm -rf -- ") {
			if !s.mu.TryLock() {
				t.Error("cleanup ran under the server lock")
				return nil, nil
			}
			state := c.snapshot.State
			s.mu.Unlock()
			if state != sshConnected {
				t.Error("close changed state before cleanup", state)
			}
			rejectCommand := func(context.Context, sshprofile.Profile, string, string, []byte) ([]byte, error) {
				t.Error("paste creation ran a command during cleanup")
				return nil, nil
			}
			if _, code := h.executeSSHPasteWithRunner(ctx, "ssh.paste.create", createPayload, rejectCommand); code != "helper_unavailable" {
				t.Error("paste creation was not refused during cleanup", code)
			}
			close(resumeCreate)
			select {
			case code := <-createResult:
				if code != "helper_unavailable" {
					t.Error("in-flight create acknowledged a directory during cleanup", code)
				}
			case <-ctx.Done():
				t.Error("in-flight create did not finish during cleanup")
			}
			removals = append(removals, command)
		}
		return exec.CommandContext(ctx, "/bin/sh", "-c", sweepOnly(t, command, sweepRoot)).Output()
	}
	call := func(method, id string) sshPasteResult {
		t.Helper()
		payload, _ := json.Marshal(map[string]string{"connectionID": ref.ConnectionID, "generation": ref.Generation, "sessionID": "helper", "id": id})
		result, code := h.executeSSHPasteWithRunner(ctx, method, payload, run)
		if code != "" {
			t.Fatal(method, code)
		}
		return result.(sshPasteResult)
	}
	create := func() sshPasteResult {
		t.Helper()
		result := call("ssh.paste.create", "")
		t.Cleanup(func() { os.RemoveAll(result.Directory) })
		if err := os.WriteFile(filepath.Join(result.Directory, "file"), []byte("paste"), 0600); err != nil {
			t.Fatal(err)
		}
		return result
	}
	staged := create()
	delivered := create()
	call("ssh.paste.release", delivered.ID)

	go func() {
		ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		pendingRun := func(ctx context.Context, _ sshprofile.Profile, _, command string, _ []byte) ([]byte, error) {
			output, err := exec.CommandContext(ctx, "/bin/sh", "-c", sweepOnly(t, command, sweepRoot)).Output()
			if strings.HasPrefix(command, "sh -c ") {
				close(createStarted)
				select {
				case <-resumeCreate:
				case <-ctx.Done():
					return nil, ctx.Err()
				}
			}
			return output, err
		}
		_, code := h.executeSSHPasteWithRunner(ctx, "ssh.paste.create", createPayload, pendingRun)
		createResult <- code
	}()
	select {
	case <-createStarted:
	case code := <-createResult:
		t.Fatal("create returned before staging started", code)
	case <-time.After(time.Second):
		t.Fatal("create did not start staging")
	}

	result, code := s.applySSHConnectionMethod("ssh.close", ref, run)
	if code != "" || !result.(sshConnectionSnapshot).Closed {
		t.Fatal("close failed", result, code)
	}
	if len(removals) != 1 || removals[0] != "rm -rf -- "+sshPasteQuote(staged.Directory) {
		t.Fatal("wrong directories removed", removals)
	}
	if _, err := os.Stat(staged.Directory); !os.IsNotExist(err) {
		t.Fatal("staged directory retained", err)
	}
	if _, err := os.Stat(filepath.Join(delivered.Directory, "file")); err != nil {
		t.Fatal("released paste removed", err)
	}
}

func TestSSHPasteConcurrentCloseWaitsForCleanup(t *testing.T) {
	t.Parallel()
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	id := "11111111-2222-3333-4444-555555555555"
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	c := &sshConnection{snapshot: snapshot, cancel: cancel, pastes: map[string]*sshPasteDirectory{
		id: {directory: "/tmp/ibudo-paste-" + id + "-AbCd123456"},
	}}
	s := &server{sshConnections: map[string]*sshConnection{ref.ConnectionID: c}}

	cleanupStarted := make(chan struct{})
	finishCleanup := make(chan struct{})
	run := func(ctx context.Context, _ sshprofile.Profile, _, _ string, _ []byte) ([]byte, error) {
		close(cleanupStarted)
		select {
		case <-finishCleanup:
			return nil, nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	closeConnection := func() <-chan bool {
		result := make(chan bool, 1)
		go func() {
			value, code := s.applySSHConnectionMethod("ssh.close", ref, run)
			result <- code == "" && value.(sshConnectionSnapshot).Closed && ctx.Err() != nil
		}()
		return result
	}

	first := closeConnection()
	select {
	case <-cleanupStarted:
	case <-time.After(time.Second):
		t.Fatal("close did not reach paste cleanup")
	}
	value, code := s.applySSHConnectionMethod("ssh.connections.read", ref, nil)
	if code != "" || value.(sshConnectionSnapshot).State != sshConnected {
		t.Errorf("state changed before cleanup returned: %+v (%s)", value, code)
	}
	second := closeConnection()
	select {
	case <-second:
		t.Error("concurrent close returned before cleanup finished")
		second = nil
	case <-time.After(50 * time.Millisecond):
	}
	close(finishCleanup)
	for _, result := range []<-chan bool{first, second} {
		if result == nil {
			continue
		}
		select {
		case closedAfterCancellation := <-result:
			if !closedAfterCancellation {
				t.Error("close did not report completion after cancellation")
			}
		case <-time.After(time.Second):
			t.Error("close did not complete after cleanup")
		}
	}
}

func TestSSHPasteSweepRemovesOnlyDayOldFolders(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	dayOld := time.Now().Add(-25 * time.Hour)
	// Fills the folder first, since creating the file touches the folder.
	folder := func(path string, folderTime, fileTime time.Time) string {
		t.Helper()
		file := filepath.Join(path, "image.png")
		if err := errors.Join(os.Mkdir(path, 0700), os.WriteFile(file, []byte("paste"), 0600),
			os.Chtimes(file, fileTime, fileTime), os.Chtimes(path, folderTime, folderTime)); err != nil {
			t.Fatal(err)
		}
		return file
	}
	paste := func(suffix string) string {
		return filepath.Join(root, "ibudo-paste-ABCDEF01-2222-3333-4444-555555555555-"+suffix)
	}
	stale := folder(paste("Stale00000"), dayOld, dayOld)
	written := folder(paste("Written000"), dayOld, time.Now())
	fresh := folder(paste("Fresh00000"), time.Now(), time.Now())
	linked := folder(filepath.Join(root, "linked"), dayOld, dayOld)
	if err := os.Symlink(filepath.Dir(linked), paste("Symlink000")); err != nil {
		t.Fatal(err)
	}
	other := folder(filepath.Join(root, "ibudo-paste-other"), dayOld, dayOld)
	if output, err := exec.Command("/bin/sh", "-c", "set -eu; "+sshPasteSweep(root)).CombinedOutput(); err != nil || len(output) != 0 {
		t.Fatal(err, string(output))
	}
	if _, err := os.Stat(filepath.Dir(stale)); !os.IsNotExist(err) {
		t.Fatal("day-old paste folder retained", err)
	}
	for _, kept := range []string{written, fresh, linked, other} {
		if _, err := os.Stat(kept); err != nil {
			t.Error("removed", kept, err)
		}
	}
}

func TestSSHPastePathCannotEscapeOwnedDirectory(t *testing.T) {
	t.Parallel()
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
