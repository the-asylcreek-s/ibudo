package server

import (
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

func TestWithdrawingTmuxCoverageClosesTransportWhenQueueIsFull(t *testing.T) {
	root, err := os.MkdirTemp("/tmp", "ibudo-notify-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(root)

	entry, err := ingress.Create(root)
	if err != nil {
		t.Fatal(err)
	}
	owner, transport := net.Pipe()
	defer owner.Close()
	if err := owner.SetReadDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	// Keep the scheduler's write deadline from closing the transport during the test.
	writer := newOutboundSchedulerWithTimeout(transport, time.Minute)
	defer writer.close()
	bridge := newIngressBridge(entry, writer, protocol.NewTransportState(protocol.Primary), Options{
		RemoteCWDNamespace: filepath.Join(root, "remote-cwd-v1"),
	})
	defer bridge.close()

	coverage := func(covered bool) remotetool.TmuxNotificationCoverage {
		return remotetool.TmuxNotificationCoverage{
			Method: remotetool.TmuxNotificationCoverageMethod, Covered: covered,
			Address: remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"},
		}
	}
	if !bridge.emitTmuxNotification(remotetool.TmuxNotificationCoveragePrefix+"on", coverage(true)) {
		t.Fatal("coverage was not queued")
	}
	// With the owner no longer reading, even the in-flight write counts against capacity.
	for {
		_, err := writer.enqueue(testOutboundFrame("backlog", protocol.RemoteToolChannel))
		if errors.Is(err, errOutboundQueueFull) {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	if bridge.emitTmuxNotification(remotetool.TmuxNotificationCoveragePrefix+"off", coverage(false)) {
		t.Fatal("withdrawal was queued behind a full queue")
	}
	for {
		_, err := owner.Read(make([]byte, 4096))
		if errors.Is(err, io.EOF) {
			return
		}
		if err != nil {
			t.Fatalf("owner transport remained open after withdrawal failed: %v", err)
		}
	}
}
