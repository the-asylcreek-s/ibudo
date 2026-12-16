package server

import (
	"encoding/json"
	"fmt"
	"slices"
	"testing"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

func configureTools(t *testing.T, bridge *ingressBridge, nvim, tmux *bool) {
	t.Helper()
	channel := "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
	payload, _ := json.Marshal(remotetool.Configuration{
		Method: "control.configure_remote_tools", Channel: channel, NvimDiscovery: nvim, TmuxDiscovery: tmux,
		Address: remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"},
	})
	response, _ := localResponse(protocol.Frame{Channel: protocol.ControlChannel, Payload: payload}, bridge)
	if response.MessageKind != protocol.ResponseKind {
		t.Fatalf("configure: %s", response.Payload)
	}
}

func TestToolDiscoveryStartsAtConfigureOnce(t *testing.T) {
	t.Parallel()
	on := true
	for name, discovery := range map[string]*bool{"absent": nil, "true": &on} {
		bridge, _ := commentBridge(t)
		if bridge.discoverers.Load() {
			t.Fatalf("%s: discoverers added before configuration", name)
		}
		configureTools(t, bridge, discovery, discovery)
		configureTools(t, bridge, discovery, discovery) // a second configuration adds nothing more
		if !bridge.discoverers.Load() {
			t.Fatalf("%s: no discoverers after configuration", name)
		}
	}
}

func TestToolDiscoveryFlagsPickEachDiscoverer(t *testing.T) {
	t.Parallel()
	bridge, _ := commentBridge(t)
	for _, c := range []struct {
		nvim, tmux bool
		want       []string
	}{
		{true, true, []string{"*nvimdisc.Discoverer", "*remotetool.tmuxDiscoverer"}},
		{true, false, []string{"*nvimdisc.Discoverer"}},
		{false, true, []string{"*remotetool.tmuxDiscoverer"}},
		{false, false, nil},
	} {
		var got []string
		for _, discoverer := range toolDiscoverers(bridge.remoteTools, c.nvim, c.tmux) {
			got = append(got, fmt.Sprintf("%T", discoverer))
		}
		slices.Sort(got)
		if !slices.Equal(got, c.want) {
			t.Errorf("nvim %t tmux %t: %v, want %v", c.nvim, c.tmux, got, c.want)
		}
	}
}
