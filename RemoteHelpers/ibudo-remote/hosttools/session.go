// Package hosttools runs a local PTY's tool bridge with the same ingress as managed SSH.
package hosttools

import (
	"bufio"
	"crypto/rand"
	"encoding/base64"
	"net"
	"path/filepath"
	"sync"
	"time"

	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/remotetool"
)

type Snapshot = remotetool.Snapshot
type Registration = remotetool.Registration

const DebugEnvironmentKey = remotetool.DebugEnvironmentKey

type Session struct {
	service     *remotetool.Service
	ingress     *ingress.Entry
	publication *remotecwd.Publication
	root        string
	helper      string
	channel     string
	dual        bool

	mu        sync.Mutex
	closeOnce sync.Once
	closed    bool
	unroute   func()
	snapshot  Snapshot
}

func Start(home, helper string, debug, dual bool, terminalID, epoch string) (*Session, error) {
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
		dual:    dual,
	}
	if err := session.listen(configChannel, remotetool.SessionAddress{
		RemoteCapabilitySessionID: encode(locator[:]),
		PaneContentID:             terminalID,
		ConnectionGeneration:      epoch,
	}); err != nil {
		session.Close()
		return nil, err
	}
	return session, nil
}

func (s *Session) listen(config string, address remotetool.SessionAddress) error {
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
		defer s.mu.Unlock()
		if s.closed {
			return false
		}
		s.snapshot = snapshot
		return true
	})
	if err := s.service.Configure(remotetool.Configuration{Address: address, Channel: config}); err != nil {
		return err
	}
	go s.accept()
	return nil
}

func (s *Session) accept() {
	slots := make(chan struct{}, 16)
	for {
		conn, err := s.ingress.Accept()
		if err != nil {
			return
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				defer conn.Close()
				_ = conn.SetDeadline(time.Now().Add(time.Second))
				reader := bufio.NewReaderSize(conn, 4096)
				if line, err := reader.ReadSlice('\n'); err == nil {
					s.service.Handle(conn, line, reader)
				}
			}()
		default:
			conn.Close()
		}
	}
}

func (s *Session) Environment() []string {
	key := "IBUDO_REMOTE_TOOL_HELPER"
	if s.dual {
		// Plugins that predate dual registration only recognize the original key.
		key = "IBUDO_REMOTE_TOOL_DUAL_HELPER"
	}
	return []string{key + "=" + s.helper, "IBUDO_REMOTE_TOOL_CHANNEL=" + s.channel}
}

func (s *Session) Snapshot() Snapshot {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.snapshot
}

func (s *Session) PublishTTY(tty string, pid int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return net.ErrClosed
	}
	unroute, err := remotetool.PublishOwnerTTYRoute(s.root, s.helper, s.channel, tty, pid, s.dual)
	if err == nil {
		s.unroute = unroute
	}
	return err
}

func (s *Session) Close() {
	s.closeOnce.Do(func() {
		s.mu.Lock()
		s.closed = true
		s.snapshot = Snapshot{}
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
	})
}
