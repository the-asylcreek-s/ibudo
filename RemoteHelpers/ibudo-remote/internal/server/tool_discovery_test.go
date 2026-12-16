package server

import (
	"encoding/json"
	"testing"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

func configureTools(t *testing.T, bridge *ingressBridge, discovery *bool) {
	t.Helper()
	channel := "v1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8.ICEiIyQlJicoKSorLC0uLw"
	payload, _ := json.Marshal(remotetool.Configuration{
		Method: "control.configure_remote_tools", Channel: channel, ToolDiscovery: discovery,
		Address: remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"},
	})
	response, _ := localResponse(protocol.Frame{Channel: protocol.ControlChannel, Payload: payload}, bridge)
	if response.MessageKind != protocol.ResponseKind {
		t.Fatalf("configure: %s", response.Payload)
	}
}

func TestToolDiscoveryStartsAtConfigureUnlessDisabled(t *testing.T) {
	t.Parallel()
	off, on := false, true
	for name, discovery := range map[string]*bool{"absent": nil, "true": &on} {
		bridge, _ := commentBridge(t)
		if bridge.discoverers.Load() {
			t.Fatalf("%s: discoverers added before configuration", name)
		}
		configureTools(t, bridge, discovery)
		configureTools(t, bridge, discovery) // a second configuration adds nothing more
		if !bridge.discoverers.Load() {
			t.Fatalf("%s: no discoverers after configuration", name)
		}
	}
	bridge, _ := commentBridge(t)
	configureTools(t, bridge, &off)
	if bridge.discoverers.Load() {
		t.Fatal("discoverers added although tool discovery is off")
	}
}
