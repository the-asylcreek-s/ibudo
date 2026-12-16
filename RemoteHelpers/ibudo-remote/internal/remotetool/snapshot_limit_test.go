package remotetool

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// paddedBuffers is 16 buffer paths whose total encoded size grows one byte per pad.
func paddedBuffers(pad int) []string {
	buffers := make([]string, 0, 16)
	for range 15 {
		buffers = append(buffers, "/"+strings.Repeat("a", 3999))
	}
	return append(buffers, "/"+strings.Repeat("b", pad))
}

func snapshotWithBuffers(s *Service, reg Registration, pad int) []byte {
	reg.Buffers = paddedBuffers(pad)
	s.mu.Lock()
	defer s.mu.Unlock()
	data, _ := json.Marshal(Snapshot{Method: "tool.snapshot", Address: s.address, Revision: s.revision + 1, Registrations: []Registration{reg}})
	return data
}

func TestSnapshotLimitIsMaximumSnapshotBytesAndDecodes(t *testing.T) {
	t.Parallel()
	s, _ := fixture(t)
	address, _ := s.Session()
	reg, err := s.RegisterOwned(Request{Method: "tool.register", Address: Address{address, "nvim", "editor", 1}, ProcessID: os.Getpid(), RPCPath: "/remote/nvim.sock"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	pad := 1
	pad += MaximumSnapshotBytes - len(snapshotWithBuffers(s, reg, pad))
	if len(snapshotWithBuffers(s, reg, pad)) != MaximumSnapshotBytes {
		t.Fatal("padding does not land on the limit")
	}

	if err := s.UpdateOwned(reg.RegistrationID, Request{Buffers: paddedBuffers(pad)}); err != nil {
		t.Fatalf("snapshot at the limit rejected: %v", err)
	}
	snapshot, _ := s.Observation()
	data, _ := json.Marshal(snapshot)
	var decoded Snapshot
	if len(data) != MaximumSnapshotBytes || Decode(data, &decoded) != nil || decoded.Revision != snapshot.Revision {
		t.Fatalf("snapshot at the limit: %d bytes, decode failed", len(data))
	}

	if err := s.UpdateOwned(reg.RegistrationID, Request{Buffers: paddedBuffers(pad + 1)}); err == nil || err.Error() != "snapshot_limit" {
		t.Fatalf("one byte over: %v", err)
	}
	after, _ := s.Observation()
	if after.Revision != snapshot.Revision || len(after.Registrations[0].Buffers[15]) != pad+1 {
		t.Fatal("rejected update changed state")
	}
}

func TestDecodeAcceptsLargeSnapshotOnly(t *testing.T) {
	t.Parallel()
	big := strings.Repeat("a", 40*1024)
	snapshot, _ := json.Marshal(Snapshot{Method: "tool.snapshot", Registrations: []Registration{{Buffers: []string{"/" + big}}}})
	var decoded Snapshot
	if err := Decode(snapshot, &decoded); err != nil {
		t.Fatalf("40 KiB snapshot: %v", err)
	}
	over, _ := json.Marshal(Snapshot{Method: "tool.snapshot", Registrations: []Registration{{Buffers: []string{"/" + strings.Repeat("a", MaximumSnapshotBytes)}}}})
	if Decode(over, &decoded) == nil {
		t.Fatal("snapshot over the limit accepted")
	}
	other, _ := json.Marshal(Request{Method: "tool.register", Buffers: []string{"/" + big}})
	var request Request
	if Decode(other, &request) == nil {
		t.Fatal("40 KiB non-snapshot message accepted")
	}
}
