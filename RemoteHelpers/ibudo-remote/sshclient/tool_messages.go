package sshclient

import (
	"encoding/json"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

type ToolSessionAddress = remotetool.SessionAddress
type ToolSnapshot = remotetool.Snapshot
type ToolRequest = remotetool.Request

func DecodeToolSnapshot(frame Frame) (ToolSnapshot, error) {
	var snapshot ToolSnapshot
	if frame.Channel != RemoteToolChannel || frame.MessageKind != protocol.EventKind || remotetool.Decode(frame.Payload, &snapshot) != nil || snapshot.Method != "tool.snapshot" {
		return snapshot, ErrProtocol
	}
	return snapshot, nil
}

const ToolOpenInIbudoMethod = remotetool.OpenInIbudoMethod

func DecodeToolEditorRequest(frame Frame) (ToolRequest, error) {
	var request ToolRequest
	if frame.Channel != RemoteToolChannel || frame.MessageKind != protocol.RequestKind || remotetool.DecodeForwardedEditorRequest(frame.Payload, &request) != nil || !remotetool.IsEditorRequest(request.Method) || (request.Method == remotetool.CommentMethod && request.Comment == nil) || (request.Method == ToolOpenInIbudoMethod && request.AbsoluteRemotePath == "") {
		return request, ErrProtocol
	}
	return request, nil
}

// ReplyTool completes a helper-originated request once. The caller owns delivery
// and must not repeat an ambiguous local action when the reply is lost.
func (c *Client) ReplyTool(id string, rejection string) error {
	kind := protocol.ResponseKind
	payload, _ := json.Marshal(map[string]string{"status": "ok"})
	if rejection != "" {
		if len(rejection) > 128 {
			return ErrProtocol
		}
		kind = protocol.ErrorKind
		payload, _ = json.Marshal(map[string]string{"code": rejection})
	}
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	c.mu.Lock()
	if c.err != nil || !c.incoming[id] {
		c.mu.Unlock()
		return ErrClosed
	}
	delete(c.incoming, id)
	c.mu.Unlock()
	return c.writeLocked(Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: id, Sequence: 1, MessageKind: kind, Payload: payload})
}

func (c *Client) AbandonTool(id string) {
	c.mu.Lock()
	delete(c.incoming, id)
	c.mu.Unlock()
}

type TmuxNotification = remotetool.TmuxNotification
type TmuxNotificationCoverage = remotetool.TmuxNotificationCoverage

const TmuxNotificationPrefix = remotetool.TmuxNotificationPrefix
const TmuxNotificationCoveragePrefix = remotetool.TmuxNotificationCoveragePrefix

func DecodeTmuxNotification(frame Frame) (TmuxNotification, error) {
	var event TmuxNotification
	if frame.Channel != RemoteToolChannel || frame.MessageKind != protocol.EventKind || frame.Sequence != 0 ||
		remotetool.Decode(frame.Payload, &event) != nil || !event.Valid() || frame.RequestID != TmuxNotificationPrefix+event.OccurrenceID {
		return TmuxNotification{}, ErrProtocol
	}
	return event, nil
}

func DecodeTmuxNotificationCoverage(frame Frame) (TmuxNotificationCoverage, error) {
	var event TmuxNotificationCoverage
	if frame.Channel != RemoteToolChannel || frame.MessageKind != protocol.EventKind || frame.Sequence != 0 ||
		remotetool.Decode(frame.Payload, &event) != nil || event.Method != remotetool.TmuxNotificationCoverageMethod {
		return TmuxNotificationCoverage{}, ErrProtocol
	}
	return event, nil
}
