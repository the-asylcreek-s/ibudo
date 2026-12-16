package server

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"
	"ibudo-terminal-server/internal/sshprofile"
)

func TestToolDiscoveryPolicyDecodesAndDefaultsOn(t *testing.T) {
	t.Parallel()
	off, err := decodeTerminalPolicy([]byte(`{"version":1,"nvimDiscovery":false,"tmuxDiscovery":false}`))
	if err != nil || off.NvimDiscovery == nil || *off.NvimDiscovery || off.TmuxDiscovery == nil || *off.TmuxDiscovery {
		t.Fatalf("off policy: %+v %v", off, err)
	}
	absent, err := decodeTerminalPolicy([]byte(`{"version":1}`))
	if err != nil || absent.NvimDiscovery != nil || absent.TmuxDiscovery != nil {
		t.Fatalf("absent policy: %+v %v", absent, err)
	}
	for _, field := range []string{"nvimDiscovery", "tmuxDiscovery"} {
		if _, err := decodeTerminalPolicy([]byte(`{"version":1,"` + field + `":"no"}`)); err == nil {
			t.Fatalf("a non-boolean %s was accepted", field)
		}
	}
	both := hosttools.Discovery{Nvim: true, Tmux: true}
	if got := testServer(t).toolDiscovery(); got != both {
		t.Fatalf("without a host: %+v", got)
	}
	s, _ := hostToolFixture(t)
	if got := s.toolDiscovery(); got != both {
		t.Fatalf("without a policy file: %+v", got)
	}
	for _, c := range []struct {
		policy string
		want   hosttools.Discovery
	}{
		{`{"version":1}`, both},
		{`{"version":1,"nvimDiscovery":true,"tmuxDiscovery":true}`, both},
		{`{"version":1,"nvimDiscovery":false}`, hosttools.Discovery{Tmux: true}},
		{`{"version":1,"tmuxDiscovery":false}`, hosttools.Discovery{Nvim: true}},
		{`{"version":1,"nvimDiscovery":false,"tmuxDiscovery":false}`, hosttools.Discovery{}},
	} {
		if err := saveTerminalPolicy(s.host.terminalPolicyPath, []byte(c.policy)); err != nil {
			t.Fatal(err)
		}
		if got := s.toolDiscovery(); got != c.want {
			t.Errorf("policy %s: discovery %+v, want %+v", c.policy, got, c.want)
		}
	}
}

func TestRemoteToolsConfigurationCarriesEachDiscoveryOnlyWhenOff(t *testing.T) {
	t.Parallel()
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: "s", PaneContentID: "p", ConnectionGeneration: "g"}
	for _, discovery := range []hosttools.Discovery{{Nvim: true, Tmux: true}, {Tmux: true}, {Nvim: true}, {}} {
		data, _ := json.Marshal(remoteToolsConfiguration(address, "channel", discovery))
		var fields map[string]any
		if err := json.Unmarshal(data, &fields); err != nil {
			t.Fatal(err)
		}
		for field, on := range map[string]bool{"nvimDiscovery": discovery.Nvim, "tmuxDiscovery": discovery.Tmux} {
			value, present := fields[field]
			if present == on || (present && value != false) {
				t.Errorf("discovery %+v: payload %s", discovery, data)
			}
		}
	}
}

// A terminal started while the policy turns nvim discovery off never registers its editor, while one
// started before did: the control proves the probe was live when the other had its chance.
func TestNvimDiscoveryOffKeepsNewTerminalsFromRegisteringNeovim(t *testing.T) {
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
	if err := saveTerminalPolicy(s.host.terminalPolicyPath, []byte(`{"version":1,"nvimDiscovery":false}`)); err != nil {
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
