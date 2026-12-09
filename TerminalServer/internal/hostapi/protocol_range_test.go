package hostapi

import "testing"

func TestPeerTerminalProtocol(t *testing.T) {
	t.Parallel()
	for _, c := range []struct {
		name             string
		minimum, current int
		want             ProtocolRange
		ok               bool
	}{
		{"explicit range", 2, 5, ProtocolRange{2, 5}, true},
		{"omitted minimum is current", 0, 3, ProtocolRange{3, 3}, true},
		{"minimum equals current", 4, 4, ProtocolRange{4, 4}, true},
		{"minimum above current", 4, 3, ProtocolRange{}, false},
		{"negative minimum", -1, 3, ProtocolRange{}, false},
		{"missing current", 0, 0, ProtocolRange{}, false},
	} {
		got, ok := PeerTerminalProtocol(c.minimum, c.current)
		if got != c.want || ok != c.ok {
			t.Errorf("%s: got %v %v, want %v %v", c.name, got, ok, c.want, c.ok)
		}
	}
}

func TestTerminalProtocolMismatch(t *testing.T) {
	t.Parallel()
	viewer := ProtocolRange{3, 5}
	for _, c := range []struct {
		remote ProtocolRange
		want   string
	}{
		{ProtocolRange{3, 3}, ""},
		{ProtocolRange{5, 9}, ""},
		{ProtocolRange{1, 3}, ""},
		{ProtocolRange{6, 7}, ViewerVersionLower},
		{ProtocolRange{1, 2}, RemoteVersionLower},
	} {
		if got := TerminalProtocolMismatch(viewer, c.remote); got != c.want {
			t.Errorf("remote %v: got %q, want %q", c.remote, got, c.want)
		}
	}
}
