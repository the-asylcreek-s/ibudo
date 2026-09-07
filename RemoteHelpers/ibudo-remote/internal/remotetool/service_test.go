package remotetool

import (
	"encoding/base64"
	"strings"
	"testing"
	"time"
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
	r := Request{Method: "tool.register", Address: Address{c.Address, "nvim", "instance", 1}, CWD: &cwd, RPCPath: "/remote/nvim.sock", ProcessID: 1}
	return s, r
}
func TestLifecycleAndReplay(t *testing.T) {
	s, r := fixture(t)
	v, err := s.Apply(r)
	if err != nil {
		t.Fatal(err)
	}
	reg := v.(Registration)
	r = Request{Method: "tool.heartbeat", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, Sequence: 1}
	if _, err := s.Apply(r); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Apply(r); err == nil {
		t.Fatal("accepted replay")
	}
	r.Sequence++
	r.Address.PaneContentID = "other"
	if _, err := s.Apply(r); err == nil {
		t.Fatal("accepted cross pane")
	}
	r.Address = reg.Address
	r.Method = "tool.unregister"
	if _, err := s.Apply(r); err != nil {
		t.Fatal(err)
	}
	r.Sequence++
	if _, err := s.Apply(r); err == nil {
		t.Fatal("accepted unregistered")
	}
}
func TestExpiryAndGeneration(t *testing.T) {
	s, r := fixture(t)
	now := time.Now()
	s.now = func() time.Time { return now }
	if _, err := s.Apply(r); err != nil {
		t.Fatal(err)
	}
	now = now.Add(Lifetime)
	if len(s.Current().Registrations) != 0 {
		t.Fatal("expiry did not remove")
	}
	if _, err := s.Apply(r); err == nil {
		t.Fatal("accepted expired generation")
	}
	r.Address.ToolGeneration++
	if _, err := s.Apply(r); err != nil {
		t.Fatal(err)
	}
}
func TestStrictAllowlist(t *testing.T) {
	for _, raw := range []string{`{"method":"tool.register","command":"id"}`, `{"method":"action.run"}`, strings.Repeat("x", MaximumBytes+1)} {
		var r Request
		err := Decode([]byte(raw), &r)
		if err == nil {
			s, _ := fixture(t)
			if _, err = s.Apply(r); err == nil {
				t.Fatalf("accepted %s", raw)
			}
		}
	}
}
func TestRegistrationRejectsInvalidContextAndMixedToolIdentity(t *testing.T) {
	for _, mutate := range []func(*Request){func(r *Request) { p := "file:///tmp/x"; r.CWD = &p }, func(r *Request) { r.SocketPath = "/tmp/tmux" }, func(r *Request) { r.AbsoluteRemotePath = "/tmp/x" }, func(r *Request) { r.Tmux = &Tmux{} }, func(r *Request) { r.Buffers = make([]string, 17) }} {
		s, r := fixture(t)
		mutate(&r)
		if _, err := s.Apply(r); err == nil {
			t.Fatal("accepted invalid registration")
		}
	}
}
func TestReconfigureInvalidatesRegistration(t *testing.T) {
	s, r := fixture(t)
	v, _ := s.Apply(r)
	reg := v.(Registration)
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
	r.ProcessID = 1
	large := "/" + strings.Repeat("x", 3900)
	r.Buffers = []string{large, large, large, large, large, large, large}
	v, err := s.Apply(r)
	if err != nil {
		t.Fatal(err)
	}
	reg := v.(Registration)
	r.Address.ToolInstanceID = "second"
	if _, err := s.Apply(r); err != nil {
		t.Fatal(err)
	}
	r.Address.ToolInstanceID = "third"
	if _, err := s.Apply(r); err == nil {
		t.Fatal("exceeded snapshot budget")
	}
	if len(s.Current().Registrations) != 2 {
		t.Fatal("budget failure changed live state")
	}
	update := Request{Method: "tool.context.update", Address: reg.Address, RegistrationID: reg.RegistrationID, RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, Sequence: 1, CWD: r.CWD, Buffers: append(r.Buffers, large, large, large, large, large, large, large, large, large)}
	if _, err := s.Apply(update); err == nil {
		t.Fatal("oversized update accepted")
	}
	if len(s.entries[reg.RegistrationID].registration.Buffers) != 7 {
		t.Fatal("oversized update changed context")
	}
}
func TestDuplicateNestedKeysFailClosed(t *testing.T) {
	for _, raw := range []string{`{"method":"tool.register","method":"tool.heartbeat"}`, `{"method":"tool.register","address":{"toolKind":"tmux","toolKind":"nvim"}}`} {
		var request Request
		if Decode([]byte(raw), &request) == nil {
			t.Fatal("duplicate accepted")
		}
	}
}
