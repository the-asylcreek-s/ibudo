package main

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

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

type testSSHHealthClient struct {
	mu      sync.Mutex
	inbound time.Time
	done    chan struct{}
	respond bool
	probes  chan struct{}
}

func (c *testSSHHealthClient) LastInbound() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.inbound
}

func (c *testSSHHealthClient) Done() <-chan struct{} { return c.done }

func (c *testSSHHealthClient) Health(ctx context.Context) error {
	if c.respond {
		c.mu.Lock()
		c.inbound = time.Now()
		c.mu.Unlock()
	}
	c.probes <- struct{}{}
	if c.respond {
		return nil
	}
	<-ctx.Done()
	return ctx.Err()
}

func TestSSHHelperHealth(t *testing.T) {
	for _, respond := range []bool{false, true} {
		t.Run(fmt.Sprintf("respond=%t", respond), func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			client := &testSSHHealthClient{inbound: time.Now(), done: make(chan struct{}), respond: respond, probes: make(chan struct{}, 16)}
			failed := monitorSSHHelperHealthWithTiming(ctx, client, time.Millisecond, 5*time.Millisecond, 3)
			bound := time.After(time.Second)
			wantProbes := 1
			if respond {
				wantProbes = 8
			}
			for range wantProbes {
				select {
				case <-client.probes:
				case <-bound:
					t.Fatal("probe did not arrive")
				}
			}
			if respond {
				select {
				case <-failed:
					t.Fatal("responsive helper failed its health check")
				default:
				}
				return
			}
			select {
			case <-failed:
			case <-bound:
				t.Fatal("stalled helper did not fail its health check")
			}
		})
	}
}
