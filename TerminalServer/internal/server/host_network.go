package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"strings"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

// startNetwork serves paired devices on address while the saved setting is on. A network
// connection is never a Unix socket, so it is never the owner and cannot provision.
func (h *hostServices) startNetwork(dir, address string) {
	h.network = network.Open(dir, address, h.peer(), h.owner.handle, func() { h.invalidate(hostapi.DomainNetwork) })
	h.network.Start()
}

// peer is this Mac as it describes itself when pairing, on either side.
func (h *hostServices) peer() network.Peer {
	hostname, _ := os.Hostname()
	return network.Peer{ID: h.identity.ServerID, Name: hostname, DeviceKind: h.deviceKind}
}

func (h *hostServices) executeNetwork(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	// network.provision is how another Mac asks over SSH, so it is not for the owner alone. A
	// device on a network stream has its secret already.
	if method == "network.provision" {
		if !unixSocketPeer(ctx) {
			return nil, "unix_socket_required"
		}
	} else if !directOwnerGUI(ctx) {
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
	case "network.startPairing":
		var request struct{}
		if hostapi.Decode(payload, &request) != nil {
			return nil, "invalid_request"
		}
		address := h.network.ActiveAddress()
		if address == "" {
			name, err := h.localHostName(ctx)
			if err != nil {
				return nil, "network_unavailable"
			}
			address = name + ".local"
		}
		var reply struct {
			Code      string    `json:"code"`
			Address   string    `json:"address"`
			ExpiresAt time.Time `json:"expiresAt"`
		}
		if reply.Code, reply.ExpiresAt, err = h.network.StartPairing(); err == nil {
			reply.Address = address
			return reply, ""
		}
	case "network.cancelPairing":
		var request struct{}
		if hostapi.Decode(payload, &request) != nil {
			return nil, "invalid_request"
		}
		err = h.network.CancelPairing()
	case "network.provision":
		var request network.Peer
		if hostapi.Decode(payload, &request) != nil {
			return nil, "invalid_request"
		}
		var reply network.Provisioned
		if reply, err = h.network.Provision(request); err == nil {
			return reply, ""
		}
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

// localHostName is the name other Macs find this one by. The Unix host name can differ from it
// and may not resolve there. The first one read is kept, as server.info is asked for often.
func (h *hostServices) localHostName(ctx context.Context) (string, error) {
	if h.localHostNameForTesting != "" {
		return h.localHostNameForTesting, nil
	}
	if name := h.localName.Load(); name != nil {
		return *name, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, "/usr/sbin/scutil", "--get", "LocalHostName").Output()
	name := strings.TrimSpace(string(output))
	if err == nil && name == "" {
		err = errors.New("no local host name")
	}
	if err == nil {
		h.localName.Store(&name)
	}
	return name, err
}
