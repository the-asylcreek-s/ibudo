package remotetool

import (
	"os"
	"strings"
	"testing"
	"time"
)

func TestHostObservationPreservesRevisionAndExpires(t *testing.T) {
	s := New(nil)
	defer s.Close()
	now := time.Now()
	s.mu.Lock()
	s.now = func() time.Time { return now }
	s.mu.Unlock()
	address := SessionAddress{"incarnation", "terminal", "epoch"}
	config := "v1." + strings.Repeat("A", 43) + "." + strings.Repeat("A", 22)
	if err := s.Configure(Configuration{Address: address, Channel: config}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Apply(Request{Method: "tool.register", Address: Address{address, "nvim", "editor", 1},
		ProcessID: os.Getpid(), RPCPath: "/tmp/fixture-nvim.sock"}); err != nil {
		t.Fatal(err)
	}
	first, until := s.Observation()
	repeated, sameUntil := s.Observation()
	if len(first.Registrations) != 1 || repeated.Revision != first.Revision || until != now.Add(Lifetime) || sameUntil != until {
		t.Fatalf("observation changed revision or expiry: %v %v", first, repeated)
	}
	s.mu.Lock()
	now = until
	s.mu.Unlock()
	expired, noExpiry := s.Observation()
	if len(expired.Registrations) != 0 || !noExpiry.IsZero() || expired.Revision <= first.Revision {
		t.Fatalf("expired registration persisted: %v %v", expired, noExpiry)
	}
}

// hostActionFixture registers an owned tmux client, which HostAction reaches without reading the
// kernel, and returns a blocking action seam with a request that names it.
func hostActionFixture(t *testing.T) (s *Service, reg Registration, request Request, entered, release chan struct{}) {
	t.Helper()
	s, _ = fixture(t)
	address, _ := s.Session()
	tmux := &Tmux{ServerID: "server", SessionID: "$1", WindowID: "@1", PaneID: "%1", Targets: []Target{{Kind: "session", ID: "$1", Name: "main"}}}
	reg, err := s.RegisterOwned(Request{Method: "tool.register", Address: Address{address, "tmux", "client", 1}, SocketPath: "/remote/tmux.sock", ClientID: "/dev/ttys001", Tmux: tmux}, nil)
	if err != nil {
		t.Fatal(err)
	}
	request = Request{Method: "tool.tmux.select", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, TargetKind: "session", TargetID: "$1"}
	entered, release = make(chan struct{}), make(chan struct{})
	s.mu.Lock()
	s.hostActionForTesting = func(entry, Request) error {
		close(entered)
		<-release
		return nil
	}
	s.mu.Unlock()
	return s, reg, request, entered, release
}

func TestHostActionDoesNotHoldLockWhileRunning(t *testing.T) {
	t.Parallel()
	s, reg, request, entered, release := hostActionFixture(t)
	result := make(chan error, 1)
	go func() { result <- s.HostAction(request, HostPTY{TTY: "/dev/ttys001"}) }()
	<-entered
	other := make(chan error, 1)
	go func() {
		s.Observation()
		other <- s.UpdateOwned(reg.RegistrationID, Request{Tmux: reg.Tmux})
	}()
	select {
	case err := <-other:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("Observation or UpdateOwned blocked behind a running host action")
	}
	close(release)
	if err := <-result; err != nil {
		t.Fatalf("host action: %v", err)
	}
}

func TestHostActionReportsStaleWhenEntryRemovedWhileRunning(t *testing.T) {
	t.Parallel()
	s, reg, request, entered, release := hostActionFixture(t)
	result := make(chan error, 1)
	go func() { result <- s.HostAction(request, HostPTY{TTY: "/dev/ttys001"}) }()
	<-entered
	s.Unregister(reg.RegistrationID)
	close(release)
	if err := <-result; err == nil || err.Error() != "stale_tool_identity" {
		t.Fatalf("host action on a removed entry: %v", err)
	}
}
