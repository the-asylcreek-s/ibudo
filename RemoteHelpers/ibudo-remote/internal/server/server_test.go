package server

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
)

func TestSelfCheckIsBoundedAndNormalized(t *testing.T) {
	value, err := SelfCheck("linux", "amd64", strings.Repeat("a", 64))
	if err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	if len(data) > protocol.MaximumFrameBytes || value.Platform != "linux-amd64" {
		t.Fatalf("invalid self-check: %s", data)
	}
}

func TestAuthenticatedCWDReporterGetsAdmissionReceiptBeforeOneWayForward(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-cwd-server-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	home := t.TempDir()
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, RemoteCWDNamespace: remotecwd.DefaultNamespace(home), IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, inputWriter)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	<-ready
	channel := "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
	configuration := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "configure-cwd", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.configure_remote_cwd","channel":"` + channel + `"}`)}
	line, _ := protocol.EncodeFrameLine(configuration)
	if _, err := inputWriter.Write(line); err != nil {
		t.Fatal(err)
	}
	configuredLine, err := stdio.ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	configured, err := protocol.DecodeFrameLine(configuredLine, protocol.Primary)
	if err != nil || configured.MessageKind != protocol.ResponseKind || string(configured.Payload) != `{"configurationGeneration":1,"status":"configured"}` {
		t.Fatalf("configured=%+v err=%v", configured, err)
	}
	reportInput := []byte(channel + "\x00bash\x00reporter-1\x000\x00/srv/app\x00")
	if err := remotecwd.ReportFromStdin(bytes.NewReader(reportInput), home); err != nil {
		t.Fatal(err)
	}
	forwardedLine, err := stdio.ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	forwarded, err := protocol.DecodeFrameLine(forwardedLine, protocol.Primary)
	if err != nil || forwarded.MessageKind != protocol.EventKind || !bytes.Contains(forwarded.Payload, []byte(`"method":"shell.cwd.report"`)) || !bytes.Contains(forwarded.Payload, []byte(`"configurationGeneration":1`)) || !bytes.Contains(forwarded.Payload, []byte(`"path":"/srv/app"`)) {
		t.Fatalf("forwarded=%+v err=%v", forwarded, err)
	}
	shutdownPrimary(t, inputWriter, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestPrimaryHandshakeKeepsStaticCapabilitiesWhenIngressCreationFails(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	clientLine, _ := json.Marshal(client)
	var output bytes.Buffer
	err := Serve(&output, bytes.NewReader(append(clientLine, '\n')), Options{Transport: protocol.Primary, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), IngressBase: filepath.Join(t.TempDir(), "missing", "base")})
	if err != nil {
		t.Fatal(err)
	}
	var hello protocol.ServerHello
	if err := json.Unmarshal(bytes.TrimSpace(output.Bytes()), &hello); err != nil {
		t.Fatal(err)
	}
	if !containsAll([]protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, hello.SupportedCapabilities) {
		t.Fatalf("capabilities=%v", hello.SupportedCapabilities)
	}
}

func TestControlHealthReportsIngressFailureAndShutdownIsGraceful(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	clientLine, _ := json.Marshal(client)
	health := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "health", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	healthLine, _ := protocol.EncodeFrameLine(health)
	shutdown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "shutdown", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.shutdown"}`)}
	shutdownLine, _ := protocol.EncodeFrameLine(shutdown)
	input := append(append(append(clientLine, '\n'), healthLine...), shutdownLine...)
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Primary, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), IngressBase: filepath.Join(t.TempDir(), "missing")}); err != nil {
		t.Fatal(err)
	}
	lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
	if len(lines) != 3 {
		t.Fatalf("lines=%d: %s", len(lines), output.Bytes())
	}
	healthResponse, err := protocol.DecodeFrameLine(append(lines[1], '\n'), protocol.Primary)
	if err != nil || healthResponse.MessageKind != protocol.ResponseKind || !bytes.Contains(healthResponse.Payload, []byte(`"ingressAvailable":false`)) {
		t.Fatalf("health=%s err=%v", lines[1], err)
	}
	shutdownResponse, err := protocol.DecodeFrameLine(append(lines[2], '\n'), protocol.Primary)
	if err != nil || !bytes.Contains(shutdownResponse.Payload, []byte("shutting_down")) {
		t.Fatalf("shutdown=%s err=%v", lines[2], err)
	}
}

