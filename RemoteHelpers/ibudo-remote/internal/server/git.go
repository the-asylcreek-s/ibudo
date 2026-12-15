package server

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"runtime"
	"sync"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotegit"
	"ibudo-remote/internal/remotegithub"
	"strings"
)

type gitPending struct {
	request  remotegit.Request
	cancel   context.CancelFunc
	context  context.Context
	input    *os.File
	received int64
	sequence uint64
	running  bool
}

type gitCompletion struct {
	id           string
	acknowledged chan struct{}
}

func newGitServices() (*remotegit.Service, *remotegithub.Service) {
	service := remotegit.New()
	service.RestrictReadCommands = runtime.GOOS == "darwin"
	github := remotegithub.New(service)
	service.NetworkEnvironment = github.NetworkEnvironment
	return service, github
}

func serveGit(reader *frameReaderTask, writer *outboundScheduler) error {
	ctx, cancel := context.WithCancel(context.Background())
	var workers sync.WaitGroup
	pending := map[string]*gitPending{}
	done := make(chan gitCompletion, 8)
	service, github := newGitServices()
	defer github.Close()
	defer func() {
		cancel()
		workers.Wait()
		for _, job := range pending {
			closeGitInput(job)
		}
	}()
	completed := map[string]bool{}
	var completedOrder []string
	start := func(id string, job *gitPending) {
		job.running = true
		workers.Add(1)
		go func() {
			defer workers.Done()
			defer closeGitInput(job)
			defer job.cancel()
			sequence := uint64(1)
			send := func(kind protocol.MessageKind, payload any) error {
				data, err := json.Marshal(payload)
				if err != nil {
					return err
				}
				receipt, err := writer.enqueue(protocol.Frame{ProtocolVersion: protocol.ProtocolVersion, Channel: protocol.GitChannel, RequestID: id, Sequence: sequence, MessageKind: kind, Payload: data})
				sequence++
				if err != nil {
					return err
				}
				select {
				case err := <-receipt:
					return err
				case <-ctx.Done():
					return ctx.Err()
				}
			}
			var result remotegit.Result
			emit := func(event remotegit.Event) error { return send(protocol.EventKind, event) }
			if strings.HasPrefix(job.request.Method, "github.") {
				result = github.Execute(job.context, job.request, job.input, emit)
			} else if job.request.GitHubContext != "" {
				result = github.Git(job.context, job.request, job.input, emit)
			} else {
				result = service.Execute(job.context, job.request, job.input, emit)
			}
			completion := gitCompletion{id: id, acknowledged: make(chan struct{})}
			select {
			case done <- completion:
			case <-ctx.Done():
				return
			}
			select {
			case <-completion.acknowledged:
				_ = send(protocol.ResponseKind, result)
			case <-ctx.Done():
			}
		}()
	}
	for {
		select {
		case err := <-writer.failures():
			return err
		case completion := <-done:
			id := completion.id
			delete(pending, id)
			completed[id] = true
			completedOrder = append(completedOrder, id)
			if len(completedOrder) > 4096 {
				delete(completed, completedOrder[0])
				completedOrder = completedOrder[1:]
			}
			close(completion.acknowledged)
		case incoming := <-reader.results:
			if errors.Is(incoming.err, io.EOF) {
				return nil
			}
			if incoming.err != nil {
				return incoming.err
			}
			frame, err := protocol.DecodeFrameLine(incoming.line, protocol.Git)
			if err != nil {
				return err
			}
			if frame.MessageKind == protocol.RequestKind {
				if frame.Sequence != 0 || completed[frame.RequestID] || pending[frame.RequestID] != nil || len(pending) >= 8 {
					return errors.New("invalid git request state")
				}
				var request remotegit.Request
				if err := remotegit.Decode(frame.Payload, &request); err != nil {
					return err
				}
				if request.InputBytes < 0 || request.InputBytes > remotegit.MaximumInputBytes || (strings.HasPrefix(request.Method, "github.") && request.InputBytes > 1024*1024) {
					return errors.New("invalid git input size")
				}
				if (request.Method == "git.replace" || request.Method == "git.conflictStage") && request.InputBytes > remotegit.ConflictInputLimit {
					return errors.New("invalid conflict input size")
				}
				jobContext, jobCancel := context.WithCancel(ctx)
				job := &gitPending{request: request, context: jobContext, cancel: jobCancel, sequence: 1}
				pending[frame.RequestID] = job
				if request.InputBytes > 0 {
					if request.Method != "git.run" && request.Method != "github.http" && request.Method != "git.replace" && request.Method != "git.conflictStage" {
						return errors.New("unexpected git input")
					}
					job.input, err = os.CreateTemp("", "ibudo-git-input-*")
					if err != nil {
						return err
					}
				} else {
					start(frame.RequestID, job)
				}
				continue
			}
			job := pending[frame.RequestID]
			if job == nil && completed[frame.RequestID] && frame.MessageKind == protocol.CancellationKind {
				continue
			}
			if job == nil || frame.Sequence != job.sequence {
				return errors.New("invalid git input sequence")
			}
			job.sequence++
			if frame.MessageKind == protocol.CancellationKind {
				job.cancel()
				if !job.running {
					start(frame.RequestID, job)
				}
				continue
			}
			if frame.MessageKind != protocol.EventKind || job.running || job.input == nil {
				return errors.New("unexpected git input")
			}
			var event remotegit.Event
			if err := remotegit.Decode(frame.Payload, &event); err != nil {
				return err
			}
			if event.Kind != "stdin" || len(event.Data) == 0 || len(event.Data) > remotegit.ChunkBytes || job.received+int64(len(event.Data)) > job.request.InputBytes {
				return errors.New("invalid git input chunk")
			}
			if _, err := job.input.Write(event.Data); err != nil {
				return err
			}
			job.received += int64(len(event.Data))
			if job.received == job.request.InputBytes {
				if _, err := job.input.Seek(0, 0); err != nil {
					return err
				}
				start(frame.RequestID, job)
			}
		}
	}
}

func closeGitInput(job *gitPending) {
	if job.input != nil {
		_ = job.input.Close()
		_ = os.Remove(job.input.Name())
	}
}
