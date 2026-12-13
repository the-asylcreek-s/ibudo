package server

import (
	"encoding/json"
	"maps"
	"os/exec"
	"sync"
	"time"

	"ibudo-remote/hosttools"

	"ibudo-terminal-server/internal/hostapi"
)

type hostToolObservation struct {
	TerminalID  string              `json:"terminalID"`
	State       string              `json:"state"`
	Incarnation string              `json:"incarnation,omitempty"`
	ExpiresInMS int64               `json:"expiresInMs,omitempty"`
	Snapshot    *hosttools.Snapshot `json:"snapshot,omitempty"`
	// ToolsRevision pairs with changes.wait's toolsAfter. It is read before the observation, so
	// a change after this read always compares greater.
	ToolsRevision uint64 `json:"toolsRevision"`
}

// hostToolDiscoveryTTL bounds how long server.info reuses the PATH lookups: every handshake
// asks, and each lookup stats every PATH entry. A tool installed meanwhile shows up within the TTL.
var hostToolDiscoveryTTL = 30 * time.Second

var hostToolDiscovery struct {
	sync.Mutex
	at     time.Time
	result map[string]string
}

func discoverHostTools() map[string]string {
	hostToolDiscovery.Lock()
	defer hostToolDiscovery.Unlock()
	if hostToolDiscovery.result == nil || time.Since(hostToolDiscovery.at) >= hostToolDiscoveryTTL {
		discovery := make(map[string]string, 2)
		for _, name := range []string{"tmux", "nvim"} {
			discovery[name] = "missing"
			if findHostTool(name) != "" {
				discovery[name] = "found"
			}
		}
		hostToolDiscovery.result, hostToolDiscovery.at = discovery, time.Now()
	}
	// A copy: the caller owns the map it encodes.
	return maps.Clone(hostToolDiscovery.result)
}

func findHostTool(name string) string {
	for _, candidate := range []string{name, "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name} {
		if executable, err := exec.LookPath(candidate); err == nil {
			return executable
		}
	}
	return ""
}

func (h *hostServices) toolSession(id string) *hosttools.Session {
	if h.owner == nil {
		return nil
	}
	h.owner.mu.Lock()
	terminal := h.owner.terminals[id]
	h.owner.mu.Unlock()
	if terminal == nil || terminal.toolsReady == nil {
		return nil
	}
	select {
	case <-terminal.toolsReady:
	default:
		return nil
	}
	terminal.mu.Lock()
	defer terminal.mu.Unlock()
	if terminal.exited || terminal.closed {
		return nil
	}
	return terminal.tools
}

// The detail names the offending field of an invalid_request, never its value.
func (h *hostServices) executeTools(method string, payload json.RawMessage) (any, string, string) {
	if method == "tools.read" {
		var request struct {
			TerminalID string `json:"terminalID"`
		}
		if err := hostapi.Decode(payload, &request); err != nil {
			return nil, "invalid_request", hostapi.RequestErrorDetail(err)
		}
		if !hostapi.ValidTerminalID(request.TerminalID) {
			return nil, "invalid_request", hostapi.RequestErrorDetail(hostapi.TerminalIDProblem)
		}
		result := hostToolObservation{TerminalID: request.TerminalID, State: "unavailable", ToolsRevision: h.currentToolsRevision()}
		if tools := h.toolSession(request.TerminalID); tools != nil {
			snapshot, until := tools.Observation()
			result.Incarnation = snapshot.Address.RemoteCapabilitySessionID
			if remaining := time.Until(until).Milliseconds(); len(snapshot.Registrations) > 0 && remaining > 0 {
				result.State = "available"
				result.Snapshot = &snapshot
				result.ExpiresInMS = remaining
			}
		}
		return result, "", ""
	}
	var request struct {
		TerminalID  string          `json:"terminalID"`
		Incarnation string          `json:"incarnation"`
		Action      json.RawMessage `json:"action"`
	}
	if err := hostapi.Decode(payload, &request); err != nil {
		return nil, "invalid_request", hostapi.RequestErrorDetail(err)
	}
	if !hostapi.ValidTerminalID(request.TerminalID) {
		return nil, "invalid_request", hostapi.RequestErrorDetail(hostapi.TerminalIDProblem)
	}
	if request.Incarnation == "" || len(request.Incarnation) > 128 {
		return nil, "invalid_request", hostapi.RequestErrorDetail(hostapi.FieldProblem("incarnation", "is required and at most 128 bytes"))
	}
	tools := h.toolSession(request.TerminalID)
	if tools == nil {
		return nil, "tool_unavailable", ""
	}
	if err := tools.Action(request.Incarnation, request.Action); err != nil {
		return nil, err.Error(), ""
	}
	return struct{}{}, "", ""
}
