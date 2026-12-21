package sshclient

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/server"
)

func TestClientAuthenticatesExistingHelperAndReceivesCWD(t *testing.T) {
	t.Parallel()
	base, err := os.MkdirTemp("/tmp", "ibudo-owner-client-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	home := t.TempDir()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	clientSide, serverSide := net.Pipe()
	defer serverSide.Close()
	done := make(chan error, 1)
	a := &Artifact{Platform: "darwin-arm64", SHA256: strings.Repeat("a", 64), Capabilities: []Capability{protocol.Control, protocol.FilesystemTransport, protocol.RemoteToolIngress, protocol.TmuxNotifications}}
	go func() {
		done <- server.Serve(serverSide, serverSide, server.Options{Transport: Primary, Platform: a.Platform, BuildDigest: a.SHA256, IngressBase: base, RemoteCWDNamespace: remotecwd.DefaultNamespace(home)})
	}()
	c, err := Connect(ctx, clientSide, Primary, a)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	channel, err := NewCWDChannel()
	if err != nil {
		t.Fatal(err)
	}
	defer channel.Clear()
	payload, _ := json.Marshal(map[string]string{"method": "control.configure_remote_cwd", "channel": channel.Configuration()})
	frame, err := c.Request(ctx, ControlChannel, payload)
	if err != nil || frame.MessageKind != protocol.ResponseKind {
		t.Fatal(frame, err)
	}
	report := []byte(channel.Configuration() + "\x00bash\x00reporter-1\x000\x00/srv/project\nwith-newline\x00")
	if err := remotecwd.ReportFromStdinWithin(bytes.NewReader(report), home, 10*time.Second); err != nil {
		t.Fatal(err)
	}
	frame, err = c.NextEvent(ctx)
	if err != nil {
		t.Fatal(err)
	}
	event, err := DecodeCWDEvent(frame)
	if err != nil || event.Path != "/srv/project\nwith-newline" {
		t.Fatal(event, err)
	}
	state := CWDState{Generation: 1}
	if !state.Accept(event) || state.Accept(event) {
		t.Fatal("CWD event admission")
	}
	frame, err = c.Request(ctx, ControlChannel, []byte(`{"method":"control.health"}`))
	if err != nil || frame.MessageKind != protocol.ResponseKind {
		t.Fatal(frame, err)
	}
	c.Close()
	select {
	case <-done:
	case <-ctx.Done():
		t.Fatal("helper failed to stop")
	}
}

func TestClientStrictFramesRejectMissingDuplicateNullAndWrongTransport(t *testing.T) {
	t.Parallel()
	for _, data := range []string{
		`{"protocolVersion":1,"channel":"control","requestID":"r","messageKind":"response","payload":""}`,
		`{"protocolVersion":1,"channel":"control","requestID":"r","sequence":1,"sequence":1,"messageKind":"response","payload":""}`,
		`{"protocolVersion":1,"channel":"control","requestID":"r","sequence":1,"messageKind":"response","payload":null}`,
		`{"protocolVersion":1,"channel":"filesystem","requestID":"r","sequence":1,"messageKind":"response","payload":""}`,
	} {
		if _, err := decodeFrame([]byte(data+"\n"), Primary); err == nil {
			t.Fatal("accepted", data)
		}
	}
}

func TestClientCancellationAllowsOnlyOneQueuedTerminalResponse(t *testing.T) {
	t.Parallel()
	c := &Client{transport: Primary, pending: map[string]*Request{}, ignored: map[string]ignoredRequest{"r": {channel: ControlChannel, keepHistory: true}}, seen: map[string]bool{"r": true}, events: newFrameQueue()}
	frame := Frame{ProtocolVersion: 1, Channel: ControlChannel, RequestID: "r", Sequence: 1, MessageKind: protocol.ResponseKind, Payload: []byte{}}
	if err := c.acceptLocked(frame); err != nil {
		t.Fatal(err)
	}
	if err := c.acceptLocked(frame); err == nil {
		t.Fatal("accepted replayed canceled response")
	}
}

func TestCWDGenerationAndReporterHistory(t *testing.T) {
	t.Parallel()
	s := CWDState{Generation: 2}
	e := CWDEvent{ConfigurationGeneration: 1, ReporterID: "reporter-one", Path: "/one", Shell: "bash"}
	if s.Accept(e) {
		t.Fatal("accepted wrong generation")
	}
	e.ConfigurationGeneration = 2
	if !s.Accept(e) {
		t.Fatal("first reporter rejected")
	}
	e.Sequence = 2
	e.InvalidCurrent = true
	if !s.Accept(e) || s.Current != nil {
		t.Fatal("invalid current did not clear")
	}
	e = CWDEvent{ConfigurationGeneration: 2, ReporterID: "reporter-two", Path: "/two", Shell: "zsh"}
	if !s.Accept(e) {
		t.Fatal("replacement rejected")
	}
	e.ReporterID = "reporter-one"
	if s.Accept(e) {
		t.Fatal("retired reporter admitted")
	}
}

func TestClientChannelQueueCountsWireBytesAcrossRequests(t *testing.T) {
	t.Parallel()
	c := &Client{pending: map[string]*Request{}, ignored: map[string]ignoredRequest{}}
	for i := 0; i < 4; i++ {
		q := newFrameQueue()
		if err := c.enqueueLocked(q, Frame{Channel: FilesystemChannel}, 1024*1024); err != nil {
			t.Fatal(err)
		}
	}
	if err := c.enqueueLocked(newFrameQueue(), Frame{Channel: FilesystemChannel}, 1); err == nil {
		t.Fatal("per-request queues bypassed channel byte bound")
	}
}

func TestClientRejectsForgedHelperAuthentication(t *testing.T) {
	t.Parallel()
	clientSide, serverSide := net.Pipe()
	defer serverSide.Close()
	a := &Artifact{Platform: "darwin-arm64", SHA256: strings.Repeat("a", 64), Capabilities: []Capability{protocol.Control, protocol.RemoteToolIngress, protocol.TmuxNotifications}}
	done := make(chan struct{})
	go func() {
		defer close(done)
		reader := bufio.NewReader(serverSide)
		line, err := reader.ReadBytes('\n')
		if err != nil {
			return
		}
		var hello protocol.ClientHello
		if json.Unmarshal(line, &hello) != nil {
			return
		}
		response, _ := protocol.MakeServerHello(hello, a.Platform, a.SHA256, a.Capabilities)
		response.ChallengeResponse[0] ^= 0xff
		json.NewEncoder(serverSide).Encode(response)
	}()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if _, err := Connect(ctx, clientSide, Primary, a); err == nil {
		t.Fatal("forged MAC accepted")
	}
	<-done
}

func TestOversizedRequestsDoNotExhaustLiveHelper(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	clientSide, serverSide := net.Pipe()
	defer serverSide.Close()
	done := make(chan error, 1)
	a := &Artifact{Platform: "darwin-arm64", SHA256: strings.Repeat("a", 64), Capabilities: []Capability{protocol.FilesystemTransport}}
	go func() {
		done <- server.Serve(serverSide, serverSide, server.Options{Transport: Filesystem, Platform: a.Platform, BuildDigest: a.SHA256})
	}()
	c, err := Connect(ctx, clientSide, Filesystem, a)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	// This is below the owner API's raw payload limit but above the encoded
	// frame limit. More than 32 rejected requests must not consume live slots.
	oversized := bytes.Repeat([]byte("x"), 800*1024)
	for i := 0; i < 33; i++ {
		if _, err := c.Request(ctx, FilesystemChannel, oversized); err == nil {
			t.Fatal("accepted oversized frame")
		}
	}
	root := t.TempDir()
	path := filepath.Join(root, "still-readable")
	if err := os.WriteFile(path, []byte("data"), 0600); err != nil {
		t.Fatal(err)
	}
	payload, _ := json.Marshal(map[string]string{"method": "fs.stat", "root": root, "path": path})
	response, err := c.Request(ctx, FilesystemChannel, payload)
	if err != nil {
		t.Fatalf("valid request failed after local oversize rejections: %v", err)
	}
	if response.MessageKind != protocol.ResponseKind || !bytes.Contains(response.Payload, []byte(`"kind":"file"`)) {
		t.Fatalf("filesystem request failed: %+v", response)
	}
	c.Close()
	select {
	case <-done:
	case <-ctx.Done():
		t.Fatal("helper failed to stop")
	}
}

func TestStartRequestContextQueuesPastGitPendingLimit(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	clientSide, serverSide := net.Pipe()
	defer serverSide.Close()
	a := &Artifact{Platform: "darwin-arm64", SHA256: strings.Repeat("a", 64), Capabilities: []Capability{protocol.GitTransport}}
	release := make(chan struct{})
	seen := make(chan string, 16)
	serverDone := make(chan struct{})
	go func() {
		defer close(serverDone)
		reader := bufio.NewReader(serverSide)
		line, err := reader.ReadBytes('\n')
		if err != nil {
			return
		}
		var hello protocol.ClientHello
		if json.Unmarshal(line, &hello) != nil {
			return
		}
		resp, _ := protocol.MakeServerHello(hello, a.Platform, a.SHA256, a.Capabilities)
		_ = json.NewEncoder(serverSide).Encode(resp)
		var writeMu sync.Mutex
		for {
			line, err := reader.ReadBytes('\n')
			if err != nil {
				return
			}
			frame, err := protocol.DecodeFrameLine(line, protocol.Git)
			if err != nil || frame.MessageKind != protocol.RequestKind {
				continue
			}
			seen <- frame.RequestID
			go func(id string) {
				<-release
				reply, _ := protocol.EncodeFrameLine(Frame{
					ProtocolVersion: 1, Channel: GitChannel, RequestID: id,
					Sequence: 1, MessageKind: protocol.ResponseKind, Payload: []byte(`{"exitCode":0}`),
				})
				writeMu.Lock()
				_, _ = serverSide.Write(reply)
				writeMu.Unlock()
			}(frame.RequestID)
		}
	}()
	c, err := Connect(ctx, clientSide, Git, a)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	// Fill all 8 Git pending slots first.
	held := make([]*Request, 8)
	for i := range held {
		req, err := c.StartRequestContext(ctx, GitChannel, []byte(`{"method":"git.stat"}`))
		if err != nil {
			t.Fatalf("slot %d failed: %v", i, err)
		}
		held[i] = req
		<-seen
	}

	// A cancelled context waiting for slot 9 fails with context.Canceled without closing the client.
	cancelCtx, cancelWait := context.WithCancel(ctx)
	cancelErr := make(chan error, 1)
	go func() {
		_, err := c.StartRequestContext(cancelCtx, GitChannel, []byte(`{"method":"git.stat"}`))
		cancelErr <- err
	}()
	cancelWait()
	if err := <-cancelErr; !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled waiter got %v, want context.Canceled", err)
	}

	// Four more concurrent callers queue and succeed as soon as the first 8 finish.
	var wg sync.WaitGroup
	errs := make(chan error, 4)
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req, err := c.StartRequestContext(ctx, GitChannel, []byte(`{"method":"git.stat"}`))
			if err != nil {
				errs <- err
				return
			}
			_, err = req.Next(ctx)
			errs <- err
		}()
	}

	close(release)
	for _, req := range held {
		if _, err := req.Next(ctx); err != nil {
			t.Fatalf("held request failed: %v", err)
		}
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatalf("queued request failed: %v", err)
		}
	}
	c.Close()
	<-serverDone
}
