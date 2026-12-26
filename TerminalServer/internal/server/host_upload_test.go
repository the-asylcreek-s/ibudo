package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

type uploadTestReceipt struct {
	ID, State, Path         string
	Home, Directory, Source string
	Received                int64
	DestinationIdentity     struct{ Device, Inode uint64 }
}

func uploadTestServer(t *testing.T) (*server, *wireClient) {
	t.Helper()
	s := testServer(t)
	var err error
	s.host, err = newHostServices(s.dir, "upload")
	if err != nil {
		t.Fatal(err)
	}
	s.host.owner = s
	shell := connectTest(t, s)
	shell.send(t, request{
		Op: "attach", Backend: "ghostty", TerminalID: "upload", Cols: 80, Rows: 24,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c",
			`printf 'ready\n'; while IFS= read -r report; do [ -n "$report" ] || break; printf '\033]7;%s\007\nchanged\n' "$report"; done`}},
	})
	snapshot := shell.kind(t, "snapshot")
	if !bytes.Contains(snapshot.Data, []byte("ready")) {
		shell.output(t, "ready")
	}
	t.Cleanup(func() {
		shell.send(t, request{Op: "input", Data: []byte("\n")})
		shell.kind(t, "exited")
		deadline := time.Now().Add(time.Second)
		for {
			s.mu.Lock()
			done := len(s.children) == 0
			s.mu.Unlock()
			if done {
				break
			}
			if time.Now().After(deadline) {
				t.Error("shell exit was not recorded")
				break
			}
			time.Sleep(time.Millisecond)
		}
	})
	return s, shell
}

func uploadTestCall(t *testing.T, s *server, method string, args map[string]any, code string) uploadTestReceipt {
	t.Helper()
	payload, err := json.Marshal(args)
	if err != nil {
		t.Fatal(err)
	}
	response := hostExchange(t, s, hostapi.Request{Version: 1, ID: method, Method: "files.upload." + method, Identity: &s.host.identity, Payload: payload})
	if code != "" {
		if response.Error == nil || response.Error.Code != code {
			t.Fatalf("%s: wanted %s, got %+v", method, code, response.Error)
		}
		return uploadTestReceipt{}
	}
	if response.Error != nil {
		t.Fatalf("%s: %+v", method, response.Error)
	}
	var receipt uploadTestReceipt
	if err := json.Unmarshal(response.Result, &receipt); err != nil {
		t.Fatal(err)
	}
	return receipt
}

func TestHostUploadChunkLimit(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	h, err := newHostServices(s.dir, "upload")
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	const limit = 1 << 20
	data := bytes.Repeat([]byte{0xff}, limit+1)
	begin := uploadTestCall(t, s, "beginHost", map[string]any{
		"directory": dir, "name": "large.bin", "size": len(data), "collision": "keepBoth",
	}, "")
	appendChunk := func(offset int, chunk []byte, code string) uploadTestReceipt {
		t.Helper()
		return uploadTestCall(t, s, "append", map[string]any{"id": begin.ID, "offset": offset, "data": chunk}, code)
	}
	appendChunk(0, data, "invalid_request")
	if receipt := appendChunk(0, data[:limit], ""); receipt.Received != limit {
		t.Fatalf("append receipt: %+v", receipt)
	}
	appendChunk(limit, data[limit:], "")
	result := uploadTestCall(t, s, "commit", map[string]any{
		"id": begin.ID, "digest": fmt.Sprintf("%x", sha256.Sum256(data)),
	}, "")
	if got, err := os.ReadFile(result.Path); err != nil || !bytes.Equal(got, data) {
		t.Fatalf("published bytes differ: %v", err)
	}
	uploadTestCall(t, s, "release", map[string]any{"id": begin.ID}, "")
}

func TestHostUploadDestination(t *testing.T) {
	t.Parallel()
	s, shell := uploadTestServer(t)
	target := map[string]any{"terminalID": "upload"}
	launch := uploadTestCall(t, s, "destination", target, "")
	wantLaunch, err := filepath.EvalSymlinks(filepath.Join(s.dir, "scratch"))
	if err != nil {
		t.Fatal(err)
	}
	if launch.Directory != wantLaunch || launch.Source != "launch" || launch.Home == "" {
		t.Fatalf("launch destination: %+v", launch)
	}
	dir := filepath.Join(wantLaunch, "repo name")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	report := (&url.URL{Scheme: "file", Host: "localhost", Path: dir}).String()
	shell.send(t, request{Op: "input", Data: []byte(report + "\n")})
	shell.output(t, "changed")
	got := uploadTestCall(t, s, "destination", target, "")
	if got.Directory != dir || got.Source != "osc7" {
		t.Fatalf("reported %q: %+v", report, got)
	}
	shell.send(t, request{Op: "input", Data: []byte("file://elsewhere" + dir + "\n")})
	shell.output(t, "changed")
	got = uploadTestCall(t, s, "destination", target, "")
	if got.Directory != "" || got.Source != "unusable" || got.Home != launch.Home {
		t.Fatalf("foreign report became a default: %+v", got)
	}
	verbatim := filepath.Join(wantLaunch, "repo %?#")
	if err := os.Mkdir(verbatim, 0700); err != nil {
		t.Fatal(err)
	}
	shell.send(t, request{Op: "input", Data: []byte("kitty-shell-cwd://localhost" + verbatim + "\n")})
	shell.output(t, "changed")
	got = uploadTestCall(t, s, "destination", target, "")
	if got.Directory != verbatim || got.Source != "osc7" {
		t.Fatalf("verbatim report: %+v", got)
	}
}

