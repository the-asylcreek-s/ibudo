// Package hosttools runs a local PTY's tool bridge with the same ingress as managed SSH.
package hosttools

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net"
	"path/filepath"
	"reflect"
	"sync"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/nvimdisc"
)

type Snapshot = remotetool.Snapshot
type Registration = remotetool.Registration
type Request = remotetool.Request
type Service = remotetool.Service
type Address = remotetool.Address

type Comment = remotetool.Comment

const OpenInIbudoMethod = remotetool.OpenInIbudoMethod

type EditorRequestForwarder func(*Session, Request) (any, error)

const DebugEnvironmentKey = remotetool.DebugEnvironmentKey

type Session struct {
	service *remotetool.Service
	// ingress and publication give the tty route a socket to resolve to: a route names its channel
	// by locator, and the host verifies that locator is this session's before it acts.
	ingress     *ingress.Entry
	publication *remotecwd.Publication
	root        string
	helper      string
	channel     string

	mu        sync.Mutex
	closeOnce sync.Once
	closed    bool
	unroute   func()
	pty       remotetool.HostPTY
	onChange  func()
	published []Registration
}

// SetOnChange registers a callback for every change of the observed registrations,
// including their disappearance when the session closes. It must not block.
func (s *Session) SetOnChange(onChange func()) {
	s.mu.Lock()
	s.onChange = onChange
	s.mu.Unlock()
}

func (s *Session) notifyChange() {
	s.mu.Lock()
	onChange := s.onChange
	s.mu.Unlock()
	if onChange != nil {
		onChange()
	}
}

// Discovery says which unconfigured tools a pane looks for in its foreground job.
type Discovery struct{ Nvim, Tmux bool }

func Start(home, helper string, debug bool, discovery Discovery, terminalID, epoch string, forwardEditorRequest EditorRequestForwarder) (*Session, error) {
	var secret [32]byte
	var locator [16]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return nil, err
	}
	if _, err := rand.Read(locator[:]); err != nil {
		return nil, err
	}
	encode := base64.RawURLEncoding.EncodeToString
	configChannel := "v1." + encode(secret[:]) + "." + encode(locator[:])
	channel, err := remotetool.DeriveChannel(configChannel)
	if err != nil {
		return nil, err
	}
	entry, err := ingress.Create("/tmp")
	if err != nil {
		return nil, err
	}
	session := &Session{
		ingress: entry,
		root:    remotetool.OwnerToolRoot(home, debug),
		helper:  helper,
		channel: channel,
	}
	if err := session.listen(configChannel, remotetool.SessionAddress{
		RemoteCapabilitySessionID: rand.Text(),
		PaneContentID:             terminalID,
		ConnectionGeneration:      epoch,
	}, forwardEditorRequest, discovery); err != nil {
		session.Close()
		return nil, err
	}
	return session, nil
}

func (s *Session) listen(config string, address remotetool.SessionAddress, forwardEditorRequest EditorRequestForwarder, discovery Discovery) error {
	channel, err := remotecwd.ParseChannel(s.channel)
	if err != nil {
		return err
	}
	s.publication, err = remotecwd.Publish(filepath.Join(s.root, "remote-cwd-v1"), channel.LocatorHex(), s.ingress.Path)
	if err != nil {
		return err
	}
	s.service = remotetool.New(func(snapshot Snapshot) bool {
		s.mu.Lock()
		open := !s.closed
		changed := open && !reflect.DeepEqual(s.published, snapshot.Registrations)
		if changed {
			s.published = snapshot.Registrations
		}
		s.mu.Unlock()
		if changed {
			s.notifyChange()
		}
		return open
	})
	if err := s.service.Configure(remotetool.Configuration{Address: address, Channel: config}); err != nil {
		return err
	}
	if forwardEditorRequest != nil {
		forward := func(request Request) (any, error) { return forwardEditorRequest(s, request) }
		s.service.SetCommentForwarder(forward)
		s.service.SetOpenForwarder(forward)
	}
	if discovery.Tmux {
		s.service.Foreground().Add(remotetool.NewTmuxDiscoverer(s.service, remotetool.SharedTmuxHub()))
	}
	if discovery.Nvim {
		s.service.Foreground().Add(nvimdisc.New(s.service))
	}
	go s.drain()
	return nil
}

// drain closes whatever connects to the published socket: nothing speaks to it any more.
func (s *Session) drain() {
	for {
		conn, err := s.ingress.Accept()
		if err != nil {
			return
		}
		conn.Close()
	}
}

func (s *Session) Environment() []string {
	return []string{"IBUDO_REMOTE_TOOL_HELPER=" + s.helper, "IBUDO_REMOTE_TOOL_CHANNEL=" + s.channel}
}

// Service is the pane's tool service. Production code reaches it only through the discoverers
// Start installs; tests use it to stand in for one.
func (s *Session) Service() *Service { return s.service }

func (s *Session) Snapshot() Snapshot { return s.service.Observation() }

// TmuxObserver receives what the process's tmux hub sees on every session it watches.
type TmuxObserver = remotetool.TmuxObserver

// ObserveTmux adds o to the hub every pane's tmux discoverer shares, until stop runs.
func ObserveTmux(o TmuxObserver) (stop func()) { return remotetool.ObserveTmux(o) }

// AddForegroundDiscoverer registers d for this pane's foreground changes.
func (s *Session) AddForegroundDiscoverer(d foreground.Discoverer) {
	s.service.Foreground().Add(d)
}

// ObserveForeground reports the pane's current foreground job to the tool discoverers.
func (s *Session) ObserveForeground(identity foreground.Identity) {
	s.service.Foreground().Update(identity)
}

func (s *Session) Action(incarnation string, payload json.RawMessage) error {
	var action Request
	if remotetool.Decode(payload, &action) != nil || (action.Method != "tool.nvim.open" && action.Method != "tool.tmux.select") {
		return errors.New("invalid_request")
	}
	if action.Address.RemoteCapabilitySessionID != incarnation {
		return errors.New("stale_tool_identity")
	}
	s.mu.Lock()
	closed, owner := s.closed, s.pty
	s.mu.Unlock()
	if closed {
		return errors.New("tool_unavailable")
	}
	return s.service.HostAction(action, owner)
}

func (s *Session) PublishTTY(tty string, pid int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return net.ErrClosed
	}
	unroute, err := remotetool.PublishOwnerTTYRoute(s.root, s.helper, s.channel, tty, pid)
	if err == nil {
		s.unroute = unroute
		s.pty.TTY, s.pty.RouteRoot = tty, s.root
	}
	return err
}

func (s *Session) IsClosed() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.closed
}

func (s *Session) Close() {
	s.closeOnce.Do(func() {
		s.mu.Lock()
		s.closed = true
		s.mu.Unlock()
		_ = s.ingress.Close()
		if s.service != nil {
			s.service.Close()
		}
		if s.publication != nil {
			_ = s.publication.Close()
		}
		if s.unroute != nil {
			s.unroute()
		}
		s.notifyChange()
	})
}