func TestPrimaryDefaultIngressIgnoresLongTMPDIR(t *testing.T) {
	longTemp := filepath.Join(t.TempDir(), strings.Repeat("x", 96))
	if err := os.MkdirAll(longTemp, 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TMPDIR", longTemp)
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	clientLine, _ := json.Marshal(client)
	health := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "health", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	healthLine, _ := protocol.EncodeFrameLine(health)
	shutdown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "shutdown", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.shutdown"}`)}
	shutdownLine, _ := protocol.EncodeFrameLine(shutdown)
	input := append(append(append(clientLine, '\n'), healthLine...), shutdownLine...)
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Primary, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), RemoteCWDNamespace: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
	healthResponse, err := protocol.DecodeFrameLine(append(lines[1], '\n'), protocol.Primary)
	if err != nil || healthResponse.MessageKind != protocol.ResponseKind || !bytes.Contains(healthResponse.Payload, []byte(`"ingressAvailable":true`)) {
		t.Fatalf("health=%s err=%v", lines[1], err)
	}
}

func TestRemoteCWDConfigurationErrorsAreTypedAndPathFree(t *testing.T) {
	channel := "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
	ingressBase, err := os.MkdirTemp("/tmp", "ibudo-cwd-errors-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(ingressBase)
	blockedParent := filepath.Join(t.TempDir(), "blocked")
	if err := os.WriteFile(blockedParent, []byte("blocked"), 0o600); err != nil {
		t.Fatal(err)
	}
	tests := []struct {
		name      string
		options   Options
		errorCode string
		secret    string
	}{
		{
			name:      "ingress unavailable",
			options:   Options{IngressBase: filepath.Join(t.TempDir(), "missing")},
			errorCode: "ingress_unavailable",
			secret:    "missing",
		},
		{
			name:      "publication failed",
			options:   Options{IngressBase: ingressBase, RemoteCWDNamespace: filepath.Join(blockedParent, "remote-cwd-v1")},
			errorCode: "remote_cwd_configuration_failed",
			secret:    blockedParent,
		},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
			clientLine, _ := json.Marshal(client)
			configure := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "configure", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.configure_remote_cwd","channel":"` + channel + `"}`)}
			configureLine, _ := protocol.EncodeFrameLine(configure)
			shutdown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "shutdown", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.shutdown"}`)}
			shutdownLine, _ := protocol.EncodeFrameLine(shutdown)
			input := append(append(append(clientLine, '\n'), configureLine...), shutdownLine...)
			var output bytes.Buffer
			options := test.options
			options.Transport = protocol.Primary
			options.Platform = "linux-amd64"
			options.BuildDigest = strings.Repeat("a", 64)
			if err := Serve(&output, bytes.NewReader(input), options); err != nil {
				t.Fatal(err)
			}
			lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
			response, err := protocol.DecodeFrameLine(append(lines[1], '\n'), protocol.Primary)
			if err != nil || response.MessageKind != protocol.ErrorKind || !bytes.Contains(response.Payload, []byte(`"code":"`+test.errorCode+`"`)) {
				t.Fatalf("response=%s err=%v", lines[1], err)
			}
			if bytes.Contains(response.Payload, []byte(test.secret)) {
				t.Fatalf("response leaked path: %s", response.Payload)
			}
		})
	}
}

func TestClientCancellationKeepsTransportAvailableForNextRequest(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	clientLine, _ := json.Marshal(client)
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: "cancel-me", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"fs.unknown"}`)}
	requestLine, _ := protocol.EncodeFrameLine(request)
	cancellationLine := []byte("{\"protocolVersion\":1,\"channel\":\"filesystem\",\"requestID\":\"cancel-me\",\"sequence\":1,\"messageKind\":\"cancellation\",\"payload\":\"\"}\n")
	next := protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: "after-cancel", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"fs.unknown"}`)}
	nextLine, _ := protocol.EncodeFrameLine(next)
	input := append(append(append(append(clientLine, '\n'), requestLine...), cancellationLine...), nextLine...)
	var output bytes.Buffer

	if err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64)}); err != nil {
		t.Fatal(err)
	}
	lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
	if len(lines) != 3 {
		t.Fatalf("lines=%d: %s", len(lines), output.Bytes())
	}
	response, err := protocol.DecodeFrameLine(append(lines[2], '\n'), protocol.Filesystem)
	if err != nil || response.RequestID != next.RequestID {
		t.Fatalf("response=%v err=%v", response, err)
	}
}

