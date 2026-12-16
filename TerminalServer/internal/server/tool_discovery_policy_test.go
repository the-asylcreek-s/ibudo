package server

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/sshclient"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestToolDiscoveryPolicyDecodesAndDefaultsOn(t *testing.T) {
	t.Parallel()
	off, err := decodeTerminalPolicy([]byte(`{"version":1,"toolDiscovery":false}`))
	if err != nil || off.ToolDiscovery == nil || *off.ToolDiscovery {
		t.Fatalf("off policy: %+v %v", off, err)
	}
	absent, err := decodeTerminalPolicy([]byte(`{"version":1}`))
	if err != nil || absent.ToolDiscovery != nil {
		t.Fatalf("absent policy: %+v %v", absent, err)
	}
	if _, err := decodeTerminalPolicy([]byte(`{"version":1,"toolDiscovery":"no"}`)); err == nil {
		t.Fatal("a non-boolean toolDiscovery was accepted")
	}
	s := testServer(t)
	if !s.toolDiscoveryEnabled() {
		t.Fatal("discovery is off without a host")
	}
	s, _ = hostToolFixture(t)
	if !s.toolDiscoveryEnabled() {
		t.Fatal("discovery is off without a policy file")
	}
	for _, c := range []struct {
		policy string
		want   bool
	}{{`{"version":1}`, true}, {`{"version":1,"toolDiscovery":true}`, true}, {`{"version":1,"toolDiscovery":false}`, false}} {
		if err := saveTerminalPolicy(s.host.terminalPolicyPath, []byte(c.policy)); err != nil {
			t.Fatal(err)
		}
		if got := s.toolDiscoveryEnabled(); got != c.want {
			t.Errorf("policy %s: discovery %t, want %t", c.policy, got, c.want)
		}
	}
}

func TestRemoteToolsConfigurationCarriesToolDiscoveryOnlyWhenOff(t *testing.T) {
	t.Parallel()
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "s", PaneContentID: "p", ConnectionGeneration: "g"}
	for discovery, want := range map[bool]bool{true: false, false: true} {
		data, _ := json.Marshal(remoteToolsConfiguration(address, "channel", discovery))
		var fields map[string]any
		if err := json.Unmarshal(data, &fields); err != nil {
			t.Fatal(err)
		}
		value, present := fields["toolDiscovery"]
		if present != want || (present && value != false) {
			t.Errorf("discovery %t: payload %s", discovery, data)
		}
	}
}

// A terminal started while the policy turns discovery off never registers its editor, while one
// started before did: the control proves the probe was live when the other had its chance.
func TestToolDiscoveryOffKeepsNewTerminalsFromRegisteringNeovim(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim is required")
	}
	s, home := hostToolFixture(t)
	file := filepath.Join(home, "fixture.txt")
	if err := os.WriteFile(file, []byte("fixture\n"), 0600); err != nil {
		t.Fatal(err)
	}
	line := sshprofile.ShellQuote(nvim) + " -u NONE -i NONE -- " + sshprofile.ShellQuote(file) + "\r"
	control := attachWorkspaceTerminal(t, s, "control", home, nil)
	if err := saveTerminalPolicy(s.host.terminalPolicyPath, []byte(`{"version":1,"toolDiscovery":false}`)); err != nil {
		t.Fatal(err)
	}
	quiet := attachWorkspaceTerminal(t, s, "quiet", home, nil)
	for _, c := range []*wireClient{control, quiet} {
		drainToolTerminal(t, c)
		c.send(t, request{Op: "input", Data: []byte(line)})
	}
	toolRegistration(t, s, "control", "nvim")
	time.Sleep(200 * time.Millisecond) // the quiet terminal's nvim started alongside the control's
	if snapshot := readToolState(t, s, "quiet").Snapshot; snapshot != nil && len(snapshot.Registrations) != 0 {
		t.Fatalf("discovery off, yet registered: %+v", snapshot.Registrations)
	}
}
