package server

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/sshprofile"
)

func TestSSHCopyStreamsExistingHelperAndRejectsChangedSource(t *testing.T) {
	t.Parallel()
	catalogRoot := "../../../Ibudo/remote-helpers"
	catalog, err := sshclient.LoadCatalog(catalogRoot)
	if err != nil {
		t.Fatal(err)
	}
	artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
	if err != nil {
		t.Skip(err)
	}
	executable, err := filepath.Abs(filepath.Join(catalogRoot, artifact.Path))
	if err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"publish", "reordered", "midstream", "final_probe"} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			process, err := startSSHHelperCommand(ctx, exec.Command(executable, "serve", "--stdio", "--transport", "filesystem"))
			if err != nil {
				t.Fatal(err)
			}
			reader, err := sshclient.Connect(ctx, process, sshclient.Filesystem, artifact)
			if err != nil {
				t.Fatal(err)
			}
			defer reader.Close()
			source := filepath.Join(t.TempDir(), "source")
			source, _ = filepath.Abs(source)
			data := bytes.Repeat([]byte("copy chunk\x00"), 100000)
			if err := os.WriteFile(source, data, 0600); err != nil {
				t.Fatal(err)
			}
			source, err = filepath.EvalSymlinks(source)
			if err != nil {
				t.Fatal(err)
			}
			starts := 1
			files := newSSHFilesystem(reader, func() (*sshclient.Client, error) {
				starts++
				if mode == "midstream" {
					if err := os.WriteFile(source, []byte("changed"), 0600); err != nil {
						return nil, err
					}
				}
				process, err := startSSHHelperCommand(ctx, exec.Command(executable, "serve", "--stdio", "--transport", "filesystem"))
				if err != nil {
					return nil, err
				}
				return sshclient.Connect(ctx, process, sshclient.Filesystem, artifact)
			})
			defer files.Close()
			initial, err := readSSHCopyFile(ctx, files, source, "", 0, 1)
			if err != nil {
				t.Fatal(err)
			}
			// Exhaust the first transport during the multi-chunk copy, not before it.
			for range 4091 {
				if _, err := readSSHCopyFile(ctx, files, source, initial.Revision, 0, 1); err != nil {
					t.Fatal(err)
				}
			}
			destination := t.TempDir()
			destination, _ = filepath.EvalSymlinks(destination)
			process, err = startSSHHelperCommand(ctx, exec.Command(executable, "internal-upload"))
			if err != nil {
				t.Fatal(err)
			}
			defer process.Close()
			size := int64(len(data))
			upload, err := sshclient.NewUpload(process, sshclient.UploadHeader{OperationID: "11111111-2222-3333-4444-555555555555", Destination: destination, Basename: "source", ExpectedSize: &size, CollisionPolicy: "keepBoth"})
			if err != nil {
				t.Fatal(err)
			}
			j := &sshUploadJob{copy: true, status: sshUploadStatus{State: "receiving", ExpectedSize: size}, upload: upload, cancel: cancel, started: make(chan struct{})}
			close(j.started)
			j.idle = time.AfterFunc(30*time.Second, cancel)
			defer j.idle.Stop()
			var chunks sshFileRequester = files
			if mode == "reordered" {
				held := &heldReads{sshFileRequester: files}
				for i := range held.turns {
					held.turns[i] = make(chan struct{})
				}
				chunks = held
			}
			j.runCopy(ctx, chunks, source, initial.Revision, size, func(ctx context.Context) error {
				if mode == "final_probe" {
					if err := os.WriteFile(source, []byte("changed"), 0600); err != nil {
						return err
					}
				}
				_, err := validateSSHCopySource(ctx, files, source, initial.Revision, size)
				return err
			})
			if starts != 2 {
				t.Fatal("filesystem did not renew during copy", starts)
			}
			if mode == "midstream" || mode == "final_probe" {
				if mode == "midstream" && (j.status.Received <= 0 || j.status.Received >= size) {
					t.Fatalf("source did not change between chunks: %+v", j.status)
				}
				if j.status.State != "failed" || j.status.Error != "source_changed" {
					t.Fatalf("want failed/source_changed, got %+v", j.status)
				}
				if _, err := os.Stat(filepath.Join(destination, "source")); !os.IsNotExist(err) {
					t.Fatal("published changed source", err)
				}
			} else {
				if j.status.State != "completed" {
					t.Fatal(j.status)
				}
				actual, err := os.ReadFile(filepath.Join(destination, "source"))
				if err != nil || !bytes.Equal(actual, data) {
					t.Fatal("copy content mismatch", err)
				}
			}
		})
	}
}