func TestFilesystemNeverCreatesIngress(t *testing.T) {
	base := t.TempDir()
	called := false
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	line, _ := json.Marshal(client)
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(append(line, '\n')), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(string) { called = true }}); err != nil {
		t.Fatal(err)
	}
	entries, err := os.ReadDir(base)
	if err != nil {
		t.Fatal(err)
	}
	if called || len(entries) != 0 {
		t.Fatalf("filesystem ingress called=%v entries=%d", called, len(entries))
	}
}

func TestBoundedLineRejectsOversizedAndUnterminatedInput(t *testing.T) {
	oversized := append(bytes.Repeat([]byte{'x'}, protocol.MaximumFrameBytes), '\n')
	if _, err := readBoundedLine(bufio.NewReaderSize(bytes.NewReader(oversized), 64*1024)); err == nil {
		t.Fatal("newline oversized input accepted")
	}
	unterminated := bytes.Repeat([]byte{'x'}, protocol.MaximumFrameBytes+1)
	if _, err := readBoundedLine(bufio.NewReaderSize(bytes.NewReader(unterminated), 64*1024)); err == nil {
		t.Fatal("unterminated oversized input accepted")
	}
}

func TestHandshakeBuffersAreWipedAndPipelinedFirstFrameIsPreserved(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	hello, _ := json.Marshal(client)
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: "pipelined", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"fs.unknown"}`)}
	requestLine, _ := protocol.EncodeFrameLine(request)
	input := append(append(hello, '\n'), requestLine...)
	wiped := false
	var output bytes.Buffer
	err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), HandshakeWiped: func(rawZero, challengeZero, secretZero bool) { wiped = rawZero && challengeZero && secretZero }})
	if err != nil {
		t.Fatal(err)
	}
	if !wiped {
		t.Fatal("handshake secret buffers were not wiped")
	}
	if !bytes.Contains(output.Bytes(), []byte("pipelined")) {
		t.Fatalf("pipelined frame lost: %s", output.Bytes())
	}
}

func TestHandshakeRejectsTrailingJSONAndWipesDecodedBuffers(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	hello, _ := json.Marshal(client)
	input := append(append(hello, []byte(` {}`)...), '\n')
	wipeCount := 0
	wiped := false
	var output bytes.Buffer
	err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), HandshakeWiped: func(rawZero, challengeZero, secretZero bool) {
		wipeCount++
		wiped = rawZero && challengeZero && secretZero
	}})
	if err == nil || err.Error() != "malformed client hello" {
		t.Fatalf("error=%v", err)
	}
	if wipeCount != 1 || !wiped {
		t.Fatalf("wipe count=%d complete=%v", wipeCount, wiped)
	}
	if output.Len() != 0 {
		t.Fatalf("unexpected output=%q", output.Bytes())
	}
}

func TestLargeHandshakeUsesOneFixedBackingBufferAndWipesIt(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	hello, _ := json.Marshal(client)
	input := append(append(hello, bytes.Repeat([]byte{' '}, 512*1024)...), '\n')
	var observation HandshakeBufferObservation
	var output bytes.Buffer
	err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), HandshakeBufferWiped: func(value HandshakeBufferObservation) { observation = value }})
	if err != nil {
		t.Fatal(err)
	}
	if observation.Initial == nil || observation.Initial != observation.Final {
		t.Fatal("handshake backing buffer changed")
	}
	if observation.Capacity != protocol.MaximumFrameBytes+1 {
		t.Fatalf("capacity=%d", observation.Capacity)
	}
	if !observation.EntireBufferZero {
		t.Fatal("handshake backing buffer retained bytes")
	}
}

func TestOversizedHandshakeWipesFixedBackingBuffer(t *testing.T) {
	input := bytes.Repeat([]byte{'x'}, protocol.MaximumFrameBytes+1)
	var observation HandshakeBufferObservation
	err := Serve(io.Discard, bytes.NewReader(input), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), HandshakeBufferWiped: func(value HandshakeBufferObservation) { observation = value }})
	if err == nil || err.Error() != "oversized frame" {
		t.Fatalf("error=%v", err)
	}
	if observation.Initial == nil || observation.Initial != observation.Final {
		t.Fatal("oversize path changed handshake backing buffer")
	}
	if observation.Capacity != protocol.MaximumFrameBytes+1 || !observation.EntireBufferZero {
		t.Fatalf("capacity=%d wiped=%v", observation.Capacity, observation.EntireBufferZero)
	}
}

func TestIngressHandshakeIdleAndResponseDeadlinesFreeClients(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-deadline-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	options := Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }, IngressHandshakeTimeout: 30 * time.Millisecond, IngressIdleTimeout: 40 * time.Millisecond, IngressResponseTimeout: 40 * time.Millisecond}
	go func() { done <- Serve(outputWriter, inputReader, options) }()
	writeClientHello(t, inputWriter)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	path := <-ready
	silent := make([]net.Conn, 0, maximumIngressConnections)
	for index := 0; index < maximumIngressConnections; index++ {
		connection, err := net.Dial("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		silent = append(silent, connection)
	}
	time.Sleep(80 * time.Millisecond)
	for _, connection := range silent {
		connection.Close()
	}
	idle := connectIngress(t, path)
	time.Sleep(80 * time.Millisecond)
	idle.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := idle.Read(make([]byte, 1)); err == nil {
		t.Fatal("idle ingress remained open")
	}
	idle.Close()
	pending := connectIngress(t, path)
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "deadline-pending", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
	line, _ := protocol.EncodeFrameLine(request)
	pending.Write(line)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	time.Sleep(80 * time.Millisecond)
	pending.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := pending.Read(make([]byte, 1)); err == nil {
		t.Fatal("response deadline did not close ingress")
	}
	pending.Close()
	fresh := connectIngress(t, path)
	fresh.Close()
	shutdownPrimary(t, inputWriter, stdio)
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("deadline clients leaked shutdown")
	}
}

func TestPrimaryStartupCleansConfirmedStaleIngress(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-server-cleanup-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	directory := filepath.Join(base, "ibudo-ingress-dddddddddddddddddddddddddddddddd")
	if err := os.Mkdir(directory, 0700); err != nil {
		t.Fatal(err)
	}
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: filepath.Join(directory, "remote-tool-v1.sock"), Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	listener.SetUnlinkOnClose(false)
	if err := os.Chmod(filepath.Join(directory, "remote-tool-v1.sock"), 0600); err != nil {
		t.Fatal(err)
	}
	listener.Close()
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	line, _ := json.Marshal(client)
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(append(line, '\n')), Options{Transport: protocol.Primary, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64), IngressBase: base}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(directory); !os.IsNotExist(err) {
		t.Fatalf("stale ingress remains: %v", err)
	}
}

func TestPrimaryIngressHandshakeBridgesRequestAndResponseThenUnlinks(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-server-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }})
	}()
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	json.NewEncoder(inputWriter).Encode(client)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	socketPath := <-ready
	invalid, err := net.Dial("unix", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	invalid.SetDeadline(time.Now().Add(time.Second))
	json.NewEncoder(invalid).Encode(map[string]any{"protocolVersion": 2, "channel": "remote_tool"})
	if _, err := bufio.NewReader(invalid).ReadBytes('\n'); err == nil {
		t.Fatal("invalid ingress handshake accepted")
	}
	invalid.Close()
	connection, err := net.Dial("unix", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	defer connection.Close()
	json.NewEncoder(connection).Encode(map[string]any{"protocolVersion": 1, "channel": "remote_tool"})
	socketReader := bufio.NewReader(connection)
	if _, err := socketReader.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "tool-bridge", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"tool.unknown"}`)}
	encoded, _ := protocol.EncodeFrameLine(request)
	connection.Write(encoded)
	forwardedLine, err := stdio.ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	forwarded, err := protocol.DecodeFrameLine(forwardedLine, protocol.Primary)
	if err != nil || forwarded.RequestID != request.RequestID {
		t.Fatalf("forwarded=%v err=%v", forwarded, err)
	}
	response := request
	response.Sequence = 1
	response.MessageKind = protocol.ErrorKind
	response.Payload = []byte(`{"code":"unsupported_method","message":"method is not supported"}`)
	responseLine, _ := protocol.EncodeFrameLine(response)
	inputWriter.Write(responseLine)
	returnedLine, err := socketReader.ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	returned, err := protocol.DecodeFrameLine(returnedLine, protocol.Primary)
	if err != nil || returned.RequestID != request.RequestID {
		t.Fatalf("returned=%v err=%v", returned, err)
	}
	connection.SetDeadline(time.Now().Add(time.Second))
	connection.Write([]byte(`{"protocolVersion":1,"channel":"filesystem","requestID":"bad","sequence":0,"messageKind":"request","payload":"e30="}` + "\n"))
	if _, err := socketReader.ReadBytes('\n'); err == nil {
		t.Fatal("invalid ingress channel remained open")
	}
	shutdown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "shutdown-live", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.shutdown"}`)}
	shutdownLine, _ := protocol.EncodeFrameLine(shutdown)
	inputWriter.Write(shutdownLine)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	inputWriter.Close()
	if _, err := os.Lstat(filepath.Dir(socketPath)); !os.IsNotExist(err) {
		t.Fatalf("ingress remains: %v", err)
	}
}

