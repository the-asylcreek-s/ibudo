package remotetool

import (
	"encoding/base64"
	"strings"
	"testing"
)

func fixture(t *testing.T) (*Service, Request) {
	t.Helper()
	s := New(func(Snapshot) bool { return true })
	t.Cleanup(s.Close)
	c := Configuration{Address: SessionAddress{"session", "pane", "connection"}, Channel: "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))}
	if err := s.Configure(c); err != nil {
		t.Fatal(err)
	}
	cwd := "/remote"
	r := Request{Address: Address{c.Address, "nvim", "instance", 1}, CWD: &cwd, RPCPath: "/remote/nvim.sock", ProcessID: 1}
	return s, r
}

func TestRegistrationRejectsInvalidContextAndMixedToolIdentity(t *testing.T) {
	for _, mutate := range []func(*Request){func(r *Request) { p := "file:///tmp/x"; r.CWD = &p }, func(r *Request) { r.SocketPath = "/tmp/tmux" }, func(r *Request) { r.AbsoluteRemotePath = "/tmp/x" }, func(r *Request) { r.Tmux = &Tmux{} }, func(r *Request) { r.Buffers = make([]string, 17) }} {
		s, r := fixture(t)
		mutate(&r)
		if _, err := s.RegisterOwned(r, nil); err == nil {
			t.Fatal("accepted invalid registration")
		}
	}
}

func TestReconfigureInvalidatesRegistration(t *testing.T) {
	s, r := fixture(t)
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	s.address.ConnectionGeneration = "replacement"
	s.entries = map[string]*entry{}
	s.mu.Unlock()
	if err := s.Action(Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID}); err == nil {
		t.Fatal("accepted stale action")
	}
}

func TestSnapshotBudgetPreservesExistingRegistration(t *testing.T) {
	s, r := fixture(t)
	large := "/" + strings.Repeat("x", 3900)
	r.Buffers = []string{large, large, large, large, large, large, large}
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	r.Address.ToolInstanceID = "second"
	r.RPCPath = "/remote/second.sock"
	if _, err := s.RegisterOwned(r, nil); err != nil {
		t.Fatal(err)
	}
	r.Address.ToolInstanceID = "third"
	r.RPCPath = "/remote/third.sock"
	if _, err := s.RegisterOwned(r, nil); err == nil {
		t.Fatal("exceeded snapshot budget")
	}
	if snapshot := s.Observation(); len(snapshot.Registrations) != 2 {
		t.Fatal("budget failure changed live state")
	}
	oversized := Request{CWD: r.CWD, Buffers: append(r.Buffers, large, large, large, large, large, large, large, large, large)}
	if err := s.UpdateOwned(reg.RegistrationID, oversized); err == nil {
		t.Fatal("oversized update accepted")
	}
	if len(s.entries[reg.RegistrationID].registration.Buffers) != 7 {
		t.Fatal("oversized update changed context")
	}
}

func TestDecodeRejectsDuplicateKeysAndUnknownMethods(t *testing.T) {
	for _, raw := range []string{`{"method":"tool.nvim.open","method":"tool.tmux.select"}`, `{"method":"tool.nvim.open","address":{"toolKind":"tmux","toolKind":"nvim"}}`, `{"method":"tool.register"}`, `{"method":"tool.heartbeat"}`, `{"method":"action.run"}`, `{"method":"tool.nvim.open","command":"id"}`, strings.Repeat("x", MaximumBytes+1)} {
		var request Request
		if Decode([]byte(raw), &request) == nil {
			t.Fatalf("accepted %s", raw)
		}
	}
}

func TestObservationKeepsAnEntryUntilItIsReplacedOrRemoved(t *testing.T) {
	s, r := fixture(t)
	reg, err := s.RegisterOwned(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	first := s.Observation()
	again := s.Observation()
	if len(first.Registrations) != 1 || first.Registrations[0].RegistrationID != reg.RegistrationID || again.Revision != first.Revision {
		t.Fatalf("observation changed without a change: %+v then %+v", first, again)
	}
	s.Unregister(reg.RegistrationID)
	if after := s.Observation(); len(after.Registrations) != 0 || after.Revision <= first.Revision {
		t.Fatalf("unregister was not observed: %+v", after)
	}
}
