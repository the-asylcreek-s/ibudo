package server

import (
	"encoding/json"
	"os/exec"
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
}

func discoverHostTools() map[string]string {
	discovery := make(map[string]string, 2)
	for _, name := range []string{"tmux", "nvim"} {
		discovery[name] = "missing"
		if findHostTool(name) != "" {
			discovery[name] = "found"
		}
	}
	return discovery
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
		result := hostToolObservation{TerminalID: request.TerminalID, State: "unavailable"}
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