func TestDisconnectedIngressLateResponseDoesNotTerminateControl(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-late-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, inputWriter)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	connection := connectIngress(t, <-ready)
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "abandoned", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
	requestLine, _ := protocol.EncodeFrameLine(request)
	connection.Write(requestLine)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	connection.Close()
	time.Sleep(25 * time.Millisecond)
	late := request
	late.Sequence = 1
	late.MessageKind = protocol.ErrorKind
	lateLine, _ := protocol.EncodeFrameLine(late)
	inputWriter.Write(lateLine)
	health := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "health-after-late", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	healthLine, _ := protocol.EncodeFrameLine(health)
	inputWriter.Write(healthLine)
	responseLine, err := stdio.ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	response, err := protocol.DecodeFrameLine(responseLine, protocol.Primary)
	if err != nil || response.RequestID != health.RequestID {
		t.Fatalf("response=%v err=%v", response, err)
	}
	shutdownPrimary(t, inputWriter, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestTrueUnknownRemoteResponseFailsClosed(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	hello, _ := json.Marshal(client)
	unknown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "never-owned", Sequence: 1, MessageKind: protocol.ErrorKind, Payload: []byte(`{}`)}
	line, _ := protocol.EncodeFrameLine(unknown)
	var output bytes.Buffer
	err := Serve(&output, bytes.NewReader(append(append(hello, '\n'), line...)), Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: filepath.Join(t.TempDir(), "missing")})
	if err == nil {
		t.Fatal("true unknown response accepted")
	}
}

