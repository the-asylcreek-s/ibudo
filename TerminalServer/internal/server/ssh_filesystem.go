package server

import (
	"context"
	"errors"
	"sync"

	"ibudo-remote/sshclient"
)

type sshFileRequester interface {
	Request(context.Context, sshclient.Channel, []byte) (sshclient.Frame, error)
}

// Only a pre-dispatch history limit replaces a required filesystem transport.
// Unexpected transport loss still invalidates the helper session.
type sshFilesystem struct {
	mu       sync.Mutex
	client   *sshclient.Client
	retired  map[*sshclient.Client]bool
	start    func() (*sshclient.Client, error)
	starting chan struct{}
	done     chan struct{}
	closed   bool
	err      error
	// Reports budget retirements ("retired", "gave_up") with the client's request and in-flight counts.
	traceBudget func(code string, requests, pending int)
	// The exhausted client whose refusal was already traced; later refusals until a retired client
	// drains are the same event.
	gaveUpTraced *sshclient.Client
}

func newSSHFilesystem(client *sshclient.Client, start func() (*sshclient.Client, error)) *sshFilesystem {
	f := &sshFilesystem{client: client, start: start, retired: map[*sshclient.Client]bool{}, done: make(chan struct{})}
	go f.watch(client)
	return f
}
func (f *sshFilesystem) Done() <-chan struct{} { return f.done }
func (f *sshFilesystem) Err() error {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.err
}
func (f *sshFilesystem) watch(client *sshclient.Client) {
	<-client.Done()
	f.mu.Lock()
	unexpected := f.client == client && !f.closed
	delete(f.retired, client)
	f.mu.Unlock()
	if unexpected {
		f.Close()
	}
}
func (f *sshFilesystem) Close() {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.closed {
		return
	}
	f.closed = true
	close(f.done)
	if f.client != nil {
		f.client.Close()
	}
	for client := range f.retired {
		client.Close()
	}
}
func (f *sshFilesystem) connection(ctx context.Context) (*sshclient.Client, error) {
	for {
		f.mu.Lock()
		if f.closed {
			f.mu.Unlock()
			return nil, sshclient.ErrClosed
		}
		if f.client != nil {
			client := f.client
			f.mu.Unlock()
			return client, nil
		}
		if f.starting != nil {
			ready := f.starting
			f.mu.Unlock()
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-ready:
			}
			continue
		}
		ready := make(chan struct{})
		f.starting = ready
		f.mu.Unlock()
		client, err := f.start()
		f.mu.Lock()
		if f.closed {
			if client != nil {
				client.Close()
			}
			err = sshclient.ErrClosed
		} else if err == nil {
			f.client = client
			go f.watch(client)
		} else {
			f.err = err
		}
		f.starting = nil
		close(ready)
		f.mu.Unlock()
		if err != nil {
			f.Close()
			return nil, err
		}
		return client, nil
	}
}
func (f *sshFilesystem) replaced(client *sshclient.Client) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.client != client && !f.closed
}
func (f *sshFilesystem) Request(ctx context.Context, channel sshclient.Channel, payload []byte) (sshclient.Frame, error) {
	for attempts := 0; attempts < 2; attempts++ {
		client, err := f.connection(ctx)
		if err != nil {
			return sshclient.Frame{}, err
		}
		frame, err := client.Request(ctx, channel, payload)
		// A retired client closes once it drains, so a caller that picked it up just before sees it
		// closed rather than spent, with nothing sent. Only a write that timed out can close it after the
		// request went out; a folder it created is then reported as already there.
		if !errors.Is(err, sshclient.ErrRequestBudget) && !(errors.Is(err, sshclient.ErrClosed) && f.replaced(client)) {
			return frame, err
		}
		f.mu.Lock()
		code := ""
		switch {
		case f.client != client:
		case len(f.retired) >= 2:
			if f.gaveUpTraced != client {
				f.gaveUpTraced, code = client, "gave_up"
			}
		default:
			code = "retired"
			f.client = nil
			f.retired[client] = true
		}
		gaveUp := f.client == client
		f.mu.Unlock()
		if code != "" && f.traceBudget != nil {
			requests, pending := client.Stats()
			f.traceBudget(code, requests, pending)
		}
		if gaveUp {
			return sshclient.Frame{}, sshclient.ErrRequestBudget
		}
		client.Retire()
	}
	return sshclient.Frame{}, sshclient.ErrRequestBudget
}