func TestHostUploadPublishesAndRecoversReceipts(t *testing.T) {
	t.Parallel()
	s, _ := uploadTestServer(t)
	dir := t.TempDir()
	dir, err := filepath.EvalSymlinks(dir)
	if err != nil {
		t.Fatal(err)
	}
	info := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var caps hostapi.Info
	if err := json.Unmarshal(info.Result, &caps); err != nil {
		t.Fatal(err)
	}
	for _, suffix := range []string{"destination", "begin", "beginHost", "append", "commit", "status", "cancel", "release"} {
		if !slices.Contains(caps.Methods, "files.upload."+suffix) {
			t.Errorf("missing upload method %s", suffix)
		}
	}
	data := bytes.Repeat([]byte("abc"), 15000)
	begin := func(policy string) string {
		t.Helper()
		return uploadTestCall(t, s, "begin", map[string]any{
			"terminalID": "upload", "directory": dir, "name": "a.txt", "size": len(data), "collision": policy,
		}, "").ID
	}
	appendAll := func(id string) {
		t.Helper()
		uploadTestCall(t, s, "append", map[string]any{"id": id, "offset": 1, "data": []byte("wrong offset")}, "invalid_request")
		for offset := 0; offset < len(data); offset += 32768 {
			end := min(offset+32768, len(data))
			r := uploadTestCall(t, s, "append", map[string]any{"id": id, "offset": offset, "data": data[offset:end]}, "")
			if r.Received != int64(end) {
				t.Fatalf("append receipt: %+v", r)
			}
		}
		r := uploadTestCall(t, s, "status", map[string]any{"id": id}, "")
		if r.Received != int64(len(data)) {
			t.Fatalf("status receipt: %+v", r)
		}
	}
	for _, tc := range []struct{ policy, state, name string }{
		{"keepBoth", "published", "a.txt"}, {"skip", "skipped", "a.txt"},
		{"keepBoth", "published", "a (1).txt"}, {"replace", "published", "a.txt"},
	} {
		id := begin(tc.policy)
		appendAll(id)
		args := map[string]any{"id": id, "digest": fmt.Sprintf("%x", sha256.Sum256(data))}
		r := uploadTestCall(t, s, "commit", args, "")
		if r.State != tc.state || r.Path != filepath.Join(dir, tc.name) {
			t.Fatalf("%s: %+v", tc.policy, r)
		}
		if again := uploadTestCall(t, s, "commit", args, ""); again != r {
			t.Fatalf("commit receipt changed: %+v != %+v", again, r)
		}
		if status := uploadTestCall(t, s, "status", map[string]any{"id": id}, ""); status != r {
			t.Fatalf("lost commit receipt: %+v", status)
		}
		if cancel := uploadTestCall(t, s, "cancel", map[string]any{"id": id}, ""); cancel != r {
			t.Fatalf("late cancel changed receipt: %+v", cancel)
		}
		if got, err := os.ReadFile(r.Path); err != nil || !bytes.Equal(got, data) {
			t.Fatalf("%s: published bytes differ: %v", tc.policy, err)
		}
		uploadTestCall(t, s, "release", map[string]any{"id": id}, "")
	}
	id := begin("replace")
	appendAll(id)
	uploadTestCall(t, s, "commit", map[string]any{"id": id, "digest": fmt.Sprintf("%x", sha256.Sum256(nil))}, "digest_mismatch")
	id = begin("replace")
	stale := s.host.identity
	stale.Epoch = "previous"
	payload, _ := json.Marshal(map[string]any{"id": id})
	r := hostExchange(t, s, hostapi.Request{Version: 1, ID: "stale", Method: "files.upload.cancel", Identity: &stale, Payload: payload})
	if r.Error == nil || r.Error.Code != "stale_identity" {
		t.Fatalf("stale identity: %+v", r.Error)
	}
	uploadTestCall(t, s, "cancel", map[string]any{"id": id}, "")
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 2 {
		t.Fatalf("leftover entries: %v (%v)", entries, err)
	}
}