func TestRepeatedIngressDisconnectsFreePendingCapacity(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-cycle-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, inputWriter)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	path := <-ready
	for index := 0; index < 40; index++ {
		connection := connectIngress(t, path)
		request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: fmt.Sprintf("cycle-%d", index), Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
		line, _ := protocol.EncodeFrameLine(request)
		connection.Write(line)
		if _, err := stdio.ReadBytes('\n'); err != nil {
			t.Fatal(err)
		}
		connection.Close()
		time.Sleep(time.Millisecond)
	}
	fresh := connectIngress(t, path)
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "after-cycles", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
	line, _ := protocol.EncodeFrameLine(request)
	fresh.Write(line)
	forwarded, err := stdio.ReadBytes('\n')
	if err != nil || !bytes.Contains(forwarded, []byte("after-cycles")) {
		t.Fatalf("forwarded=%s err=%v", forwarded, err)
	}
	fresh.Close()
	shutdownPrimary(t, inputWriter, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestSlowIngressReaderCannotBlockControlOrShutdown(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-slow-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	outputReader, outputWriter := io.Pipe()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(outputWriter, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, inputWriter)
	stdio := bufio.NewReader(outputReader)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	connection := connectIngress(t, <-ready)
	requests := make([]protocol.Frame, 0, 8)
	for index := 0; index < 8; index++ {
		request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: fmt.Sprintf("slow-%d", index), Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
		requests = append(requests, request)
		line, _ := protocol.EncodeFrameLine(request)
		connection.Write(line)
		if _, err := stdio.ReadBytes('\n'); err != nil {
			t.Fatal(err)
		}
	}
	for _, request := range requests {
		response := request
		response.Sequence = 1
		response.MessageKind = protocol.ErrorKind
		response.Payload = bytes.Repeat([]byte{'x'}, 600*1024)
		responseLine, _ := protocol.EncodeFrameLine(response)
		if _, err := inputWriter.Write(responseLine); err != nil {
			t.Fatal(err)
		}
	}
	health := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "health-slow", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	healthLine, _ := protocol.EncodeFrameLine(health)
	if _, err := inputWriter.Write(healthLine); err != nil {
		t.Fatal(err)
	}
	control := make(chan []byte, 1)
	go func() { line, _ := stdio.ReadBytes('\n'); control <- line }()
	select {
	case line := <-control:
		if !bytes.Contains(line, []byte("health-slow")) {
			t.Fatalf("control=%s", line)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("slow ingress blocked control")
	}
	shutdownPrimary(t, inputWriter, stdio)
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("slow ingress blocked shutdown")
	}
	connection.Close()
}

func TestBlockedStdoutPrioritizesControlAfterResume(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-out-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	output := newHandshakeThenGatedWriter()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(output, inputReader, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, inputWriter)
	readOutputLine(t, output.lines, "")
	connection := connectIngress(t, <-ready)
	defer connection.Close()
	for index := 0; index < 32; index++ {
		request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: fmt.Sprintf("stdout-flood-%d", index), Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
		line, _ := protocol.EncodeFrameLine(request)
		if _, err := connection.Write(line); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case <-output.blocked:
	case <-time.After(time.Second):
		t.Fatal("stdout did not block")
	}
	health := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "health-blocked-stdout", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.health"}`)}
	healthLine, _ := protocol.EncodeFrameLine(health)
	if _, err := inputWriter.Write(healthLine); err != nil {
		t.Fatal(err)
	}
	output.resume()
	readOutputLine(t, output.lines, "health-blocked-stdout")

	shutdown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: "shutdown-blocked-stdout", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.shutdown"}`)}
	shutdownLine, _ := protocol.EncodeFrameLine(shutdown)
	if _, err := inputWriter.Write(shutdownLine); err != nil {
		t.Fatal(err)
	}
	readOutputLine(t, output.lines, "shutdown-blocked-stdout")
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("shutdown remained blocked after stdout resumed")
	}
}

