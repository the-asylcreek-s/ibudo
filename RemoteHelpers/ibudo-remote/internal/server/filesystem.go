package server

import (
	"context"
	"encoding/json"
	"errors"
	"io"

	"ibudo-remote/internal/protocol"
)

type filesystemResult struct{ frame protocol.Frame }

func serveFilesystem(reader *frameReaderTask, writer *outboundScheduler, state *protocol.TransportState, execute func(context.Context, []byte) ([]byte, string)) error {
	results := make(chan filesystemResult, protocol.MaximumOutstandingRequestsPerChannel)
	done := make(chan struct{})
	defer close(done)
	type operation struct {
		cancel    context.CancelFunc
		cancelled bool
	}
	pending := map[string]operation{}
	defer func() {
		for _, op := range pending {
			op.cancel()
		}
	}()
	input := reader.results
	for input != nil || len(pending) > 0 {
		select {
		case err := <-writer.failures():
			return err
		case result := <-results:
			op := pending[result.frame.RequestID]
			op.cancel()
			delete(pending, result.frame.RequestID)
			if op.cancelled {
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
				if op, ok := pending[frame.RequestID]; ok {
					op.cancel()
					op.cancelled = true
					pending[frame.RequestID] = op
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
			ctx, cancel := context.WithCancel(context.Background())
			pending[frame.RequestID] = operation{cancel: cancel}
			go func() {
				payload, code := execute(ctx, frame.Payload)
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
