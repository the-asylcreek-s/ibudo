package server

import (
	"encoding/json"
	"errors"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

func (bridge *ingressBridge) enableTmuxNotifications() {
	if bridge.tmuxLockRoot == "" {
		return
	}
	bridge.remoteTools.EnableTmuxNotifications(bridge.tmuxLockRoot, bridge.emitTmuxNotification)
}

// emitTmuxNotification queues a notification or coverage event for the app.
func (bridge *ingressBridge) emitTmuxNotification(id string, event any) bool {
	payload, err := json.Marshal(event)
	if err != nil {
		return false
	}
	_, err = bridge.writer.enqueue(protocol.Frame{
		ProtocolVersion: protocol.ProtocolVersion, Channel: protocol.RemoteToolChannel,
		RequestID: id, MessageKind: protocol.EventKind, Payload: payload,
	})
	if coverage, ok := event.(remotetool.TmuxNotificationCoverage); ok && !coverage.Covered && errors.Is(err, errOutboundQueueFull) {
		// Disconnect so the owner clears coverage when withdrawal cannot be queued.
		bridge.writer.fail(err)
	}
	return err == nil
}