func TestUnsupportedStdoutDeadlineFailsServeAndCleansIngress(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-timeout-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	inputReader, inputWriter := io.Pipe()
	defer inputWriter.Close()
	trackedInput := newTrackingReadCloser(inputReader)
	output := newNoDeadlineBlockingWriter(1)
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(output, trackedInput, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressReady: func(path string) { ready <- path }, OutboundWriteTimeout: 25 * time.Millisecond})
	}()
	writeClientHello(t, inputWriter)
	path := <-ready
	connection := connectIngress(t, path)
	defer connection.Close()
	request := protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "timeout-pending", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
	line, _ := protocol.EncodeFrameLine(request)
	if _, err := connection.Write(line); err != nil {
		t.Fatal(err)
	}
	select {
	case <-output.started:
	case <-time.After(time.Second):
		t.Fatal("stdout write did not block")
	}
	select {
	case err := <-done:
		if !errors.Is(err, errOutboundWriteTimeout) {
			t.Fatalf("serve error=%v", err)
		}
	case <-time.After(250 * time.Millisecond):
		t.Fatal("Serve did not terminate after stdout timeout")
	}
	if output.closeCalls() != 1 {
		t.Fatalf("close calls=%d", output.closeCalls())
	}
	if trackedInput.closeCalls() != 1 || trackedInput.activeReads() != 0 {
		t.Fatalf("stdin closes=%d active reads=%d", trackedInput.closeCalls(), trackedInput.activeReads())
	}
	connection.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
	if _, err := connection.Read(make([]byte, 1)); err == nil {
		t.Fatal("ingress connection remained open")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("ingress path remained: %v", err)
	}
}

type trackingReadCloser struct {
	reader io.ReadCloser
	mu     sync.Mutex
	closes int
	active int
}

func newTrackingReadCloser(reader io.ReadCloser) *trackingReadCloser {
	return &trackingReadCloser{reader: reader}
}

func (reader *trackingReadCloser) Read(data []byte) (int, error) {
	reader.mu.Lock()
	reader.active++
	reader.mu.Unlock()
	count, err := reader.reader.Read(data)
	reader.mu.Lock()
	reader.active--
	reader.mu.Unlock()
	return count, err
}

func (reader *trackingReadCloser) Close() error {
	reader.mu.Lock()
	reader.closes++
	reader.mu.Unlock()
	return reader.reader.Close()
}

