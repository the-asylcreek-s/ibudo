package server

import (
	"bytes"
	"context"
	"encoding/json"
	"os"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

// startNetwork serves paired devices on address while the saved setting is on. A network
// connection is never a Unix socket, so it is never the owner.
func (h *hostServices) startNetwork(dir, address string) {
	hostname, _ := os.Hostname()
	self := network.Peer{ID: h.identity.ServerID, Name: hostname, DeviceKind: h.deviceKind}
	h.network = network.Open(dir, address, self, h.owner.handle, func() { h.invalidate(hostapi.DomainNetwork) })
	h.network.Start()
}

func (h *hostServices) executeNetwork(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	if !directOwnerGUI(ctx) {
		return nil, "local_owner_required"
	}
	if h.network == nil {
		return nil, "network_unavailable"
	}
	// The shared decoder accepts JSON null into a struct. These methods require an object.
	if !bytes.HasPrefix(bytes.TrimSpace(payload), []byte("{")) {
		return nil, "invalid_request"
	}
	var err error
	switch method {
	case "network.read":
		var request struct{}
		if hostapi.Decode(payload, &request) != nil {
			return nil, "invalid_request"
		}
		var status network.Status
		if status, err = h.network.Status(); err == nil {
			return status, ""
		}
	case "network.setEnabled":
		var request struct {
			Enabled *bool `json:"enabled"`
		}
		if hostapi.Decode(payload, &request) != nil || request.Enabled == nil {
			return nil, "invalid_request"
		}
		err = h.network.SetEnabled(*request.Enabled)
	default:
		var request struct {
			ID string `json:"id"`
		}
		if hostapi.Decode(payload, &request) != nil || !network.ValidDeviceID(request.ID) {
			return nil, "invalid_request"
		}
		err = h.network.RemoveDevice(request.ID)
	}
	if err != nil {
		return nil, err.Error()
	}
	return struct{}{}, ""
}
