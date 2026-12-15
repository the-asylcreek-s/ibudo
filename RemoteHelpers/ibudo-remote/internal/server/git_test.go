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
	"runtime"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotegit"
)

func TestGitStreamDiscoveryInputAndCancellation(t *testing.T) {
	t.Parallel()
	// The service canonicalises roots, and macOS temp dirs sit behind the /var -> /private/var link.
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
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
	// Conflict input and captures must cross the framing boundary as chunks.
	gitCommand := func(args ...string) {
		t.Helper()
		if out, err := exec.Command("git", append([]string{"-C", root}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("fixture: %v %s", err, out)
		}
	}
	gitCommand("config", "user.name", "Test")
	gitCommand("config", "user.email", "test@example.invalid")
	gitCommand("checkout", "-b", "conflict-main")
	os.WriteFile(filepath.Join(root, "conflict"), []byte("base\n"), 0644)
	gitCommand("add", "conflict")
	gitCommand("commit", "-m", "base")
	gitCommand("checkout", "-b", "conflict-other")
	os.WriteFile(filepath.Join(root, "conflict"), []byte("incoming\n"), 0644)
	gitCommand("commit", "-am", "incoming")
	gitCommand("checkout", "conflict-main")
	os.WriteFile(filepath.Join(root, "conflict"), []byte("current\n"), 0644)
	gitCommand("commit", "-am", "current")
	if exec.Command("git", "-C", root, "merge", "conflict-other").Run() == nil {
		t.Fatal("expected conflict")
	}
	receiveConflict := func(expectedCode string, expectedStarted bool) []byte {
		t.Helper()
		var output []byte
		started := false
		for {
			frame := read()
			if frame.MessageKind == protocol.ResponseKind {
				var result remotegit.Result
				json.Unmarshal(frame.Payload, &result)
				if result.Code != expectedCode || (result.ExitCode == 0) != (expectedCode == "") || len(result.Data) != 0 || result.DidStart != started || started != expectedStarted {
					t.Fatal(result)
				}
				return output
			}
			var event remotegit.Event
			json.Unmarshal(frame.Payload, &event)
			switch event.Kind {
			case "started":
				if started {
					t.Fatal("duplicate started")
				}
				started = true
			case "stdout", "stderr":
				if !started {
					t.Fatal("output before started")
				}
			default:
				t.Fatalf("unexpected event %q", event.Kind)
			}
			if event.Kind == "stdout" {
				output = append(output, event.Data...)
			}
		}
	}
	sendConflictInput := func(id, method string, expected json.RawMessage, data []byte) {
		payload, _ := json.Marshal(struct {
			Expected json.RawMessage `json:"expected"`
			Data     []byte          `json:"data,omitempty"`
		}{expected, data})
		send(id, protocol.RequestKind, 0, remotegit.Request{Method: method, Repository: binding.Token, Root: root, Path: "conflict", InputBytes: int64(len(payload)), TimeoutMS: 30000, StdoutLimit: 16 * 1024 * 1024})
		for offset, sequence := 0, uint64(1); offset < len(payload); offset, sequence = offset+remotegit.ChunkBytes, sequence+1 {
			send(id, protocol.EventKind, sequence, remotegit.Event{Kind: "stdin", Data: payload[offset:min(offset+remotegit.ChunkBytes, len(payload))]})
		}
	}
	send("conflict-read-invalid", protocol.RequestKind, 0, remotegit.Request{Method: "git.conflictRead", Repository: binding.Token, Root: root, Path: "../unsafe", TimeoutMS: 30000, StdoutLimit: 16 * 1024 * 1024})
	receiveConflict("conflict_unsupported", false)
	send("conflict-read", protocol.RequestKind, 0, remotegit.Request{Method: "git.conflictRead", Repository: binding.Token, Root: root, Path: "conflict", TimeoutMS: 30000, StdoutLimit: 16 * 1024 * 1024})
	captured := receiveConflict("", true)
	sendConflictInput("conflict-stage-markers", "git.conflictStage", captured, nil)
	receiveConflict("conflict_unsupported", false)
	sendConflictInput("conflict-replace-binary", "git.replace", captured, []byte{0, 255})
	receiveConflict("conflict_unsupported", true)
	replacement := bytes.Repeat([]byte("resolved"), 200000)
	writeJSON, _ := json.Marshal(struct {
		Expected json.RawMessage `json:"expected"`
		Data     []byte          `json:"data"`
	}{captured, replacement})
	send("conflict-replace", protocol.RequestKind, 0, remotegit.Request{Method: "git.replace", Repository: binding.Token, Root: root, Path: "conflict", InputBytes: int64(len(writeJSON)), TimeoutMS: 30000, StdoutLimit: 16 * 1024 * 1024})
	for offset, sequence := 0, uint64(1); offset < len(writeJSON); offset, sequence = offset+remotegit.ChunkBytes, sequence+1 {
		send("conflict-replace", protocol.EventKind, sequence, remotegit.Event{Kind: "stdin", Data: writeJSON[offset:min(offset+remotegit.ChunkBytes, len(writeJSON))]})
	}
	updated := receiveConflict("", true)
	var decoded struct {
		Data []byte `json:"data"`
	}
	if err := json.Unmarshal(updated, &decoded); err != nil || !bytes.Equal(decoded.Data, replacement) {
		t.Fatal("conflict streamed capture mismatch", err)
	}

	sendConflictInput("conflict-replace-stale", "git.replace", captured, replacement)
	receiveConflict("conflict_stale", false)
	sendConflictInput("conflict-stage", "git.conflictStage", updated, nil)
	receiveConflict("", true)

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

func TestServeGitRestrictsReadsOnDarwin(t *testing.T) {
	t.Parallel()
	service, github := newGitServices()
	defer github.Close()
	if service.RestrictReadCommands != (runtime.GOOS == "darwin") {
		t.Fatalf("RestrictReadCommands = %v on %s", service.RestrictReadCommands, runtime.GOOS)
	}
}