func (reader *trackingReadCloser) closeCalls() int {
	reader.mu.Lock()
	defer reader.mu.Unlock()
	return reader.closes
}

func (reader *trackingReadCloser) activeReads() int {
	reader.mu.Lock()
	defer reader.mu.Unlock()
	return reader.active
}

func readOutputLine(t *testing.T, lines <-chan []byte, requestID string) {
	t.Helper()
	deadline := time.After(time.Second)
	for {
		select {
		case line := <-lines:
			if !bytes.HasSuffix(line, []byte{'\n'}) {
				t.Fatalf("interleaved output=%q", line)
			}
			if bytes.Contains(line, []byte(requestID)) {
				return
			}
		case <-deadline:
			t.Fatalf("missing output for %s", requestID)
		}
	}
}

type handshakeThenGatedWriter struct {
	mu          sync.Mutex
	writes      int
	blocked     chan struct{}
	release     chan struct{}
	releaseOnce sync.Once
	lines       chan []byte
}

func newHandshakeThenGatedWriter() *handshakeThenGatedWriter {
	return &handshakeThenGatedWriter{blocked: make(chan struct{}), release: make(chan struct{}), lines: make(chan []byte, 128)}
}

func (writer *handshakeThenGatedWriter) Write(data []byte) (int, error) {
	writer.mu.Lock()
	writer.writes++
	writeNumber := writer.writes
	writer.mu.Unlock()
	if writeNumber == 2 {
		close(writer.blocked)
		<-writer.release
	}
	if writeNumber > 1 {
		time.Sleep(time.Millisecond)
	}
	writer.lines <- append([]byte(nil), data...)
	return len(data), nil
}

func (writer *handshakeThenGatedWriter) Close() error {
	writer.resume()
	return nil
}

func (writer *handshakeThenGatedWriter) resume() {
	writer.releaseOnce.Do(func() { close(writer.release) })
}

func writeClientHello(t *testing.T, writer io.Writer) {
	t.Helper()
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	if err := json.NewEncoder(writer).Encode(client); err != nil {
		t.Fatal(err)
	}
}

func connectIngress(t *testing.T, path string) net.Conn {
	t.Helper()
	connection, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	if err := json.NewEncoder(connection).Encode(map[string]any{"protocolVersion": 1, "channel": "remote_tool"}); err != nil {
		t.Fatal(err)
	}
	if _, err := bufio.NewReader(connection).ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	return connection
}

func shutdownPrimary(t *testing.T, writer io.Writer, reader *bufio.Reader) {
	t.Helper()
	shutdown := protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: fmt.Sprintf("shutdown-%d", time.Now().UnixNano()), Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"control.shutdown"}`)}
	line, _ := protocol.EncodeFrameLine(shutdown)
	if _, err := writer.Write(line); err != nil {
		t.Fatal(err)
	}
	if _, err := reader.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
}

func TestFilesystemTranscriptReturnsTypedUnsupportedMethod(t *testing.T) {
	client := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: []protocol.Capability{protocol.FilesystemTransport}, Challenge: bytes.Repeat([]byte{1}, 32), SessionSecret: bytes.Repeat([]byte{2}, 32)}
	clientLine, _ := json.Marshal(client)
	frame := protocol.Frame{ProtocolVersion: 1, Channel: protocol.FilesystemChannel, RequestID: "request-1", Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{"method":"fs.read"}`)}
	frameLine, _ := protocol.EncodeFrameLine(frame)
	input := append(append(clientLine, '\n'), frameLine...)
	var output bytes.Buffer
	if err := Serve(&output, bytes.NewReader(input), Options{Transport: protocol.Filesystem, Platform: "linux-amd64", BuildDigest: strings.Repeat("a", 64)}); err != nil {
		t.Fatal(err)
	}
	lines := bytes.Split(bytes.TrimSpace(output.Bytes()), []byte{'\n'})
	if len(lines) != 2 {
		t.Fatalf("output lines=%d: %s", len(lines), output.Bytes())
	}
	response, err := protocol.DecodeFrameLine(append(lines[1], '\n'), protocol.Filesystem)
	if err != nil {
		t.Fatal(err)
	}
	if response.MessageKind != protocol.ErrorKind || !bytes.Contains(response.Payload, []byte(`"code":"unsupported_method"`)) {
		t.Fatalf("response=%s", lines[1])
	}
}
