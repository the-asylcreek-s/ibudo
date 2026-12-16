package server

import (
	"bufio"
	"io"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

const toolActionPayload = `{"method":"tool.nvim.open","address":{"remoteCapabilitySessionID":"session","paneContentID":"pane","connectionGeneration":"generation","toolKind":"nvim","toolInstanceID":"editor","toolGeneration":1},"registrationID":"r","registrationGeneration":1,"capabilityID":"c","absoluteRemotePath":"/remote/file"}`

// toolActionServer runs Serve on pipes with action standing in for the tool action.
type toolActionServer struct {
	t     *testing.T
	input io.WriteCloser
	lines chan protocol.Frame
	done  chan error
}

func startToolActionServer(t *testing.T, action func(remotetool.Request) error) *toolActionServer {
	t.Helper()
	base, err := os.MkdirTemp("/tmp", "ibudo-action-test-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(base) })
	input, writer := io.Pipe()
	output, reader := io.Pipe()
	t.Cleanup(func() { writer.Close(); output.Close() })
	done := make(chan error, 1)
	go func() {
		done <- Serve(reader, input, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, ToolActionForTesting: action})
	}()
	writeClientHello(t, writer)
	stdio := bufio.NewReader(output)
	if _, err := stdio.ReadBytes('\n'); err != nil {
		t.Fatal(err)
	}
	server := &toolActionServer{t: t, input: writer, lines: make(chan protocol.Frame, 64), done: done}
	go func() {
		for {
			line, err := stdio.ReadBytes('\n')
			if err != nil {
				return
			}
			if frame, err := protocol.DecodeFrameLine(line, protocol.Primary); err == nil {
				server.lines <- frame
			}
		}
	}()
	return server
}

func (s *toolActionServer) send(id, payload string) {
	s.t.Helper()
	line, _ := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: id, MessageKind: protocol.RequestKind, Payload: []byte(payload)})
	if _, err := s.input.Write(line); err != nil {
		s.t.Fatal(err)
	}
}

func (s *toolActionServer) reply(id string) protocol.Frame {
	s.t.Helper()
	timeout := time.After(2 * time.Second)
	for {
		select {
		case frame := <-s.lines:
			if frame.RequestID == id {
				return frame
			}
		case <-timeout:
			s.t.Fatalf("no reply for %s", id)
		}
	}
}

func (s *toolActionServer) shutdown() {
	s.t.Helper()
	s.send("shutdown", `{"method":"control.shutdown"}`)
	s.reply("shutdown")
	select {
	case err := <-s.done:
		if err != nil {
			s.t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		s.t.Fatal("Serve did not return after shutdown")
	}
}

func awaitEntered(t *testing.T, entered <-chan struct{}) {
	t.Helper()
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("tool action never started")
	}
}

func TestControlHealthAnsweredWhileToolActionInFlight(t *testing.T) {
	t.Parallel()
	entered, release := make(chan struct{}), make(chan struct{})
	server := startToolActionServer(t, func(remotetool.Request) error {
		close(entered)
		<-release
		return nil
	})
	server.send("action", toolActionPayload)
	awaitEntered(t, entered)
	server.send("health", `{"method":"control.health"}`)
	if frame := server.reply("health"); frame.MessageKind != protocol.ResponseKind {
		t.Fatalf("health: %s", frame.Payload)
	}
	close(release)
	if frame := server.reply("action"); frame.MessageKind != protocol.ResponseKind || !strings.Contains(string(frame.Payload), `"ok"`) {
		t.Fatalf("action: %s", frame.Payload)
	}
	server.shutdown()
}

func TestToolActionConcurrencyIsBounded(t *testing.T) {
	t.Parallel()
	var running, peak atomic.Int32
	var once sync.Once
	entered, release := make(chan struct{}, 8), make(chan struct{})
	server := startToolActionServer(t, func(remotetool.Request) error {
		now := running.Add(1)
		for {
			seen := peak.Load()
			if now <= seen || peak.CompareAndSwap(seen, now) {
				break
			}
		}
		entered <- struct{}{}
		<-release
		running.Add(-1)
		return nil
	})
	releaseAll := func() { once.Do(func() { close(release) }) }
	defer releaseAll()
	for i := 0; i < maximumToolActions; i++ {
		server.send("action-"+string(rune('a'+i)), toolActionPayload)
		awaitEntered(t, entered)
	}
	server.send("action-over", toolActionPayload)
	over := server.reply("action-over")
	if over.MessageKind != protocol.ErrorKind || !strings.Contains(string(over.Payload), "tool_action_busy") {
		t.Fatalf("over the bound: kind=%s %s", over.MessageKind, over.Payload)
	}
	releaseAll()
	want := map[string]bool{}
	for i := 0; i < maximumToolActions; i++ {
		want["action-"+string(rune('a'+i))] = true
	}
	timeout := time.After(2 * time.Second)
	for len(want) > 0 { // the actions finish in any order
		select {
		case frame := <-server.lines:
			if want[frame.RequestID] {
				if frame.MessageKind != protocol.ResponseKind {
					t.Fatalf("%s: %s", frame.RequestID, frame.Payload)
				}
				delete(want, frame.RequestID)
			}
		case <-timeout:
			t.Fatalf("no reply for %v", want)
		}
	}
	if peak.Load() > maximumToolActions || len(entered) != 0 {
		t.Fatalf("peak=%d, extra runs=%d", peak.Load(), len(entered))
	}
	server.shutdown()
}

func TestShutdownDoesNotWaitForToolAction(t *testing.T) {
	t.Parallel()
	entered, release := make(chan struct{}), make(chan struct{})
	server := startToolActionServer(t, func(remotetool.Request) error {
		close(entered)
		<-release
		return nil
	})
	defer close(release)
	server.send("action", toolActionPayload)
	awaitEntered(t, entered)
	server.shutdown()
}
