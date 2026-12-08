package server

import (
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unicode/utf8"
)

// Protected input is never an exchange job, receipt, or replayable request.
type sshProtectedInputGate struct {
	mu      sync.Mutex
	pending atomic.Int32
}

func (s *server) writeSSHOrdinaryInput(t *terminal, data []byte) error {
	t.protectedInput.pending.Add(1)
	defer t.protectedInput.pending.Add(-1)
	t.protectedInput.mu.Lock()
	defer t.protectedInput.mu.Unlock()
	if t.master == nil {
		return nil
	}
	_, err := t.master.Write(data)
	return err
}

// serveSSHProtected handles exactly one exclusive native-owner connection.
// Registration belongs to a dedicated Unix listener, never the host protocol.
func (s *server) serveSSHProtected(conn net.Conn) {
	s.serveSSHProtectedWithPeer(conn, authenticateHostPeer)
}

func (s *server) serveSSHProtectedWithPeer(conn net.Conn, authenticate func(net.Conn) hostPeerAuthorization) {
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	header, err := readSSHProtectedFrame(conn, 4096)
	if err != nil {
		return
	}
	var request struct {
		sshConnectionResource
		Purpose string `json:"purpose"`
	}
	if json.Unmarshal(header, &request) != nil || !authenticate(conn).directOwnerGUI {
		return
	}
	resource := request.sshConnectionResource
	if !s.sshProtectedAvailable(resource, request.Purpose) {
		conn.Write([]byte{2})
		return
	}
	if _, err = conn.Write([]byte{1}); err != nil {
		return
	}
	// Native user presence may take time; no protected data is retained after this request.
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	secret, err := readSSHProtectedFrame(conn, 4096)
	defer clear(secret)
	if err != nil || !authenticate(conn).directOwnerGUI {
		return
	}
	if !validSSHProtectedSecret(secret) {
		conn.Write([]byte{2})
		return
	}
	result := s.deliverSSHProtected(resource, secret, request.Purpose)
	conn.Write([]byte{result})
}

func readSSHProtectedFrame(reader io.Reader, maximum uint32) ([]byte, error) {
	var length [4]byte
	if _, err := io.ReadFull(reader, length[:]); err != nil {
		return nil, err
	}
	count := binary.BigEndian.Uint32(length[:])
	if count == 0 || count > maximum {
		return nil, io.ErrUnexpectedEOF
	}
	data := make([]byte, count)
	if _, err := io.ReadFull(reader, data); err != nil {
		clear(data)
		return nil, err
	}
	return data, nil
}

func validSSHProtectedSecret(secret []byte) bool {
	if len(secret) == 0 || len(secret) > 4096 || !utf8.Valid(secret) {
		return false
	}
	for _, value := range secret {
		if value == 0 || value == 10 || value == 13 {
			return false
		}
	}
	return true
}

func (s *server) sshProtectedTerminalLocked(resource sshConnectionResource, purpose string) *terminal {
	c := s.sshConnections[resource.ConnectionID]
	if c == nil || c.snapshot.Resource != resource || c.snapshot.Closed ||
		!sshProtectedPurposeAllowed(c.snapshot.State, purpose) {
		return nil
	}
	t := s.terminals[resource.TerminalID]
	if t == nil || t.managed == nil || t.managed.ConnectionID != resource.ConnectionID || t.managed.Generation != resource.Generation {
		return nil
	}
	return t
}

func (s *server) sshProtectedAvailable(resource sshConnectionResource, purpose string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	t := s.sshProtectedTerminalLocked(resource, purpose)
	if t == nil || !t.protectedInput.mu.TryLock() {
		return false
	}
	defer t.protectedInput.mu.Unlock()
	t.mu.Lock()
	defer t.mu.Unlock()
	return !t.closed && !t.exited && t.master != nil && t.protectedInput.pending.Load() == 0
}

func (s *server) deliverSSHProtected(resource sshConnectionResource, secret []byte, purpose string) byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	t := s.sshProtectedTerminalLocked(resource, purpose)
	if t == nil || !t.protectedInput.mu.TryLock() {
		return 2
	}
	defer t.protectedInput.mu.Unlock()
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.closed || t.exited || t.master == nil || t.protectedInput.pending.Load() != 0 {
		return 2
	}
	// One write avoids interleaving. Never retry a partial or uncertain write.
	raw, err := t.master.SyscallConn()
	if err != nil {
		return 3
	}
	count := 0
	var writeErr error
	if err = raw.Control(func(fd uintptr) { count, writeErr = syscall.Write(int(fd), secret) }); err != nil {
		return 3
	}
	err = writeErr
	return sshProtectedWriteResult(count, len(secret), err)
}

func sshProtectedWriteResult(count, length int, err error) byte {
	if count == length && err == nil {
		return 1
	}
	if count > 0 {
		return 4
	}
	return 3
}

// os.NewFile registers an already-nonblocking descriptor with Go's poller.
// Keep managed PTY reads and ordinary writes pollable; protected writes bypass
// retries using one syscall on the same descriptor.
func prepareSSHProtectedPTY(t *terminal) error {
	syscall.ForkLock.RLock()
	fd, err := syscall.Dup(int(t.master.Fd()))
	if err == nil {
		syscall.CloseOnExec(fd)
	}
	syscall.ForkLock.RUnlock()
	if err != nil {
		return err
	}
	if err = syscall.SetNonblock(fd, true); err != nil {
		syscall.Close(fd)
		return err
	}
	master := os.NewFile(uintptr(fd), "managed-ssh-pty")
	if master == nil {
		syscall.Close(fd)
		return os.ErrInvalid
	}
	t.master.Close()
	t.master = master
	return nil
}

func sshProtectedPurposeAllowed(state sshConnectionState, purpose string) bool {
	switch purpose {
	case "login_password", "private_key_passphrase":
		return state == sshAuthenticating
	case "administrator_password":
		return state == sshConnected
	default:
		return false
	}
}
