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