func TestHostUploadRejectsReplacedDirectory(t *testing.T) {
	t.Parallel()
	s, _ := uploadTestServer(t)
	dir := filepath.Join(t.TempDir(), "destination")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	id := uploadTestCall(t, s, "begin", map[string]any{
		"terminalID": "upload", "directory": dir, "name": "a.txt", "size": 0, "collision": "replace",
	}, "").ID
	if err := os.Rename(dir, dir+"-moved"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	uploadTestCall(t, s, "commit", map[string]any{"id": id, "digest": fmt.Sprintf("%x", sha256.Sum256(nil))}, "stale_destination")
	for _, folder := range []string{dir, dir + "-moved"} {
		entries, err := os.ReadDir(folder)
		if err != nil || len(entries) != 0 {
			t.Fatalf("%s: leftover entries %v (%v)", folder, entries, err)
		}
	}
}

func TestHostUploadBeginRejectsReplacedBatchDirectory(t *testing.T) {
	t.Parallel()
	s, _ := uploadTestServer(t)
	dir := filepath.Join(t.TempDir(), "destination")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	var stat syscall.Stat_t
	if err := syscall.Stat(dir, &stat); err != nil {
		t.Fatal(err)
	}
	args := map[string]any{
		"terminalID": "upload", "directory": dir, "name": "a.txt", "size": 0, "collision": "replace",
	}
	first := uploadTestCall(t, s, "begin", args, "")
	if first.DestinationIdentity.Device != uint64(stat.Dev) || first.DestinationIdentity.Inode != stat.Ino {
		t.Fatalf("first begin returned the wrong folder identity: %+v", first.DestinationIdentity)
	}
	uploadTestCall(t, s, "commit", map[string]any{
		"id": first.ID, "digest": fmt.Sprintf("%x", sha256.Sum256(nil)),
	}, "")
	uploadTestCall(t, s, "release", map[string]any{"id": first.ID}, "")
	// Keep the old directory around so the filesystem cannot reuse its inode.
	if err := os.Rename(dir, dir+"-moved"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	args["name"] = "b.txt"
	args["destinationIdentity"] = first.DestinationIdentity
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	uploadTestCall(t, s, "begin", args, "stale_destination")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	uploadTestCall(t, s, "begin", args, "stale_destination")
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) != 0 {
		t.Fatalf("replacement directory has entries %v (%v)", entries, err)
	}
	delete(args, "destinationIdentity")
	legacy := uploadTestCall(t, s, "begin", args, "")
	uploadTestCall(t, s, "release", map[string]any{"id": legacy.ID}, "")
}

func TestHostUploadBeginHost(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	var err error
	s.host, err = newHostServices(s.dir, "upload")
	if err != nil {
		t.Fatal(err)
	}
	s.host.owner = s
	for _, scenario := range []string{"publish", "executable", "replaced directory", "stageID", "relative directory", "missing directory"} {
		t.Run(scenario, func(t *testing.T) {
			dir, err := filepath.EvalSymlinks(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			data := []byte("host upload without a terminal")
			args := map[string]any{"directory": dir, "name": "a.txt", "size": len(data), "collision": "keepBoth"}
			switch scenario {
			case "executable":
				args["executable"] = true
			case "stageID":
				args["stageID"] = "batch"
			case "relative directory":
				args["directory"] = "relative"
			case "missing directory":
				delete(args, "directory")
			}
			if scenario != "publish" && scenario != "executable" && scenario != "replaced directory" {
				uploadTestCall(t, s, "beginHost", args, "invalid_request")
				return
			}
			begin := uploadTestCall(t, s, "beginHost", args, "")
			if begin.State != "staging" || begin.DestinationIdentity.Inode == 0 {
				t.Fatalf("begin receipt: %+v", begin)
			}
			id := map[string]any{"id": begin.ID}
			uploadTestCall(t, s, "append", map[string]any{"id": begin.ID, "offset": 0, "data": data}, "")
			commit := map[string]any{"id": begin.ID, "digest": fmt.Sprintf("%x", sha256.Sum256(data))}
			if scenario == "replaced directory" {
				moved := filepath.Join(t.TempDir(), "moved")
				if err := os.Rename(dir, moved); err != nil {
					t.Fatal(err)
				}
				if err := os.Mkdir(dir, 0700); err != nil {
					t.Fatal(err)
				}
				uploadTestCall(t, s, "commit", commit, "stale_destination")
				for _, folder := range []string{dir, moved} {
					if entries, err := os.ReadDir(folder); err != nil || len(entries) != 0 {
						t.Fatalf("%s: leftover entries %v (%v)", folder, entries, err)
					}
				}
			} else {
				published := uploadTestCall(t, s, "commit", commit, "")
				if published.State != "published" || published.Path != filepath.Join(dir, "a.txt") {
					t.Fatalf("commit receipt: %+v", published)
				}
				if got, err := os.ReadFile(published.Path); err != nil || !bytes.Equal(got, data) {
					t.Fatalf("published bytes differ: %v", err)
				}
				want := os.FileMode(0600)
				if scenario == "executable" {
					want = 0700
				}
				if info, err := os.Stat(published.Path); err != nil || info.Mode().Perm() != want {
					t.Fatalf("mode %v (%v), want %v", info.Mode().Perm(), err, want)
				}
				if status := uploadTestCall(t, s, "status", id, ""); status != published {
					t.Fatalf("lost commit receipt: %+v", status)
				}
			}
			uploadTestCall(t, s, "release", id, "")
			uploadTestCall(t, s, "status", id, "missing_operation")
		})
	}
}
