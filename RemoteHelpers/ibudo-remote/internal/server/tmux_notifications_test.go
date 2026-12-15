package server

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/toolpath"
)

func TestTmuxObserverStopClosesTransportWhenWithdrawalQueueIsFull(t *testing.T) {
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
	// Keep the scheduler's write deadline from closing the transport during the test.
	writer := newOutboundSchedulerWithTimeout(transport, time.Minute)
	defer writer.close()
	bridge := newIngressBridge(entry, writer, protocol.NewTransportState(protocol.Primary), Options{
		RemoteCWDNamespace: filepath.Join(root, "remote-cwd-v1"),
	})
	defer bridge.close()
	bridge.enableTmuxNotifications()

	// Emulate tmux's ownership query and a control client that stays attached until canceled.
	pid := strconv.Itoa(os.Getpid())
	// No such process, so the fake tmux on the injected PATH runs instead of this test binary.
	const noSuchPID = "1073741824"
	// tmux runs with a minimal environment, so the PID is baked into the script.
	script := `#!/bin/sh
case " $* " in
	*" list-clients "*) printf '/dev/null\t%s\t0\n' ` + pid + ` ;;
	*" attach-session "*) printf '%%session-changed $0 test\n'; read -r command ;;
esac
`
	if err := os.WriteFile(filepath.Join(root, "tmux"), []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	defer remotetool.SetTmuxToolsForTesting(&toolpath.Resolver{
		Path: func(context.Context) (string, error) { return root, nil },
	})()

	const channel = "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
	if _, err := bridge.configureRemoteCWD(channel); err != nil {
		t.Fatal(err)
	}
	helper, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	removeRoute, err := remotetool.PublishOwnerTTYRoute(root, helper, channel, "/dev/null", os.Getpid(), false, false, false)
	if err != nil {
		t.Fatal(err)
	}
	defer removeRoute()

	address := remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"}
	if err := bridge.remoteTools.Configure(remotetool.Configuration{Address: address, Channel: channel}); err != nil {
		t.Fatal(err)
	}
	registration, err := bridge.remoteTools.Apply(remotetool.Request{
		Method: "tool.register", Address: remotetool.Address{SessionAddress: address, ToolKind: "tmux", ToolInstanceID: "test", ToolGeneration: 1},
		SocketPath: entry.Path, ClientID: "/dev/null",
		Tmux: &remotetool.Tmux{ServerID: noSuchPID, SessionID: "$0", WindowID: "@0", PaneID: "%0"},
	})
	if err != nil {
		t.Fatal(err)
	}

	if err := owner.SetReadDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	input := bufio.NewReader(owner)
	for {
		line, err := input.ReadBytes('\n')
		if err != nil {
			t.Fatalf("read coverage start: %v", err)
		}
		frame, err := protocol.DecodeFrameLine(line, protocol.Primary)
		if err != nil {
			t.Fatal(err)
		}
		var event remotetool.TmuxNotificationCoverage
		if err := json.Unmarshal(frame.Payload, &event); err != nil {
			t.Fatal(err)
		}
		if event.Method == remotetool.TmuxNotificationCoverageMethod && event.Covered {
			break
		}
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
	reg := registration.(remotetool.Registration)
	if _, err := bridge.remoteTools.Apply(remotetool.Request{
		Method: "tool.unregister", Address: reg.Address, RegistrationID: reg.RegistrationID,
		RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, Sequence: 1,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := input.ReadByte(); !errors.Is(err, io.EOF) {
		t.Fatalf("owner transport remained open after observer stopped: %v", err)
	}
}
