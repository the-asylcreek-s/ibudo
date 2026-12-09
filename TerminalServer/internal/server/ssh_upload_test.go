package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"ibudo-remote/sshclient"
	"ibudo-terminal-server/internal/hostapi"
)

func TestSSHUploadChunksAndCommitRetainOnePublication(t *testing.T) {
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
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	process, err := startSSHHelperCommand(ctx, exec.Command(executable, "internal-upload"))
	if err != nil {
		t.Fatal(err)
	}
	defer process.Close()
	destination := t.TempDir()
	data := make([]byte, sshUploadChunkSize)
	for i := range data {
		data[i] = byte(i)
	}
	size := int64(len(data))
	id := "11111111-2222-3333-4444-555555555555"
	upload, err := sshclient.NewUpload(process, sshclient.UploadHeader{OperationID: id, Destination: destination, Basename: "file", ExpectedSize: &size, CollisionPolicy: "keepBoth"})
	if err != nil {
		t.Fatal(err)
	}
	j := &sshUploadJob{status: sshUploadStatus{ID: id, State: "receiving", ExpectedSize: size}, sessionID: "session", upload: upload, cancel: cancel}
	j.idle = time.AfterFunc(30*time.Second, cancel)
	defer j.idle.Stop()
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	c := &sshConnection{snapshot: snapshot, uploads: map[string]*sshUploadJob{id: j}}
	h := &hostServices{owner: &server{sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: c}}}
	call := func(method string, extra map[string]any) sshUploadStatus {
		t.Helper()
		request := map[string]any{"connectionID": snapshot.Resource.ConnectionID, "generation": snapshot.Resource.Generation, "sessionID": "session", "id": id}
		for key, value := range extra {
			request[key] = value
		}
		payload, _ := json.Marshal(request)
		result, code := h.executeSSHUpload(method, payload)
		if code != "" {
			t.Fatal(method, code)
		}
		return result.(sshUploadStatus)
	}
	oversized, _ := json.Marshal(map[string]any{"connectionID": snapshot.Resource.ConnectionID, "generation": snapshot.Resource.Generation, "sessionID": "session", "id": id, "offset": 0, "data": append(data, 0)})
	if _, code := h.executeSSHUpload("ssh.upload.append", oversized); code != "invalid_request" {
		t.Fatal("oversized chunk accepted", code)
	}
	// A full chunk must also fit the request envelope once base64-encoded.
	if full, _ := json.Marshal(map[string]any{"data": data}); len(full) > hostapi.RequestSizeLimit("ssh.upload.append") {
		t.Fatal("full chunk exceeds the request limit", len(full))
	}
	for range 2 {
		status := call("ssh.upload.append", map[string]any{"offset": 0, "data": data})
		if status.Received != size {
			t.Fatal("duplicate chunk advanced size", status)
		}
	}
	digest := sha256.Sum256(data)
	for range 2 {
		call("ssh.upload.commit", map[string]any{"sha256": hex.EncodeToString(digest[:])})
	}
	deadline := time.Now().Add(5 * time.Second)
	for {
		status := call("ssh.upload.status", nil)
		if status.State == "completed" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("upload did not settle", status)
		}
		time.Sleep(time.Millisecond)
	}
	entries, err := os.ReadDir(destination)
	if err != nil || len(entries) != 1 || entries[0].Name() != "file" {
		t.Fatal("duplicate publication", entries, err)
	}
	stored, err := os.ReadFile(filepath.Join(destination, "file"))
	if err != nil || string(stored) != string(data) {
		t.Fatal("wrong upload content", err)
	}
	call("ssh.upload.commit", map[string]any{"sha256": hex.EncodeToString(digest[:])})
	call("ssh.upload.release", nil)
	if len(c.uploads) != 0 {
		t.Fatal("released receipt retained")
	}
}
