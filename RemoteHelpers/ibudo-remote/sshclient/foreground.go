package sshclient

import (
	"context"
	"encoding/json"
	"fmt"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
)

type ForegroundProcess = remotecwd.ForegroundProcess

// ForegroundError is the helper's refusal, one of no_anchor, anchor_stale, no_foreground
// or foreground_unavailable.
type ForegroundError struct{ Code string }

func (e *ForegroundError) Error() string { return "foreground: " + e.Code }

// Foreground asks the helper for the process in the foreground of the pane identified by locator.
func (c *Client) Foreground(ctx context.Context, locator string) (ForegroundProcess, error) {
	payload, _ := json.Marshal(map[string]string{"method": remotecwd.ForegroundMethod, "locator": locator})
	frame, err := c.Request(ctx, ControlChannel, payload)
	if err != nil {
		return ForegroundProcess{}, err
	}
	return DecodeForeground(frame)
}

func DecodeForeground(frame Frame) (ForegroundProcess, error) {
	if frame.Channel != ControlChannel {
		return ForegroundProcess{}, ErrProtocol
	}
	switch frame.MessageKind {
	case protocol.ErrorKind:
		var failure struct {
			Code string `json:"code"`
		}
		if json.Unmarshal(frame.Payload, &failure) != nil || failure.Code == "" {
			return ForegroundProcess{}, ErrProtocol
		}
		return ForegroundProcess{}, &ForegroundError{Code: failure.Code}
	case protocol.ResponseKind:
		var response struct {
			Status     string             `json:"status"`
			Foreground *ForegroundProcess `json:"foreground"`
		}
		if json.Unmarshal(frame.Payload, &response) != nil || response.Status != "ok" || response.Foreground == nil || response.Foreground.PID <= 0 {
			return ForegroundProcess{}, ErrProtocol
		}
		return *response.Foreground, nil
	}
	return ForegroundProcess{}, fmt.Errorf("%w: unexpected message kind", ErrProtocol)
}
