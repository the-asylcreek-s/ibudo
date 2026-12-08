package server

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

type pasteTestReceipt struct {
	ID, Directory, State string
}

func pasteTestCall(t *testing.T, s *server, op string, args map[string]any, code string) pasteTestReceipt {
	t.Helper()
	payload, err := json.Marshal(args)
	if err != nil {
		t.Fatal(err)
	}
	reply := hostExchange(t, s, hostapi.Request{Version: 1, ID: op, Method: "files.paste." + op, Identity: &s.host.identity, Payload: payload})
	if code != "" {
		if reply.Error == nil || reply.Error.Code != code {
			t.Fatalf("%s: wanted %s, got %+v", op, code, reply.Error)
		}
		return pasteTestReceipt{}
	}
	if reply.Error != nil {
		t.Fatalf("%s: %+v", op, reply.Error)
	}
	var result pasteTestReceipt
	if err := json.Unmarshal(reply.Result, &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func TestHostPasteSealsAndAbortsThroughSocket(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("TMPDIR", tmp)
	s, _ := uploadTestServer(t)
	pasteTestCall(t, s, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 33}, "paste_limit")
	png := pasteTestCall(t, s, "begin", map[string]any{"terminalID": "upload", "kind": "png", "count": 1}, "")
	uploadTestCall(t, s, "begin", map[string]any{
		"terminalID": "upload", "stageID": png.ID, "name": "image.png", "size": (64 << 20) + 1, "collision": "keepBoth",
	}, "paste_limit")
	pasteTestCall(t, s, "finish", map[string]any{"id": png.ID, "disposition": "abort"}, "")
	stage := pasteTestCall(t, s, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 1}, "")
	root := filepath.Dir(stage.Directory)
	wantRoot, err := filepath.EvalSymlinks(filepath.Join(tmp, "ibudo-paste"))
	if err != nil || root != wantRoot || filepath.Base(stage.Directory) != stage.ID {
		t.Fatalf("stage escaped staging root: %+v (%v)", stage, err)
	}
	for _, path := range []string{root, stage.Directory} {
		info, err := os.Stat(path)
		if err != nil || info.Mode().Perm() != 0700 {
			t.Fatalf("stage permissions for %q: %v (%v)", path, info, err)
		}
	}

	args := map[string]any{
		"terminalID": "upload", "stageID": stage.ID, "name": "a' b", "size": 5, "collision": "keepBoth",
	}
	id := uploadTestCall(t, s, "begin", args, "").ID
	uploadTestCall(t, s, "cancel", map[string]any{"id": id}, "")
	entries, err := os.ReadDir(stage.Directory)
	if err != nil || len(entries) != 0 {
		t.Fatalf("cancelled upload left entries: %v (%v)", entries, err)
	}
	pasteTestCall(t, s, "finish", map[string]any{"id": stage.ID, "disposition": "keep"}, "incomplete")
	id = uploadTestCall(t, s, "begin", args, "").ID
	data := []byte("first")
	uploadTestCall(t, s, "append", map[string]any{"id": id, "offset": 0, "data": data}, "")
	r := uploadTestCall(t, s, "commit", map[string]any{"id": id, "digest": fmt.Sprintf("%x", sha256.Sum256(data))}, "")
	want := filepath.Join(stage.Directory, "a' b")
	if r.Path != want {
		t.Fatalf("path = %q, want %q", r.Path, want)
	}
	if got, err := os.ReadFile(want); err != nil || string(got) != string(data) {
		t.Fatalf("staged bytes: %q (%v)", got, err)
	}
	stale := time.Now().Add(-5 * time.Minute)
	if err := os.Chtimes(stage.Directory, stale, stale); err != nil {
		t.Fatal(err)
	}
	keep := map[string]any{"id": stage.ID, "disposition": "keep"}
	if sealed := pasteTestCall(t, s, "finish", keep, ""); sealed.State != "sealed" {
		t.Fatalf("keep: %+v", sealed)
	}
	info, err := os.Stat(stage.Directory)
	if err != nil || time.Since(info.ModTime()) > time.Minute {
		t.Fatalf("seal did not refresh mtime: %v (%v)", info, err)
	}
	pasteTestCall(t, s, "finish", keep, "")
	again, err := os.Stat(stage.Directory)
	if err != nil || again.ModTime() != info.ModTime() {
		t.Fatalf("repeat seal changed mtime: %v (%v)", again, err)
	}
	uploadTestCall(t, s, "begin", args, "missing_stage")
	abort := map[string]any{"id": stage.ID, "disposition": "abort"}
	pasteTestCall(t, s, "finish", abort, "")
	pasteTestCall(t, s, "finish", abort, "")
	if _, err := os.Stat(stage.Directory); !os.IsNotExist(err) {
		t.Fatalf("aborted stage remains: %v", err)
	}
}

