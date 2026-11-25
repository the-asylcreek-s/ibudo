package main

import (
	"encoding/json"
	"os/exec"

	"ibudo-remote/hosttools"
)

type hostToolObservation struct {
	TerminalID      string              `json:"terminalID"`
	State           string              `json:"state"`
	Incarnation     string              `json:"incarnation,omitempty"`
	ExpiresAtUnixMS int64               `json:"expiresAtUnixMs,omitempty"`
	Snapshot        *hosttools.Snapshot `json:"snapshot,omitempty"`
}

func discoverHostTools() map[string]string {
	discovery := make(map[string]string, 2)
	for _, name := range []string{"tmux", "nvim"} {
		discovery[name] = "missing"
		for _, executable := range []string{name, "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name} {
			if _, err := exec.LookPath(executable); err == nil {
				discovery[name] = "found"
				break
			}
		}
	}
	return discovery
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

func (h *hostServices) executeTools(method string, payload json.RawMessage) (any, string) {
	if method == "tools.read" {
		var request struct {
			TerminalID string `json:"terminalID"`
		}
		if decodeSSHRequest(payload, &request) != nil || !validTerminalID(request.TerminalID) {
			return nil, "invalid_request"
		}
		result := hostToolObservation{TerminalID: request.TerminalID, State: "unavailable"}
		if tools := h.toolSession(request.TerminalID); tools != nil {
			snapshot, until := tools.Observation()
			result.Incarnation = snapshot.Address.RemoteCapabilitySessionID
			if len(snapshot.Registrations) > 0 && !until.IsZero() {
				result.State = "available"
				result.Snapshot = &snapshot
				result.ExpiresAtUnixMS = until.UnixMilli()
			}
		}
		return result, ""
	}
	var request struct {
		TerminalID  string          `json:"terminalID"`
		Incarnation string          `json:"incarnation"`
		Action      json.RawMessage `json:"action"`
	}
	if decodeSSHRequest(payload, &request) != nil || !validTerminalID(request.TerminalID) || request.Incarnation == "" || len(request.Incarnation) > 128 {
		return nil, "invalid_request"
	}
	tools := h.toolSession(request.TerminalID)
	if tools == nil {
		return nil, "tool_unavailable"
	}
	if err := tools.Action(request.Incarnation, request.Action); err != nil {
		return nil, err.Error()
	}
	return struct{}{}, ""
}
