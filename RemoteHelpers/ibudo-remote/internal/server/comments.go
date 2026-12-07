package server

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
	"time"
)

func (bridge *ingressBridge) forwardEditorRequest(request remotetool.Request) (any, error) {
	payload, err := json.Marshal(request)
	if err != nil {
		return nil, err
	}
	random := make([]byte, 16)
	if _, err = rand.Read(random); err != nil {
		return nil, err
	}
	id := "tool-editor-" + hex.EncodeToString(random)
	frame := protocol.Frame{ProtocolVersion: protocol.ProtocolVersion, Channel: protocol.RemoteToolChannel, RequestID: id, Sequence: 0, MessageKind: protocol.RequestKind, Payload: payload}
	waiter := make(chan protocol.Frame, 1)
	bridge.mu.Lock()
	if bridge.closed {
		bridge.mu.Unlock()
		return nil, errors.New("tool_unavailable")
	}
	err = bridge.state.RegisterRemoteToolRequest(frame)
	if err == nil {
		bridge.commentWaiters[id] = waiter
	}
	bridge.mu.Unlock()
	if err != nil {
		return nil, err
	}
	defer func() {
		bridge.mu.Lock()
		if _, exists := bridge.commentWaiters[id]; exists {
			delete(bridge.commentWaiters, id)
			bridge.state.AbandonRemote(id)
		}
		bridge.mu.Unlock()
	}()
	receipt, err := bridge.writer.enqueue(frame)
	if err != nil {
		return nil, errors.New("tool_unavailable")
	}
	timeout := bridge.commentTimeout
	if timeout <= 0 {
		timeout = 5 * time.Second
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	for {
		select {
		case err := <-receipt:
			if err != nil {
				return nil, errors.New("tool_unavailable")
			}
			receipt = nil
		case response, ok := <-waiter:
			if !ok {
				return nil, errors.New("tool_unavailable")
			}
			if response.MessageKind == protocol.ErrorKind {
				var rejection struct {
					Code string `json:"code"`
				}
				if json.Unmarshal(response.Payload, &rejection) != nil || rejection.Code == "" {
					return nil, errors.New("comment_rejected")
				}
				return nil, errors.New(rejection.Code)
			}
			return json.RawMessage(response.Payload), nil
		case <-timer.C:
			if request.Method == remotetool.CommentMethod {
				return nil, errors.New("comment_timeout")
			}
			return nil, errors.New("editor_request_timeout")
		}
	}
}