// heldReads completes the first full window of chunk reads highest offset first, so a copy
// finishes only if they run concurrently and their data is appended by offset. The window opens
// after the first chunk.
type heldReads struct {
	sshFileRequester
	arrived atomic.Int32
	turns   [sshCopyReadWindow]chan struct{}
}

func (h *heldReads) Request(ctx context.Context, channel sshclient.Channel, payload []byte) (sshclient.Frame, error) {
	frame, err := h.sshFileRequester.Request(ctx, channel, payload)
	var request struct {
		Offset   int64 `json:"offset"`
		MaxBytes int   `json:"max_bytes"`
	}
	if json.Unmarshal(payload, &request) != nil || request.MaxBytes != sshCopyReadSize || request.Offset == 0 || request.Offset > sshCopyReadWindow*sshCopyReadSize {
		return frame, err
	}
	index := request.Offset/sshCopyReadSize - 1
	if h.arrived.Add(1) == sshCopyReadWindow {
		close(h.turns[sshCopyReadWindow-1])
	}
	select {
	case <-h.turns[index]:
	case <-ctx.Done():
		return sshclient.Frame{}, ctx.Err()
	}
	if index > 0 {
		defer close(h.turns[index-1])
	}
	return frame, err
}

// acceptingUpload answers an upload's header and then takes every byte.
type acceptingUpload struct{ io.Reader }

func (acceptingUpload) Write(data []byte) (int, error) { return len(data), nil }
func (acceptingUpload) Close() error                   { return nil }

func TestEightSSHCopiesShareASlowLinkWithoutTimingOut(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const size = 10 * sshCopyReadSize
		var mu sync.Mutex
		free := time.Now()
		// One link carries every read in turn, a chunk every 1.5 s: about 60 KB/s as base64.
		link := sshCopyTestReader(func(ctx context.Context, _ sshclient.Channel, payload []byte) (sshclient.Frame, error) {
			var request struct {
				Offset   int64 `json:"offset"`
				MaxBytes int   `json:"max_bytes"`
			}
			if err := json.Unmarshal(payload, &request); err != nil {
				return sshclient.Frame{}, err
			}
			mu.Lock()
			if now := time.Now(); free.Before(now) {
				free = now
			}
			free = free.Add(1500 * time.Millisecond)
			wait := time.Until(free)
			mu.Unlock()
			select {
			case <-time.After(wait):
			case <-ctx.Done():
				return sshclient.Frame{}, ctx.Err()
			}
			reply, err := json.Marshal(sshCopyRead{Kind: "file", Size: size, Offset: request.Offset, Encoding: "base64", Data: make([]byte, request.MaxBytes), Revision: "revision"})
			return sshclient.Frame{MessageKind: "response", Payload: reply}, err
		})
		var copies sync.WaitGroup
		for range 8 {
			copies.Go(func() {
				ctx, cancel := context.WithCancel(context.Background())
				defer cancel()
				expected := int64(size)
				upload, err := sshclient.NewUpload(acceptingUpload{strings.NewReader(`{"type":"ready","operationID":"11111111-2222-3333-4444-555555555555","bytes":0}` + "\n")}, sshclient.UploadHeader{OperationID: "11111111-2222-3333-4444-555555555555", Destination: "/tmp", Basename: "source", ExpectedSize: &expected, CollisionPolicy: "keepBoth"})
				if err != nil {
					t.Error(err)
					return
				}
				j := &sshUploadJob{copy: true, status: sshUploadStatus{State: "receiving", ExpectedSize: size}, upload: upload, cancel: cancel, started: make(chan struct{})}
				close(j.started)
				j.idle = time.AfterFunc(30*time.Second, cancel)
				defer j.idle.Stop()
				// Ending at the final probe is enough: every chunk has arrived by then.
				j.runCopy(ctx, link, "/source", "revision", size, func(context.Context) error { return errSSHCopySourceChanged })
				if j.status.Received != size {
					t.Errorf("copy stopped early: %+v", j.status)
				}
			})
		}
		copies.Wait()
	})
}

