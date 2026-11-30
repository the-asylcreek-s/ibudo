package server

import (
	"encoding/json"

	"ibudo-remote/internal/protocol"
)

func (bridge *ingressBridge) enableTmuxNotifications() {
	if bridge.tmuxLockRoot == "" {
		return
	}
	bridge.remoteTools.EnableTmuxNotifications(bridge.tmuxLockRoot, func(id string, event any) bool {
		payload, err := json.Marshal(event)
		if err != nil {
			return false
		}
		_, err = bridge.writer.enqueue(protocol.Frame{
			ProtocolVersion: protocol.ProtocolVersion, Channel: protocol.RemoteToolChannel,
			RequestID: id, MessageKind: protocol.EventKind, Payload: payload,
		})
		return err == nil
	})
}
