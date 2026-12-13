package server

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"
	"sync"
	"time"

	"ibudo-remote/gitrepository"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/hostapi"
)

type sshGitBinding struct {
	token, root string
	revision    uint64
}
type sshGitContext struct {
	repository, root string
	revision         uint64
}
type sshRemoteGit struct {
	retired    map[*sshclient.Client]bool
	mu         sync.Mutex
	start      func() (*sshclient.Client, error)
	client     *sshclient.Client
	starting   chan struct{}
	startError error
	revision   uint64
	bindings   map[string]sshGitBinding
	contexts   map[string]sshGitContext
	closed     bool
}

func (g *sshRemoteGit) Close() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.closed = true
	if g.client != nil {
		g.client.Close()
	}
	for client := range g.retired {
		client.Close()
	}
	// The owner retains receipts after disconnect, but no longer needs a
	// transport or the closure holding its helper installation alive.
	g.client, g.start, g.retired = nil, nil, nil
	g.contexts = nil
}
func (g *sshRemoteGit) ValidateBinding(token, root string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	binding, ok := g.bindings[token]
	return ok && binding.root == root
}
func (g *sshRemoteGit) connection() (*sshclient.Client, uint64, error) {
	g.mu.Lock()
	if g.closed {
		g.mu.Unlock()
		return nil, 0, sshclient.ErrClosed
	}
	if g.starting != nil {
		ready := g.starting
		g.mu.Unlock()
		<-ready
		g.mu.Lock()
		client, revision, err := g.client, g.revision, g.startError
		if g.closed {
			err = sshclient.ErrClosed
		}
		g.mu.Unlock()
		return client, revision, err
	}
	if g.client != nil {
		select {
		case <-g.client.Done():
			g.client = nil
		default:
			client, revision := g.client, g.revision
			g.mu.Unlock()
			return client, revision, nil
		}
	}
	ready := make(chan struct{})
	g.starting = ready
	start := g.start
	g.mu.Unlock()
	client, err := start()
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.closed {
		if client != nil {
			client.Close()
		}
		client = nil
		err = sshclient.ErrClosed
	}
	if err == nil {
		g.client = client
		g.revision++
		g.contexts = map[string]sshGitContext{}
	}
	g.startError = err
	g.starting = nil
	close(ready)
	return client, g.revision, err
}
func (g *sshRemoteGit) Execute(ctx context.Context, request gitrepository.Request, input *os.File, emit func(gitrepository.Event) error) gitrepository.Result {
	return g.execute(ctx, request, input, emit, true)
}
func (g *sshRemoteGit) execute(ctx context.Context, request gitrepository.Request, input *os.File, emit func(gitrepository.Event) error, canRenew bool) gitrepository.Result {
	originalRequest := request
	failure := func(code string) gitrepository.Result { return gitrepository.Result{ExitCode: 1, Code: code} }
	client, revision, err := g.connection()
	if err != nil {
		return failure("unavailable")
	}
	if strings.HasPrefix(request.Method, "github.") {
		supported := false
		for _, capability := range client.Capabilities() {
			if capability == "github.http" {
				supported = true
			}
		}
		if !supported {
			return failure("unavailable")
		}
	}
	originalToken := request.Repository
	if request.Method != "git.discover" {
		g.mu.Lock()
		binding, ok := g.bindings[originalToken]
		g.mu.Unlock()
		if !ok || binding.root != request.Root {
			return failure("invalid_repository")
		}
		if binding.revision != revision {
			if request.GitHubContext != "" || strings.HasPrefix(request.Method, "github.") {
				return failure("stale_context")
			}
			discovery := g.Execute(ctx, gitrepository.Request{Method: "git.discover", CWD: binding.root}, nil, func(gitrepository.Event) error { return nil })
			if discovery.ExitCode != 0 {
				return discovery
			}
			g.mu.Lock()
			binding = g.bindings[originalToken]
			g.mu.Unlock()
			if binding.revision != revision {
				return failure("invalid_repository")
			}
		}
		request.Repository = binding.token
		contextID := request.GitHubContext
		if strings.HasPrefix(request.Method, "github.") && request.Method != "github.begin" {
			contextID = request.Context
		}
		if contextID != "" {
			g.mu.Lock()
			bound, ok := g.contexts[contextID]
			g.mu.Unlock()
			if !ok || bound.repository != originalToken || bound.root != request.Root || bound.revision != revision {
				return failure("stale_context")
			}
		}
	}
	timeout := time.Duration(request.TimeoutMS)*time.Millisecond + 5*time.Second
	if timeout < 5*time.Second {
		timeout = 35 * time.Second
	}
	if timeout > time.Hour {
		timeout = time.Hour
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	payload, err := json.Marshal(request)
	if err != nil {
		return failure("invalid_request")
	}
	pending, err := client.StartRequestContext(ctx, sshclient.GitChannel, payload)
	if errors.Is(err, sshclient.ErrRequestBudget) {
		if canRenew && g.retire(client) {
			return g.execute(ctx, originalRequest, input, emit, false)
		}
		return failure("unavailable")
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return gitrepository.Result{ExitCode: 1, Code: "interrupted", Cancelled: true}
	}
	// A non-budget write failure may already have reached the remote helper.
	if emit(gitrepository.Event{Kind: "dispatched"}) != nil || err != nil {
		if pending != nil {
			pending.Cancel()
		}
		return failure("interrupted")
	}
	result := executeSSHGitRequest(ctx, client, pending, request, input, emit)
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.closed {
		return gitrepository.Result{ExitCode: 1, Code: "interrupted", DidStart: result.DidStart}
	}
	if g.revision != revision {
		// A draining transport can still acknowledge an accepted mutation. Keep its
		// result, but never publish bindings or contexts from the retired transport.
		if request.Method != "git.discover" && request.Method != "github.begin" {
			return result
		}
		return gitrepository.Result{ExitCode: 1, Code: "interrupted", DidStart: result.DidStart}
	}
	if request.Method == "git.discover" && result.ExitCode == 0 {
		// Aliases live as long as the service so open panes and receipt retries
		// survive transport rolls; cap distinct roots like the helper does.
		aliases := make(map[string]string, len(g.bindings))
		for alias, known := range g.bindings {
			aliases[known.root] = alias
		}
		added := 0
		for _, binding := range result.Repositories {
			if aliases[binding.Root] == "" {
				added++
			}
		}
		if len(g.bindings)+added > gitrepository.MaximumBindings {
			return failure("too_large")
		}
		for i, binding := range result.Repositories {
			alias := aliases[binding.Root]
			if alias == "" {
				alias = git.OpaqueToken()
				aliases[binding.Root] = alias
			}
			if alias == "" {
				return failure("unavailable")
			}
			g.bindings[alias] = sshGitBinding{binding.Token, binding.Root, revision}
			result.Repositories[i].Token = alias
		}
	}
	if request.Method == "github.begin" && result.Context != "" {
		g.contexts[result.Context] = sshGitContext{originalToken, request.Root, revision}
	}
	if request.Method == "github.end" {
		delete(g.contexts, request.Context)
	}
	return result
}

func executeSSHGitRequest(ctx context.Context, client *sshclient.Client, pending *sshclient.Request, request gitrepository.Request, input *os.File, emit func(gitrepository.Event) error) gitrepository.Result {
	didStart := false
	failure := func() gitrepository.Result {
		return gitrepository.Result{ExitCode: 1, Code: "interrupted", DidStart: didStart, Cancelled: ctx.Err() != nil}
	}
	protocolFailure := func() gitrepository.Result {
		client.Close()
		return failure()
	}
	defer pending.Cancel()
	writeDone := make(chan error, 1)
	go func() {
		if request.InputBytes == 0 {
			writeDone <- nil
			return
		}
		if input == nil {
			writeDone <- errors.New("missing input")
			return
		}
		remaining := request.InputBytes
		buffer := make([]byte, gitrepository.ChunkBytes)
		for remaining > 0 {
			n, err := io.ReadFull(input, buffer[:min(int64(len(buffer)), remaining)])
			if err != nil {
				writeDone <- err
				return
			}
			payload, _ := json.Marshal(gitrepository.Event{Kind: "stdin", Data: buffer[:n]})
			if err := pending.Input(payload); err != nil {
				writeDone <- err
				return
			}
			remaining -= int64(n)
		}
		writeDone <- nil
	}()
	for {
		frame, err := pending.Next(ctx)
		if err != nil {
			return failure()
		}
		if frame.MessageKind == "event" {
			var event gitrepository.Event
			if hostapi.Decode(frame.Payload, &event) != nil {
				return protocolFailure()
			}
			if len(event.Data) > gitrepository.ChunkBytes {
				return protocolFailure()
			}
			switch event.Kind {
			case "started":
				if didStart || strings.HasPrefix(request.Method, "github.") {
					return protocolFailure()
				}
				didStart = true
			case "stdout", "stderr":
				if !didStart || event.Data == nil {
					return protocolFailure()
				}
			case "body":
				if !strings.HasPrefix(request.Method, "github.") || event.Data == nil {
					return protocolFailure()
				}
			default:
				return protocolFailure()
			}
			if emit(event) != nil {
				return protocolFailure()
			}
			continue
		}
		if frame.MessageKind != "response" {
			return protocolFailure()
		}
		var result gitrepository.Result
		if hostapi.Decode(frame.Payload, &result) != nil {
			return protocolFailure()
		}
		select {
		case err := <-writeDone:
			if err != nil {
				return failure()
			}
		case <-ctx.Done():
			return failure()
		}
		return result
	}
}