func TestHostPasteSweepsAgedBatchesAfterRestart(t *testing.T) {
	t.Setenv("TMPDIR", t.TempDir())
	first, _ := uploadTestServer(t)
	makeStage := func(sealed bool) pasteTestReceipt {
		t.Helper()
		stage := pasteTestCall(t, first, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 1}, "")
		if sealed {
			id := uploadTestCall(t, first, "begin", map[string]any{
				"terminalID": "upload", "stageID": stage.ID, "name": "empty", "size": 0, "collision": "keepBoth",
			}, "").ID
			uploadTestCall(t, first, "commit", map[string]any{"id": id, "digest": fmt.Sprintf("%x", sha256.Sum256(nil))}, "")
			pasteTestCall(t, first, "finish", map[string]any{"id": stage.ID, "disposition": "keep"}, "")
		}
		return stage
	}
	freshSealed := makeStage(true)
	expiredSealed := makeStage(true)
	freshUnsealed := makeStage(false)
	expiredUnsealed := makeStage(false)
	for stage, age := range map[pasteTestReceipt]time.Duration{
		freshSealed: time.Hour, expiredSealed: 25 * time.Hour,
		freshUnsealed: time.Minute, expiredUnsealed: 11 * time.Minute,
	} {
		mtime := time.Now().Add(-age)
		if err := os.Chtimes(stage.Directory, mtime, mtime); err != nil {
			t.Fatal(err)
		}
	}
	restarted, _ := uploadTestServer(t)
	restarted.host.uploads.sweepPasteAtStartup()
	for _, expired := range []pasteTestReceipt{expiredSealed, expiredUnsealed} {
		if _, err := os.Stat(expired.Directory); !os.IsNotExist(err) {
			t.Fatalf("expired stage remains: %s (%v)", expired.Directory, err)
		}
	}
	if _, err := os.ReadFile(filepath.Join(freshSealed.Directory, "empty")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(freshUnsealed.Directory); err != nil {
		t.Fatal(err)
	}
	mtime := time.Now().Add(-11 * time.Minute)
	if err := os.Chtimes(freshUnsealed.Directory, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	pasteTestCall(t, restarted, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 1}, "")
	if _, err := os.Stat(freshUnsealed.Directory); !os.IsNotExist(err) {
		t.Fatalf("new staging request kept an expired batch: %v", err)
	}
}

func TestHostPasteSealKeepsAFileNamedLikeTheMarker(t *testing.T) {
	t.Setenv("TMPDIR", t.TempDir())
	s, _ := uploadTestServer(t)
	stage := pasteTestCall(t, s, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 1}, "")
	data := []byte("clipboard file")
	id := uploadTestCall(t, s, "begin", map[string]any{
		"terminalID": "upload", "stageID": stage.ID, "name": ".IBUDO-PASTE-SEALED", "size": len(data), "collision": "keepBoth",
	}, "").ID
	uploadTestCall(t, s, "append", map[string]any{"id": id, "offset": 0, "data": data}, "")
	r := uploadTestCall(t, s, "commit", map[string]any{"id": id, "digest": fmt.Sprintf("%x", sha256.Sum256(data))}, "")
	pasteTestCall(t, s, "finish", map[string]any{"id": stage.ID, "disposition": "keep"}, "")
	if got, err := os.ReadFile(r.Path); err != nil || string(got) != string(data) {
		t.Fatalf("sealing changed the staged file %q: %q (%v)", r.Path, got, err)
	}
}

func TestHostUploadAbandonRemovesPartials(t *testing.T) {
	t.Setenv("TMPDIR", t.TempDir())
	s, _ := uploadTestServer(t)
	stage := pasteTestCall(t, s, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 1}, "")
	uploadTestCall(t, s, "begin", map[string]any{
		"terminalID": "upload", "stageID": stage.ID, "name": "big", "size": 5, "collision": "keepBoth",
	}, "")
	s.host.uploads.abandon()
	entries, err := os.ReadDir(stage.Directory)
	if err != nil || len(entries) != 0 {
		t.Fatalf("abandoned upload left entries: %v (%v)", entries, err)
	}
}

func TestHostUploadBeginRefusedAfterAbandon(t *testing.T) {
	t.Setenv("TMPDIR", t.TempDir())
	s, _ := uploadTestServer(t)
	stage := pasteTestCall(t, s, "begin", map[string]any{"terminalID": "upload", "kind": "files", "count": 1}, "")
	s.host.uploads.abandon()
	uploadTestCall(t, s, "begin", map[string]any{
		"terminalID": "upload", "stageID": stage.ID, "name": "late", "size": 5, "collision": "keepBoth",
	}, "server_stopping")
}
