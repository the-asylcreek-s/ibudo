package server

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/trace"
)

func TestRequiredSSHHelperLossClearsCapabilitiesWithoutDisconnecting(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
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

// A timed-out probe returns just after its window closes. Each window must still
// send its own probe, so a stalled helper fails at idle + misses*deadline.
func TestSSHHelperHealthDetectionBound(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		client := &lateSSHHealthClient{inbound: time.Now(), done: make(chan struct{})}
		started := time.Now()
		failed := monitorSSHHelperHealthWithTiming(t.Context(), client, 15*time.Second, 10*time.Second, 3)
		<-failed
		if elapsed := time.Since(started); elapsed < 45*time.Second || elapsed > 45*time.Second+10*time.Millisecond {
			t.Fatalf("stalled helper failed after %v, want about 45s", elapsed)
		}
		if got := client.probes.Load(); got != 3 {
			t.Fatalf("sent %d probes, want 3", got)
		}
		time.Sleep(time.Second) // let the last late probe return before the bubble exits
	})
}

type lateSSHHealthClient struct {
	inbound time.Time
	done    chan struct{}
	probes  atomic.Int32
}

func (c *lateSSHHealthClient) LastInbound() time.Time { return c.inbound }
func (c *lateSSHHealthClient) Done() <-chan struct{}  { return c.done }
func (c *lateSSHHealthClient) Health(ctx context.Context) error {
	c.probes.Add(1)
	<-ctx.Done()
	time.Sleep(time.Millisecond)
	return ctx.Err()
}

func TestSSHHelperFailureTraceAllowlist(t *testing.T) {
	t.Parallel()
	tr := trace.New(t.TempDir(), hostapi.Identity{})
	s := &server{host: &hostServices{trace: tr}}
	generation, err := hostapi.NewUUID()
	if err != nil {
		t.Fatal(err)
	}
	for _, stage := range []string{"probe", "upload", "self_check", "handshake", "health", "transport_exit", "reconnect"} {
		s.traceSSHHelperFailure(generation, sshHelperFailure{stage, "command_failed", time.Millisecond})
	}
	private := "remote stderr from private.example:/private/path"
	s.traceSSHHelperFailure(generation, sshHelperFailure{"handshake", private, 0})
	s.traceSSHHelperFailure(generation, sshHelperFailure{private, "command_failed", 0})
	data, err := os.ReadFile(tr.Path())
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSpace(string(data)), "\n")
	stages := []string{"probe", "upload", "self_check", "handshake", "health", "transport_exit", "reconnect"}
	if len(lines) != len(stages) || strings.Contains(string(data), private) {
		t.Fatalf("unexpected trace: %s", data)
	}
	for i, line := range lines {
		var record trace.Record
		if err := json.Unmarshal([]byte(line), &record); err != nil {
			t.Fatal(err)
		}
		if record.Name != "ssh.helper.failed" || record.Code != "command_failed" || record.DurationMS != 1 ||
			record.Metadata["stage"] != stages[i] || record.Metadata["connection_generation"] != generation {
			t.Fatalf("unexpected trace record: %s", line)
		}
	}
}
