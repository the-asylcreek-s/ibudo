package server

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"os"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
)

func TestAuthenticatedFilesystemRead(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.WriteFile(root+"/file", []byte("preview"), 0600); err != nil {
		t.Fatal(err)
	}
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	hello, _ := json.Marshal(client)
	payload, _ := json.Marshal(map[string]any{"method": "fs.read", "root": root, "path": root + "/file", "offset": 0, "max_bytes": 65536})
	frame, _ := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: "read", MessageKind: protocol.RequestKind, Payload: payload})
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(append(append(hello, '\n'), frame...)), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64)}); err != nil {
		t.Fatal(err)
	}
	lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
	if len(lines) != 2 {
		t.Fatalf("%s", output.Bytes())
	}
	response, err := protocol.DecodeFrameLine(append(lines[1], '\n'), protocol.Filesystem)
	if err != nil || response.MessageKind != protocol.ResponseKind || !bytes.Contains(response.Payload, []byte(`"text":"preview"`)) {
		t.Fatalf("%+v %v", response, err)
	}
}

func TestFilesystemCancellationDiscardsBlockedResult(t *testing.T) {
	t.Parallel()
	reader := &frameReaderTask{results: make(chan frameReadResult, 4)}
	var output bytes.Buffer
	writer := newOutboundScheduler(&output)
	defer writer.close()
	started := make(chan struct{})
	cancelled := make(chan struct{})
	nextStarted := make(chan struct{})
	finished := make(chan error, 1)
	go func() {
		finished <- serveFilesystem(reader, writer, protocol.NewTransportState(protocol.Filesystem), func(ctx context.Context, payload []byte) ([]byte, string) {
			if string(payload) == `{"method":"blocked"}` {
				close(started)
				<-ctx.Done()
				close(cancelled)
			} else {
				close(nextStarted)
			}
			return []byte(`{"ok":true}`), ""
		})
	}()
	send := func(id string, kind protocol.MessageKind, seq uint64, payload []byte) {
		line, err := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: id, MessageKind: kind, Sequence: seq, Payload: payload})
		if err != nil {
			t.Fatal(err)
		}
		reader.results <- frameReadResult{line: line}
	}
	send("blocked", protocol.RequestKind, 0, []byte(`{"method":"blocked"}`))
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("worker did not start")
	}
	send("blocked", protocol.CancellationKind, 1, nil)
	send("next", protocol.RequestKind, 0, []byte(`{}`))
	send("next", protocol.CancellationKind, 1, nil)
	<-nextStarted
	select {
	case <-cancelled:
	case <-time.After(time.Second):
		t.Fatal("cancellation did not reach the worker")
	}
	reader.results <- frameReadResult{err: io.EOF}
	select {
	case err := <-finished:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("cancellation blocked ingestion")
	}
	if bytes.Contains(output.Bytes(), []byte(`"requestID":"blocked"`)) {
		t.Fatalf("cancelled response emitted: %s", output.Bytes())
	}
}

func TestAuthenticatedFilesystemByteRead(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	content := bytes.Repeat([]byte{0, 0xff, 0x80, 0x01}, 16384)
	if err := os.WriteFile(root+"/file", content, 0600); err != nil {
		t.Fatal(err)
	}
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	hello, _ := json.Marshal(client)
	payload, _ := json.Marshal(map[string]any{"method": "fs.read", "root": root, "path": root + "/file", "offset": 0, "max_bytes": 65536, "encoding": "base64"})
	frame, _ := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: "bytes", MessageKind: protocol.RequestKind, Payload: payload})
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(append(append(hello, '\n'), frame...)), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64)}); err != nil {
		t.Fatal(err)
	}
	lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
	if len(lines) != 2 {
		t.Fatalf("expected handshake and response, got %d frames", len(lines))
	}
	response, err := protocol.DecodeFrameLine(append(lines[1], '\n'), protocol.Filesystem)
	if err != nil || response.MessageKind != protocol.ResponseKind {
		t.Fatalf("read failed: %v", err)
	}
	var read struct {
		Data     []byte
		Revision string
		HasMore  bool
	}
	if err := json.Unmarshal(response.Payload, &read); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(read.Data, content) || len(read.Revision) != 64 || read.HasMore {
		t.Fatal("byte response changed")
	}
}
