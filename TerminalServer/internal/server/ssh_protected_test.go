package server

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"github.com/creack/pty"
	"io"
	"net"
	"os"
	"syscall"
	"testing"
	"time"
)

func TestSSHProtectedFramingAndSecretValidation(t *testing.T) {
	t.Parallel()
	for _, secret := range [][]byte{nil, []byte("\n"), []byte("a\rb"), {0xff}, {0}, make([]byte, 4097)} {
		if validSSHProtectedSecret(secret) {
			t.Fatal("accepted invalid secret")
		}
	}
	if !validSSHProtectedSecret([]byte("pässword")) {
		t.Fatal("rejected valid UTF8")
	}
	var frame bytes.Buffer
	binary.Write(&frame, binary.BigEndian, uint32(6))
	frame.WriteString("secret")
	got, err := readSSHProtectedFrame(&frame, 4096)
	if err != nil || string(got) != "secret" {
		t.Fatalf("frame: %q %v", got, err)
	}
	binary.Write(&frame, binary.BigEndian, uint32(4097))
	if _, err = readSSHProtectedFrame(&frame, 4096); err == nil {
		t.Fatal("accepted oversized frame")
	}
}

func TestSSHProtectedExactResourceAndPendingOrdinaryInput(t *testing.T) {
	t.Parallel()
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()
	resource := sshConnectionResource{ConnectionID: "connection", Generation: "generation", TerminalID: "terminal"}
	term := &terminal{master: writer, managed: &managedTerminalReference{resource.ConnectionID, resource.Generation}}
	s := &server{terminals: map[string]*terminal{resource.TerminalID: term}, sshConnections: map[string]*sshConnection{resource.ConnectionID: {snapshot: &sshConnectionSnapshot{Resource: resource, State: sshAuthenticating}}}}
	stale := resource
	stale.Generation = "replacement"
	if result := s.deliverSSHProtected(stale, []byte("secret"), "login_password"); result != 2 {
		t.Fatalf("stale=%d", result)
	}
	term.protectedInput.pending.Add(1)
	if result := s.deliverSSHProtected(resource, []byte("secret"), "login_password"); result != 2 {
		t.Fatalf("pending=%d", result)
	}
	term.protectedInput.pending.Add(-1)
	if result := s.deliverSSHProtected(resource, []byte("secret"), "login_password"); result != 1 {
		t.Fatalf("delivery=%d", result)
	}
	got := make([]byte, 6)
	if _, err = io.ReadFull(reader, got); err != nil || string(got) != "secret" {
		t.Fatalf("PTY=%q %v", got, err)
	}
	term.exited = true
	if result := s.deliverSSHProtected(resource, []byte("secret"), "login_password"); result != 2 {
		t.Fatalf("exited=%d", result)
	}
}

func TestSSHProtectedPTYRemainsPollable(t *testing.T) {
	t.Parallel()
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	term := &terminal{master: writer}
	if err = prepareSSHProtectedPTY(term); err != nil {
		t.Fatal(err)
	}
	defer term.master.Close()
	raw, err := term.master.SyscallConn()
	if err != nil {
		t.Fatal(err)
	}
	nonblock := false
	raw.Control(func(fd uintptr) {
		flags, _, _ := syscall.Syscall(syscall.SYS_FCNTL, fd, syscall.F_GETFL, 0)
		nonblock = flags&syscall.O_NONBLOCK != 0
	})
	if !nonblock {
		t.Fatal("protected descriptor is blocking")
	}
	s := &server{}
	if err = s.writeSSHOrdinaryInput(term, []byte("ordinary")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 8)
	if _, err = io.ReadFull(reader, got); err != nil || string(got) != "ordinary" {
		t.Fatalf("ordinary=%q %v", got, err)
	}
}

func TestSSHProtectedPeerEvaluatedAfterCompleteRequest(t *testing.T) {
	t.Parallel()
	client, peer := net.Pipe()
	defer client.Close()
	resource := sshConnectionResource{ConnectionID: "connection", Generation: "generation", TerminalID: "terminal"}
	s := &server{sshConnections: map[string]*sshConnection{}, terminals: map[string]*terminal{}}
	called := make(chan struct{}, 1)
	done := make(chan struct{})
	go func() {
		defer close(done)
		s.serveSSHProtectedWithPeer(peer, func(net.Conn) hostPeerAuthorization { called <- struct{}{}; return hostPeerAuthorization{} })
	}()
	header, _ := json.Marshal(struct {
		sshConnectionResource
		Purpose string `json:"purpose"`
	}{resource, "login_password"})
	var prefix [4]byte
	binary.BigEndian.PutUint32(prefix[:], uint32(len(header)))
	client.Write(prefix[:])
	client.Write(header[:len(header)-1])
	select {
	case <-called:
		t.Fatal("authorized incomplete request")
	default:
	}
	client.Write(header[len(header)-1:])
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("rejected peer stalled")
	}
	select {
	case <-called:
	default:
		t.Fatal("peer not authenticated")
	}
}

