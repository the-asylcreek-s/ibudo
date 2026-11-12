package main

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"ibudo-remote/sshclient"
)

func (h *hostServices) executeSSHTools(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string `json:"connectionID"`
		Generation   string `json:"generation"`
		SessionID    string `json:"sessionID"`
		ID           string `json:"id,omitempty"`
		Owner        string `json:"owner,omitempty"`
		Rejection    string `json:"rejection,omitempty"`
		Payload      []byte `json:"payload,omitempty"`
	}
	if decodeSSHRequest(payload, &request) != nil {
		return nil, "invalid_request"
	}
	_, helper, _, code := h.transferSession(sshTransferSession{request.ConnectionID, request.Generation, request.SessionID})
	if code != "" {
		return nil, code
	}
	helper.mu.Lock()
	tools, primary := helper.tools, helper.primary
	helper.mu.Unlock()
	if tools == nil || primary == nil {
		return nil, "helper_unavailable"
	}
	switch method {
	case "ssh.tools.read":
		return tools.read()
	case "ssh.tools.claim":
		return tools.claim(request.ID, request.Owner)
	case "ssh.tools.reply":
		return struct{}{}, tools.reply(request.ID, request.Owner, request.Rejection)
	case "ssh.tools.action":
		var action sshclient.ToolRequest
		if decodeSSHRequest(request.Payload, &action) != nil || (action.Method != "tool.tmux.select" && action.Method != "tool.nvim.open") || action.Address.SessionAddress != tools.address {
			return nil, "invalid_request"
		}
		ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		response, err := primary.Request(ctx, sshclient.ControlChannel, request.Payload)
		if errors.Is(err, sshclient.ErrRequestBudget) {
			primary.Close()
		}
		if err != nil {
			return nil, "helper_unavailable"
		}
		return response, ""
	default:
		return nil, "unsupported_method"
	}
}
