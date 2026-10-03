package server

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotegit"
)

func TestGitStreamDiscoveryInputAndCancellation(t *testing.T) {
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	root, err := os.MkdirTemp(filepath.Join(home, "Documents"), "ibudo-git-wire-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(root)
	if output, err := exec.Command("git", "-C", root, "init").CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, output)
	}
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	done := make(chan error, 1)
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Git, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64)})
	}()
	defer inputWriter.Close()
	defer outputReader.Close()
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.GitTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	data, _ := json.Marshal(client)
	if _, err := inputWriter.Write(append(data, '\n')); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(outputReader)
	if _, err := reader.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	send := func(id string, kind protocol.MessageKind, sequence uint64, payload any) {
		t.Helper()
		var data []byte
		if payload != nil {
			data, _ = json.Marshal(payload)
		}
		line, err := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.GitChannel, RequestID: id, Sequence: sequence, MessageKind: kind, Payload: data})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := inputWriter.Write(line); err != nil {
			t.Fatal(err)
		}
	}
	read := func() protocol.Frame {
		t.Helper()
		line, err := reader.ReadBytes('\n')
		if err != nil {
			t.Fatal(err)
		}
		frame, err := protocol.DecodeFrameLine(line, protocol.Git)
		if err != nil {
			t.Fatal(err)
		}
		return frame
	}
	send("discover", protocol.RequestKind, 0, remotegit.Request{Method: "git.discover", CWD: root})
	frame := read()
	var discovered remotegit.Result
	if err := json.Unmarshal(frame.Payload, &discovered); err != nil || len(discovered.Repositories) != 1 {
		t.Fatal(string(frame.Payload), err)
	}
	binding := discovered.Repositories[0]
	content := bytes.Repeat([]byte{0, 1, 255, 'x'}, 400000)
	send("hash", protocol.RequestKind, 0, remotegit.Request{Method: "git.run", Repository: binding.Token, Root: binding.Root, Arguments: []string{"hash-object", "--stdin"}, InputBytes: int64(len(content)), TimeoutMS: 5000, StdoutLimit: 1024})
	sequence := uint64(1)
	for offset := 0; offset < len(content); offset += remotegit.ChunkBytes {
		send("hash", protocol.EventKind, sequence, remotegit.Event{Kind: "stdin", Data: content[offset:min(offset+remotegit.ChunkBytes, len(content))]})
		sequence++
	}
	started := false
	var output []byte
	for {
		frame = read()
		if frame.MessageKind == protocol.ResponseKind {
			var result remotegit.Result
			_ = json.Unmarshal(frame.Payload, &result)
			if !result.DidStart || result.ExitCode != 0 {
				t.Fatal(result)
			}
			break
		}
		var event remotegit.Event
		_ = json.Unmarshal(frame.Payload, &event)
		if event.Kind == "started" {
			started = true
		}
		if event.Kind == "stdout" {
			output = append(output, event.Data...)
		}
	}
	if !started || len(output) != 41 {
		t.Fatal("missing started/output", string(output))
	}
	send("cancel", protocol.RequestKind, 0, remotegit.Request{Method: "git.run", Repository: binding.Token, Root: binding.Root, Arguments: []string{"hash-object", "--stdin"}, InputBytes: 500, TimeoutMS: 5000})
	send("cancel", protocol.CancellationKind, 1, nil)
	frame = read()
	var cancelled remotegit.Result
	_ = json.Unmarshal(frame.Payload, &cancelled)
	if cancelled.DidStart || !cancelled.Cancelled {
		t.Fatal(cancelled)
	}
	for index := 0; index < 7; index++ {
		send(fmt.Sprintf("upload-%d", index), protocol.RequestKind, 0, remotegit.Request{Method: "git.run", Repository: binding.Token, Root: binding.Root, Arguments: []string{"hash-object", "--stdin"}, InputBytes: 1, TimeoutMS: 5000})
	}
	for index := 0; index < 4200; index++ {
		id := fmt.Sprintf("stat-%d", index)
		send(id, protocol.RequestKind, 0, remotegit.Request{Method: "git.stat", Repository: binding.Token, Root: binding.Root, Path: "absent"})
		frame := read()
		if frame.RequestID != id || frame.MessageKind != protocol.ResponseKind {
			t.Fatal("connection failed while replacing eighth request", frame)
		}
	}
	inputWriter.Close()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("git helper did not end on EOF")
	}
}