func TestSSHProtectedBackpressureDoesNotBlock(t *testing.T) {
	t.Parallel()
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	term := &terminal{master: writer}
	if err = prepareSSHProtectedPTY(term); err != nil {
		t.Fatal(err)
	}
	defer term.master.Close()
	raw, _ := term.master.SyscallConn()
	raw.Control(func(fd uintptr) {
		bytes := make([]byte, 4096)
		for {
			_, err = syscall.Write(int(fd), bytes)
			if err != nil {
				break
			}
		}
	})
	resource := sshConnectionResource{ConnectionID: "connection", Generation: "generation", TerminalID: "terminal"}
	term.managed = &managedTerminalReference{resource.ConnectionID, resource.Generation}
	s := &server{terminals: map[string]*terminal{resource.TerminalID: term}, sshConnections: map[string]*sshConnection{resource.ConnectionID: {snapshot: &sshConnectionSnapshot{Resource: resource, State: sshAuthenticating}}}}
	if got := s.deliverSSHProtected(resource, []byte("secret"), "login_password"); got != 3 {
		t.Fatalf("backpressure=%d", got)
	}
}

func TestSSHProtectedSingleWriteOutcomes(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		count int
		err   error
		want  byte
	}{{6, nil, 1}, {0, syscall.EAGAIN, 3}, {2, errors.New("interrupted"), 4}, {6, errors.New("uncertain"), 4}} {
		if got := sshProtectedWriteResult(test.count, 6, test.err); got != test.want {
			t.Fatalf("write(%d,%v)=%d", test.count, test.err, got)
		}
	}
}

func TestSSHProtectedRealPTYOrdinaryInputAndOutput(t *testing.T) {
	t.Parallel()
	master, slave, err := pty.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer slave.Close()
	term := &terminal{master: master}
	if err = prepareSSHProtectedPTY(term); err != nil {
		master.Close()
		t.Fatal(err)
	}
	defer term.master.Close()
	if _, err = slave.Write([]byte("output\n")); err != nil {
		t.Fatal(err)
	}
	output := make([]byte, 32)
	if err = term.master.SetReadDeadline(time.Now().Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	count, err := term.master.Read(output)
	if err != nil || !bytes.Contains(output[:count], []byte("output")) {
		t.Fatalf("output=%q %v", output[:count], err)
	}
	s := &server{}
	if err = s.writeSSHOrdinaryInput(term, []byte("input\n")); err != nil {
		t.Fatal(err)
	}
	input := make([]byte, 6)
	if _, err = io.ReadFull(slave, input); err != nil || string(input) != "input\n" {
		t.Fatalf("input=%q %v", input, err)
	}
}

func TestSSHProtectedReauthenticatesAfterSecretRead(t *testing.T) {
	t.Parallel()
	reader, writer, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	defer writer.Close()
	resource := sshConnectionResource{ConnectionID: "connection", Generation: "generation", TerminalID: "terminal"}
	term := &terminal{master: writer, managed: &managedTerminalReference{resource.ConnectionID, resource.Generation}}
	s := &server{terminals: map[string]*terminal{resource.TerminalID: term}, sshConnections: map[string]*sshConnection{resource.ConnectionID: {snapshot: &sshConnectionSnapshot{Resource: resource, State: sshAuthenticating}}}}
	client, peer := net.Pipe()
	defer client.Close()
	calls := 0
	done := make(chan struct{})
	go func() {
		defer close(done)
		s.serveSSHProtectedWithPeer(peer, func(net.Conn) hostPeerAuthorization {
			calls++
			return hostPeerAuthorization{directOwnerGUI: calls == 1}
		})
	}()
	send := func(data []byte) {
		t.Helper()
		var count [4]byte
		binary.BigEndian.PutUint32(count[:], uint32(len(data)))
		if _, err := client.Write(count[:]); err != nil {
			t.Fatal(err)
		}
		if _, err := client.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	header, _ := json.Marshal(struct {
		sshConnectionResource
		Purpose string `json:"purpose"`
	}{resource, "login_password"})
	send(header)
	var ready [1]byte
	if _, err = io.ReadFull(client, ready[:]); err != nil || ready[0] != 1 {
		t.Fatalf("preflight=%v %v", ready, err)
	}
	send([]byte("secret"))
	if _, err = client.Read(ready[:]); err != io.EOF {
		t.Fatalf("rejected peer response=%v", err)
	}
	<-done
	if calls != 2 {
		t.Fatalf("peer checks=%d", calls)
	}
	writer.Close()
	data, err := io.ReadAll(reader)
	if err != nil || len(data) != 0 {
		t.Fatalf("rejected peer wrote %q %v", data, err)
	}
}

func TestSSHProtectedPurposeAndState(t *testing.T) {
	t.Parallel()
	resource := sshConnectionResource{ConnectionID: "connection", Generation: "generation", TerminalID: "terminal"}
	term := &terminal{managed: &managedTerminalReference{resource.ConnectionID, resource.Generation}}
	snapshot := &sshConnectionSnapshot{Resource: resource}
	s := &server{terminals: map[string]*terminal{resource.TerminalID: term},
		sshConnections: map[string]*sshConnection{resource.ConnectionID: {snapshot: snapshot}}}
	for _, state := range []sshConnectionState{sshAuthenticating, sshConnected, sshDisconnected, sshFailed} {
		snapshot.State = state
		for _, purpose := range []string{"login_password", "private_key_passphrase", "administrator_password", "", "unknown"} {
			want := (state == sshAuthenticating && (purpose == "login_password" || purpose == "private_key_passphrase")) ||
				(state == sshConnected && purpose == "administrator_password")
			if got := s.sshProtectedTerminalLocked(resource, purpose) != nil; got != want {
				t.Fatalf("state=%s purpose=%s allowed=%v want=%v", state, purpose, got, want)
			}
		}
	}
}
