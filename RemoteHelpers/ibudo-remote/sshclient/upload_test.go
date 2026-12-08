package sshclient

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"

	"ibudo-remote/internal/upload"
)

func TestUploadClientUsesExistingCommitAndCollisionProtocol(t *testing.T) {
	t.Parallel()
	destination := t.TempDir()
	data := []byte("verified file contents")
	size := int64(len(data))
	digest := sha256.Sum256(data)
	for _, name := range []string{"file.txt", "file (1).txt"} {
		clientSide, serverSide := net.Pipe()
		done := make(chan error, 1)
		go func() { defer serverSide.Close(); done <- upload.Run(context.Background(), serverSide, serverSide) }()
		u, err := NewUpload(clientSide, UploadHeader{OperationID: "11111111-2222-3333-4444-555555555555", Destination: destination, Basename: "file.txt", ExpectedSize: &size, CollisionPolicy: "keepBoth"})
		if err != nil {
			t.Fatal(err)
		}
		if err := u.Append(data); err != nil {
			t.Fatal(err)
		}
		reply, err := u.Commit(hex.EncodeToString(digest[:]))
		if err != nil {
			t.Fatal(err)
		}
		if reply.Basename != name || reply.Outcome != "uploaded" {
			t.Fatal(reply)
		}
		u.Close()
		if err := <-done; err != nil {
			t.Fatal(err)
		}
		stored, err := os.ReadFile(filepath.Join(destination, name))
		if err != nil || !bytes.Equal(stored, data) {
			t.Fatal("wrong published bytes", err)
		}
	}
}

type lostUploadResult struct{ writer io.Writer }

func (w lostUploadResult) Write(data []byte) (int, error) {
	if bytes.Contains(data, []byte(`"type":"result"`)) {
		return 0, io.ErrClosedPipe
	}
	return w.writer.Write(data)
}
func TestUploadLostCommitAcknowledgementIsUnconfirmed(t *testing.T) {
	t.Parallel()
	destination := t.TempDir()
	data := []byte("published")
	size := int64(len(data))
	digest := sha256.Sum256(data)
	clientSide, serverSide := net.Pipe()
	done := make(chan error, 1)
	go func() {
		defer serverSide.Close()
		done <- upload.Run(context.Background(), serverSide, lostUploadResult{serverSide})
	}()
	u, err := NewUpload(clientSide, UploadHeader{OperationID: "11111111-2222-3333-4444-555555555555", Destination: destination, Basename: "file", ExpectedSize: &size, CollisionPolicy: "replace"})
	if err != nil {
		t.Fatal(err)
	}
	if err := u.Append(data); err != nil {
		t.Fatal(err)
	}
	_, err = u.Commit(hex.EncodeToString(digest[:]))
	var uncertain *UploadError
	if !errors.As(err, &uncertain) || !uncertain.Unconfirmed {
		t.Fatal("lost ack was not unconfirmed", err)
	}
	u.Close()
	<-done
	stored, err := os.ReadFile(filepath.Join(destination, "file"))
	if err != nil || !bytes.Equal(stored, data) {
		t.Fatal("fixture did not publish", err)
	}
}
