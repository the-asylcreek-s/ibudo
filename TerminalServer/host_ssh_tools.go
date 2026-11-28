package main

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"ibudo-remote/sshclient"
)

func (h *hostServices) executeSSHTools(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	result, code, _ := h.executeSSHToolsDetailed(ctx, method, payload)
	return result, code
}

// The detail names the offending field of an invalid_request, never its value.
func (h *hostServices) executeSSHToolsDetailed(ctx context.Context, method string, payload json.RawMessage) (any, string, string) {
	var request struct {
		ConnectionID string `json:"connectionID"`
		Generation   string `json:"generation"`
		SessionID    string `json:"sessionID"`
		ID           string `json:"id,omitempty"`
		Owner        string `json:"owner,omitempty"`
		Rejection    string `json:"rejection,omitempty"`
		Payload      []byte `json:"payload,omitempty"`
	}
	err := decodeSSHRequest(payload, &request)
	if err == nil {
		err = errors.Join(uuidFieldProblem("connectionID", request.ConnectionID), uuidFieldProblem("generation", request.Generation), uuidFieldProblem("sessionID", request.SessionID))
	}
	if err != nil {
		return nil, "invalid_request", requestErrorDetail(err)
	}
	_, helper, _, code := h.transferSession(sshTransferSession{request.ConnectionID, request.Generation, request.SessionID})
	if code != "" {
		return nil, code, ""
	}
	helper.mu.Lock()
	tools, primary := helper.tools, helper.primary
	helper.mu.Unlock()
	if tools == nil || primary == nil {
		return nil, "helper_unavailable", ""
	}
	switch method {
	case "ssh.tools.read":
		result, code := tools.read()
		return result, code, ""
	case "ssh.tools.claim":
		result, code := tools.claim(request.ID, request.Owner)
		return result, code, ""
	case "ssh.tools.reply":
		return struct{}{}, tools.reply(request.ID, request.Owner, request.Rejection), ""
	case "ssh.tools.action":
		var action sshclient.ToolRequest
		if err := decodeSSHRequest(request.Payload, &action); err != nil {
			return nil, "invalid_request", requestErrorDetail(err)
		}
		if (action.Method != "tool.tmux.select" && action.Method != "tool.nvim.open") || action.Address.SessionAddress != tools.address {
			return nil, "invalid_request", ""
		}
		ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		response, err := primary.Request(ctx, sshclient.ControlChannel, request.Payload)
		if errors.Is(err, sshclient.ErrRequestBudget) {
			primary.Close()
		}
		if err != nil {
			return nil, "helper_unavailable", ""
		}
		return response, "", ""
	default:
		return nil, "unsupported_method", ""
	}
}
