package server

import (
	"encoding/json"
	"errors"
	"io"

	"ibudo-remote/internal/protocol"
)

type filesystemResult struct{ frame protocol.Frame }

func serveFilesystem(reader *frameReaderTask, writer *outboundScheduler, state *protocol.TransportState, execute func([]byte) ([]byte, string)) error {
	results := make(chan filesystemResult, protocol.MaximumOutstandingRequestsPerChannel)
	done := make(chan struct{})
	defer close(done)
	pending := map[string]bool{}
	input := reader.results
	for input != nil || len(pending) > 0 {
		select {
		case err := <-writer.failures():
			return err
		case result := <-results:
			cancelled := pending[result.frame.RequestID]
			delete(pending, result.frame.RequestID)
			if cancelled {
				continue
			}
			receipt, err := writer.enqueue(result.frame)
			if err != nil {
				return err
			}
			if err := <-receipt; err != nil {
				return err
			}
		case result := <-input:
			if errors.Is(result.err, io.EOF) {
				input = nil
				continue
			}
			if result.err != nil {
				return result.err
			}
			frame, err := protocol.DecodeFrameLine(result.line, protocol.Filesystem)
			if err != nil {
				return err
			}
			if err := state.AcceptClientFrame(frame); err != nil {
				return err
			}
			if frame.MessageKind == protocol.CancellationKind {
				if _, ok := pending[frame.RequestID]; ok {
					pending[frame.RequestID] = true
				}
				continue
			}
			if frame.MessageKind != protocol.RequestKind {
				return errors.New("unexpected client frame")
			}
			if len(pending) >= protocol.MaximumOutstandingRequestsPerChannel {
				if _, err := writer.enqueue(filesystemResponse(frame, nil, "too_large")); err != nil {
					return err
				}
				continue
			}
			pending[frame.RequestID] = false
			go func() {
				payload, code := execute(frame.Payload)
				result := filesystemResult{filesystemResponse(frame, payload, code)}
				select {
				case results <- result:
				case <-done:
				}
			}()
		}
	}
	return nil
}

func filesystemResponse(request protocol.Frame, payload []byte, code string) protocol.Frame {
	kind := protocol.ResponseKind
	if code != "" {
		kind = protocol.ErrorKind
		payload, _ = json.Marshal(map[string]string{"code": code})
	}
	return protocol.Frame{ProtocolVersion: protocol.ProtocolVersion, Channel: request.Channel, RequestID: request.RequestID, Sequence: 1, MessageKind: kind, Payload: payload}
}