type sshCopyTestReader func(context.Context, sshclient.Channel, []byte) (sshclient.Frame, error)

func (f sshCopyTestReader) Request(ctx context.Context, channel sshclient.Channel, payload []byte) (sshclient.Frame, error) {
	return f(ctx, channel, payload)
}

func TestSSHCopyDistinguishesReadFailuresFromSourceChanges(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, helperCode, want string
		err                    error
	}{
		{name: "permission", helperCode: "permission_denied", want: "permission_denied"},
		{name: "timeout", err: context.DeadlineExceeded, want: "transfer_failed"},
		{name: "changed", helperCode: "file_changed", want: "source_changed"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			reader := sshCopyTestReader(func(context.Context, sshclient.Channel, []byte) (sshclient.Frame, error) {
				payload, _ := json.Marshal(map[string]string{"code": tc.helperCode})
				return sshclient.Frame{MessageKind: "error", Payload: payload}, tc.err
			})
			for _, phase := range []string{"chunk", "final_probe"} {
				t.Run(phase, func(t *testing.T) {
					var size int64
					if phase == "chunk" {
						size = 1
					}
					j := &sshUploadJob{status: sshUploadStatus{State: "receiving", ExpectedSize: size}, cancel: func() {}, started: make(chan struct{})}
					close(j.started)
					j.runCopy(context.Background(), reader, "/source", "revision", size, func(ctx context.Context) error {
						if phase == "chunk" {
							t.Fatal("reached final probe after failed chunk")
						}
						_, err := validateSSHCopySource(ctx, reader, "/source", "revision", size)
						return err
					})
					if j.status.State != "failed" || j.status.Error != tc.want {
						t.Fatalf("want failed/%s, got %+v", tc.want, j.status)
					}
				})
			}
		})
	}
}

func TestSSHCopyRejectsSameFileThroughDifferentProfiles(t *testing.T) {
	t.Parallel()
	catalog, err := sshclient.LoadCatalog("../../../Ibudo/remote-helpers")
	if err != nil {
		t.Fatal(err)
	}
	artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
	if err != nil {
		t.Skip(err)
	}
	executable, err := filepath.Abs(filepath.Join("../../../Ibudo/remote-helpers", artifact.Path))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	process, err := startSSHHelperCommand(ctx, exec.Command(executable, "serve", "--stdio", "--transport", "filesystem"))
	if err != nil {
		t.Fatal(err)
	}
	reader, err := sshclient.Connect(ctx, process, sshclient.Filesystem, artifact)
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	files := newSSHFilesystem(reader, nil)
	defer files.Close()
	sourcePath := filepath.Join(t.TempDir(), "source")
	if err := os.WriteFile(sourcePath, []byte("preserve inode and permissions"), 0640); err != nil {
		t.Fatal(err)
	}
	sourcePath, err = filepath.EvalSymlinks(sourcePath)
	if err != nil {
		t.Fatal(err)
	}
	initial, err := readSSHCopyFile(ctx, files, sourcePath, "", 0, 1)
	if err != nil {
		t.Fatal(err)
	}
	before, err := os.Stat(sourcePath)
	if err != nil {
		t.Fatal(err)
	}
	for _, variant := range []string{"address", "port"} {
		t.Run(variant, func(t *testing.T) {
			makeConnection := func(id string) *sshConnection {
				snapshot := testSSHConnectionSnapshot()
				snapshot.Resource.ConnectionID = id
				snapshot.State = sshConnected
				snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: id}
				return &sshConnection{snapshot: snapshot, profile: sshprofile.Profile{Address: "mini"}, helper: &sshHelperSession{context: ctx, filesystem: files}}
			}
			source := makeConnection("source")
			target := makeConnection("target")
			if variant == "address" {
				target.profile.Address = "mini-alias"
			} else {
				port := uint16(2222)
				target.profile.Port = &port
			}
			h := &hostServices{owner: &server{sshConnections: map[string]*sshConnection{"source": source, "target": target}}}
			ref := func(c *sshConnection) sshTransferSession {
				return sshTransferSession{c.snapshot.Resource.ConnectionID, c.snapshot.Resource.Generation, c.snapshot.Helper.SessionID}
			}
			payload, err := json.Marshal(map[string]any{"source": ref(source), "destination": ref(target), "path": sourcePath, "revision": initial.Revision, "size": initial.Size, "directory": filepath.Dir(sourcePath), "collisionPolicy": "replace"})
			if err != nil {
				t.Fatal(err)
			}
			if _, code := h.beginSSHCopy(ctx, payload); code != "same_file" {
				t.Fatalf("expected same_file before upload begins, got %q", code)
			}
			after, err := os.Stat(sourcePath)
			if err != nil || !os.SameFile(before, after) || before.Mode() != after.Mode() {
				t.Fatal("source identity or permissions changed", err)
			}
		})
	}
}

