package protocol

import "errors"

const MaximumAbandonedRequests = 1024

// HealthPayload identifies the owner's read-only heartbeat. The server
// handles control requests serially and only needs its latest heartbeat ID.
const HealthPayload = `{"method":"control.health"}`

var ErrAbandonedResponse = errors.New("abandoned remote response")

type TransportState struct {
	transport        Transport
	lastHealthID     string
	seen             map[string]bool
	clientRequests   map[string]Channel
	pendingRemote    map[string]uint64
	cancelled        map[string]bool
	abandonedRemote  map[string]uint64
	abandonedOrder   []string
	historyByChannel map[Channel]int
}

func NewTransportState(transport Transport) *TransportState {
	return &TransportState{transport: transport, seen: map[string]bool{}, clientRequests: map[string]Channel{}, pendingRemote: map[string]uint64{}, cancelled: map[string]bool{}, abandonedRemote: map[string]uint64{}, historyByChannel: map[Channel]int{}}
}

func (state *TransportState) AcceptClientFrame(frame Frame) error {
	if err := validateFrame(frame, state.transport, true); err != nil {
		return err
	}
	switch frame.MessageKind {
	case RequestKind:
		expected := ControlChannel
		if state.transport == Filesystem {
			expected = FilesystemChannel
		}
		if frame.Channel != expected || frame.Sequence != 0 || state.seen[frame.RequestID] || frame.RequestID == state.lastHealthID {
			return errors.New("invalid request state")
		}
		if state.transport == Primary && string(frame.Payload) == HealthPayload {
			state.lastHealthID = frame.RequestID
			return nil
		}
		if !state.canAdmit(frame.Channel) {
			return errors.New("invalid request state")
		}
		state.seen[frame.RequestID] = true
		state.clientRequests[frame.RequestID] = frame.Channel
		state.historyByChannel[frame.Channel]++
		return nil
	case CancellationKind:
		if state.lastHealthID != "" && frame.RequestID == state.lastHealthID && frame.Channel == ControlChannel && frame.Sequence == 1 && len(frame.Payload) == 0 {
			state.lastHealthID = ""
			return nil
		}
		channel, ok := state.clientRequests[frame.RequestID]
		if !ok || channel != frame.Channel || frame.Sequence != 1 || len(frame.Payload) != 0 {
			return errors.New("unexpected cancellation")
		}
		delete(state.clientRequests, frame.RequestID)
		return nil
	case ResponseKind, ErrorKind:
		if state.transport != Primary || frame.Channel != RemoteToolChannel || state.cancelled[frame.RequestID] {
			return errors.New("unexpected response")
		}
		if expected, abandoned := state.abandonedRemote[frame.RequestID]; abandoned {
			if frame.Sequence != expected {
				return errors.New("unexpected abandoned response sequence")
			}
			delete(state.abandonedRemote, frame.RequestID)
			state.removeAbandonedOrder(frame.RequestID)
			return ErrAbandonedResponse
		}
		expected, ok := state.pendingRemote[frame.RequestID]
		if !ok || frame.Sequence != expected {
			return errors.New("unexpected response sequence")
		}
		delete(state.pendingRemote, frame.RequestID)
		return nil
	default:
		return errors.New("unexpected client message kind")
	}
}

func (state *TransportState) removeAbandonedOrder(requestID string) {
	for index, value := range state.abandonedOrder {
		if value == requestID {
			state.abandonedOrder = append(state.abandonedOrder[:index], state.abandonedOrder[index+1:]...)
			return
		}
	}
}

func (state *TransportState) AbandonRemote(requestID string) bool {
	expected, ok := state.pendingRemote[requestID]
	if !ok {
		return false
	}
	delete(state.pendingRemote, requestID)
	state.abandonedRemote[requestID] = expected
	state.abandonedOrder = append(state.abandonedOrder, requestID)
	for len(state.abandonedRemote) > MaximumAbandonedRequests {
		oldest := state.abandonedOrder[0]
		state.abandonedOrder = state.abandonedOrder[1:]
		delete(state.abandonedRemote, oldest)
	}
	return true
}

func (state *TransportState) RegisterRemoteToolRequest(frame Frame) error {
	if state.transport != Primary || frame.Channel != RemoteToolChannel || frame.MessageKind != RequestKind || frame.Sequence != 0 || state.seen[frame.RequestID] || frame.RequestID == state.lastHealthID || !state.canAdmit(frame.Channel) || len(state.pendingRemote) >= MaximumOutstandingRequestsPerChannel {
		return errors.New("invalid remote tool request")
	}
	state.seen[frame.RequestID] = true
	state.historyByChannel[frame.Channel]++
	state.pendingRemote[frame.RequestID] = 1
	return nil
}

func (state *TransportState) canAdmit(channel Channel) bool {
	if len(state.seen) >= MaximumTrackedRequestIDs {
		return false
	}
	switch state.transport {
	case Primary:
		if channel == ControlChannel {
			return state.historyByChannel[channel] < MaximumControlTrackedRequestIDs
		}
		if channel == RemoteToolChannel {
			return state.historyByChannel[channel] < MaximumRemoteToolTrackedRequestIDs
		}
	case Filesystem:
		return channel == FilesystemChannel && state.historyByChannel[channel] < MaximumFilesystemTrackedRequestIDs
	}
	return false
}

func (state *TransportState) AcceptIngressFrame(frame Frame) error {
	if frame.ProtocolVersion != ProtocolVersion || frame.Channel != RemoteToolChannel {
		return errors.New("invalid ingress frame")
	}
	if frame.MessageKind == RequestKind {
		return state.RegisterRemoteToolRequest(frame)
	}
	if frame.MessageKind != CancellationKind {
		return errors.New("unexpected ingress message kind")
	}
	expected, ok := state.pendingRemote[frame.RequestID]
	if !ok || frame.Sequence != expected {
		return errors.New("unexpected cancellation")
	}
	delete(state.pendingRemote, frame.RequestID)
	state.cancelled[frame.RequestID] = true
	return nil
}
