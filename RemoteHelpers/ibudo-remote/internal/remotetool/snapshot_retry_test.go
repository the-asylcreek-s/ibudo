package remotetool

import (
	"encoding/base64"
	"os"
	"sync/atomic"
	"testing"
	"time"
)

// retryFixture is a configured service whose sink refuses snapshots until accept is set.
func retryFixture(t *testing.T) (s *Service, accept *atomic.Bool, calls, latest *atomic.Uint64) {
	t.Helper()
	accept, calls, latest = new(atomic.Bool), new(atomic.Uint64), new(atomic.Uint64)
	s = New(func(snapshot Snapshot) bool {
		calls.Add(1)
		if !accept.Load() {
			return false
		}
		latest.Store(snapshot.Revision)
		return true
	})
	s.retryDelay = time.Millisecond
	t.Cleanup(s.Close)
	channel := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	if err := s.Configure(Configuration{Address: SessionAddress{"session", "pane", "connection"}, Channel: channel}); err != nil {
		t.Fatal(err)
	}
	return s, accept, calls, latest
}

func registerEditor(t *testing.T, s *Service) Registration {
	t.Helper()
	address, _ := s.Session()
	reg, err := s.RegisterOwned(Request{Method: "tool.register", Address: Address{address, "nvim", "editor", 1}, ProcessID: os.Getpid(), RPCPath: "/remote/nvim.sock"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	return reg
}

func waitFor(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func TestPublishKeepsEntriesWhenQueueFullAndRedeliversLatest(t *testing.T) {
	t.Parallel()
	s, accept, _, latest := retryFixture(t)
	reg := registerEditor(t, s)
	cwd := "/remote"
	if err := s.UpdateOwned(reg.RegistrationID, Request{CWD: &cwd}); err != nil {
		t.Fatal(err)
	}
	snapshot, _ := s.Observation()
	if len(snapshot.Registrations) != 1 || snapshot.Registrations[0].CWD == nil {
		t.Fatalf("a refused snapshot dropped the entries: %+v", snapshot)
	}
	accept.Store(true)
	waitFor(t, "latest revision delivery", func() bool { return latest.Load() == snapshot.Revision })
}

func TestRefusedSnapshotRetriesStopAfterClose(t *testing.T) {
	t.Parallel()
	s, _, calls, _ := retryFixture(t)
	registerEditor(t, s)
	waitFor(t, "retries", func() bool { return calls.Load() >= 5 })
	s.Close()
	after := calls.Load()
	time.Sleep(20 * time.Millisecond)
	if calls.Load() != after {
		t.Fatal("retry kept running after Close")
	}
}

func TestAcceptedSnapshotStopsRetrying(t *testing.T) {
	t.Parallel()
	s, accept, calls, latest := retryFixture(t)
	registerEditor(t, s)
	accept.Store(true)
	waitFor(t, "delivery", func() bool { return latest.Load() != 0 })
	time.Sleep(10 * time.Millisecond) // let a stray timer fire, if one was left armed
	settled := calls.Load()
	time.Sleep(20 * time.Millisecond)
	if calls.Load() != settled {
		t.Fatal("retry continued after the sink accepted")
	}
}
