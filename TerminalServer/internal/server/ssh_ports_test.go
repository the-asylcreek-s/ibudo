package server

import (
	"encoding/json"
	"net"
	"os"
	"slices"
	"testing"

	"ibudo-remote/portscan"
)

func TestSSHPortsScanListsTheHostsListenersThroughTheHelper(t *testing.T) {
	t.Parallel()
	h, _ := sshLinkHost(t, "")
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()

	reply := sshIndexCall(t, h, "ssh.ports.scan", nil)
	if reply.Error != nil {
		t.Fatalf("scan: %+v", reply.Error)
	}
	encoded, err := json.Marshal(reply.Result)
	if err != nil {
		t.Fatal(err)
	}
	var result portscan.Result
	if err := json.Unmarshal(encoded, &result); err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	if !slices.ContainsFunc(result.Listeners, func(row portscan.Listener) bool { return row.Port == port && row.PID == os.Getpid() }) {
		t.Fatalf("listener missing: %s", encoded)
	}

	for field, code := range map[string]string{"generation": "stale_generation", "sessionID": "stale_session"} {
		if got := sshIndexCode(sshIndexCall(t, h, "ssh.ports.scan", map[string]any{field: "replaced"})); got != code {
			t.Errorf("%s: code %q, want %q", field, got, code)
		}
	}
}
