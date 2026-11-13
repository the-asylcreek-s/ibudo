package main

import (
	"testing"

	"ibudo-remote/sshclient"
)

func TestRequiredSSHHelperLossClearsCapabilitiesWithoutDisconnecting(t *testing.T) {
	s := &server{}
	h := &sshHelperSession{}
	ready := sshHelperSnapshot{
		Generation: "helper-generation", SessionID: "helper-session", State: "ready",
		Capabilities: []sshclient.Capability{"control", "filesystem.transport", "remote_tool.ingress"},
		CWD:          &sshclient.CWDEvent{ConfigurationGeneration: 1, ReporterID: "reporter", Path: "/project"},
	}
	c := &sshConnection{helper: h, snapshot: &sshConnectionSnapshot{State: sshConnected, Helper: &ready}}
	s.failSSHHelper(c, h, ready)
	if c.snapshot.State != sshConnected {
		t.Fatal("helper loss disconnected the terminal")
	}
	got := c.snapshot.Helper
	if got == nil || got.State != "unavailable" || got.Diagnostic != "helper_unavailable" || got.CWD != nil || len(got.Capabilities) != 0 {
		t.Fatalf("required helper loss retained usable capability facts: %+v", got)
	}
	if !h.closed || got.Generation != ready.Generation || got.SessionID != ready.SessionID {
		t.Fatal("failed helper lifetime or identity changed unexpectedly")
	}
}