func TestSSHCopyKeepsExecutableAndQuietWritesNoActivity(t *testing.T) {
	t.Parallel()
	catalogRoot := "../../../Ibudo/remote-helpers"
	catalog, err := sshclient.LoadCatalog(catalogRoot)
	if err != nil {
		t.Fatal(err)
	}
	artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
	if err != nil {
		t.Skip(err)
	}
	executable, err := filepath.Abs(filepath.Join(catalogRoot, artifact.Path))
	if err != nil {
		t.Fatal(err)
	}
	for name, test := range map[string]struct {
		mode, want os.FileMode
		quiet      bool
		events     int
	}{
		"script in a folder": {0755, 0700, true, 0},
		"plain file":         {0644, 0600, false, 1},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			process, err := startSSHHelperCommand(ctx, exec.Command(executable, "serve", "--stdio", "--transport", "filesystem"))
			if err != nil {
				t.Fatal(err)
			}
			reader, err := sshclient.Connect(ctx, process, sshclient.Filesystem, artifact)
			if err != nil {
				t.Fatal(err)
			}
			files := newSSHFilesystem(reader, nil)
			defer files.Close()
			source := filepath.Join(t.TempDir(), "source")
			if err := os.WriteFile(source, []byte("#!/bin/sh\n"), 0600); err != nil {
				t.Fatal(err)
			}
			if err := os.Chmod(source, test.mode); err != nil {
				t.Fatal(err)
			}
			source, err = filepath.EvalSymlinks(source)
			if err != nil {
				t.Fatal(err)
			}
			initial, err := readSSHCopyFile(ctx, files, source, "", 0, 1)
			if err != nil {
				t.Fatal(err)
			}
			snapshot := testSSHConnectionSnapshot()
			snapshot.State = sshConnected
			snapshot.Helper = &sshHelperSnapshot{State: "ready", SessionID: "session"}
			helper := &sshHelperSession{context: ctx, filesystem: files, installation: &sshclient.Installation{},
				startUpload: func(ctx context.Context) (*sshHelperProcess, error) {
					return startSSHHelperCommand(ctx, exec.Command(executable, "internal-upload"))
				}}
			connection := &sshConnection{snapshot: snapshot, helper: helper}
			h := ownerActivityHost(t)
			h.owner = &server{sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: connection}}
			ref := sshTransferSession{snapshot.Resource.ConnectionID, snapshot.Resource.Generation, "session"}
			destination := t.TempDir()
			payload, err := json.Marshal(map[string]any{"source": ref, "destination": ref, "path": source, "revision": initial.Revision, "size": initial.Size, "directory": destination, "collisionPolicy": "keepBoth", "quiet": test.quiet})
			if err != nil {
				t.Fatal(err)
			}
			result, code := h.beginSSHCopy(ctx, payload)
			if code != "" {
				t.Fatal(code)
			}
			h.owner.mu.Lock()
			job := connection.uploads[result.(sshUploadStatus).ID]
			h.owner.mu.Unlock()
			status := func() sshUploadStatus {
				job.mu.Lock()
				defer job.mu.Unlock()
				return job.status
			}
			for current := status(); current.State != "completed"; current = status() {
				if current.State == "failed" || ctx.Err() != nil {
					t.Fatalf("copy did not complete: %+v", current)
				}
				time.Sleep(2 * time.Millisecond)
			}
			info, err := os.Stat(filepath.Join(destination, "source"))
			if err != nil {
				t.Fatal(err)
			}
			if info.Mode().Perm() != test.want {
				t.Errorf("mode %v, want %v", info.Mode().Perm(), test.want)
			}
			if rows := ownerActivityRows(t, h); len(rows) != test.events {
				t.Errorf("%d Activity events, want %d: %+v", len(rows), test.events, rows)
			}
		})
	}
}
