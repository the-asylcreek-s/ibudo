package network

import (
	"bufio"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const (
	testDevice = "0123456789abcdef0123456789abcdef"
	testSecret = "test secret"
)

// writeAccess saves a device by hand.
func writeAccess(t *testing.T, dir string, enabled bool) {
	t.Helper()
	sum := sha256.Sum256([]byte(testSecret))
	data, err := json.Marshal(accessFile{Version: 1, Enabled: enabled, Devices: []savedDevice{{
		deviceRecord: deviceRecord{ID: testDevice, Name: "book", DeviceKind: "laptop", AddedAt: time.Date(2026, 12, 30, 1, 2, 3, 0, time.UTC)},
		SecretHash:   hex.EncodeToString(sum[:]),
	}}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, accessName), data, 0600); err != nil {
		t.Fatal(err)
	}
}

// openTest opens a server on a free loopback port. Its streams get "hello" and are then read to
// the end. changes receives once for each reported change.
func openTest(t *testing.T, dir string) (*Server, <-chan struct{}) {
	t.Helper()
	changes := make(chan struct{}, 100)
	server := Open(dir, "127.0.0.1:0", testServerPeer, func(conn net.Conn) {
		conn.Write([]byte("hello"))
		io.Copy(io.Discard, conn)
	}, func() { changes <- struct{}{} })
	t.Cleanup(server.Close)
	return server, changes
}

func address(t *testing.T, server *Server) string {
	t.Helper()
	return net.JoinHostPort("127.0.0.1", strconv.Itoa(server.Status().Port))
}

func bearer(token string) http.Header {
	return http.Header{"Authorization": {"Bearer " + token}}
}

func connect(t *testing.T, server *Server) *Conn {
	t.Helper()
	conn, _, err := dialTest("https://"+address(t, server)+"/v1/stream", bearer(testDevice+"."+testSecret))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(conn.Abort)
	expect(t, conn, "hello")
	return conn
}

func TestPrivateAddress(t *testing.T) {
	t.Parallel()
	for address, want := range map[string]bool{
		"127.0.0.1": true, "::1": true, "10.0.0.1": true, "172.16.0.1": true, "192.168.1.2": true,
		"100.64.0.1": true, "100.127.255.254": true, "fd12::1": true, "fe80::1%en0": true,
		"::ffff:192.168.1.2": true, "::ffff:100.100.0.1": true,
		"8.8.8.8": false, "100.63.255.255": false, "100.128.0.1": false, "172.32.0.1": false,
		"169.254.1.1": false, "2001:4860:4860::8888": false, "::ffff:8.8.8.8": false, "0.0.0.0": false, "::": false,
	} {
		if got := PrivateAddress(netip.MustParseAddr(address)); got != want {
			t.Errorf("PrivateAddress(%s) = %t", address, got)
		}
	}
}

type fakeConn struct {
	net.Conn
	peer, local net.IP
	closed      bool
}

func (c *fakeConn) RemoteAddr() net.Addr { return &net.TCPAddr{IP: c.peer, Port: 1} }
func (c *fakeConn) LocalAddr() net.Addr  { return &net.TCPAddr{IP: c.local, Port: 1} }
func (c *fakeConn) Close() error         { c.closed = true; return nil }

type fakeListener struct {
	net.Listener
	conns []net.Conn
}

func (l *fakeListener) Accept() (net.Conn, error) {
	conn := l.conns[0]
	l.conns = l.conns[1:]
	return conn, nil
}

func TestPublicPeerIsClosedBeforeAnythingIsRead(t *testing.T) {
	t.Parallel()
	// Reading from either would panic, as they wrap no connection.
	public := &fakeConn{peer: net.ParseIP("203.0.113.7")}
	private := &fakeConn{peer: net.ParseIP("192.168.1.2")}
	accepted, err := limit(&fakeListener{conns: []net.Conn{public, private}}).Accept()
	if err != nil || accepted != private || !public.closed || private.closed {
		t.Fatal(accepted, err, public.closed)
	}
}

func TestThirtyThirdConnectionWaits(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, _ := openTest(t, dir)
	// No idle connection may time out and free its place during the test.
	server.requestTimeout = time.Minute
	server.Start()
	target := address(t, server)
	var idle []net.Conn
	for range unsignedLimit {
		conn, err := net.Dial("tcp", target)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.Close() })
		idle = append(idle, conn)
	}
	handshake := func() <-chan *tls.Conn {
		done := make(chan *tls.Conn, 1)
		go func() {
			conn, err := tls.Dial("tcp", target, &tls.Config{InsecureSkipVerify: true})
			if err != nil {
				t.Error(err)
			}
			done <- conn
		}()
		return done
	}
	waits := func(done <-chan *tls.Conn) {
		t.Helper()
		select {
		case <-done:
			t.Fatal("got in while every place was taken")
		case <-time.After(100 * time.Millisecond):
		}
	}

	next := handshake()
	waits(next)
	idle[0].Close()
	signing := await(t, "a place after a close", next)
	t.Cleanup(func() { signing.Close() })

	next = handshake()
	waits(next)
	request, err := http.NewRequest("GET", "https://"+target+"/v1/stream", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header = bearer(testDevice + "." + testSecret)
	for name, value := range map[string]string{"Connection": "Upgrade", "Upgrade": "websocket", "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ=="} {
		request.Header.Set(name, value)
	}
	if err := request.Write(signing); err != nil {
		t.Fatal(err)
	}
	if response, err := http.ReadResponse(bufio.NewReader(signing), request); err != nil || response.StatusCode != http.StatusSwitchingProtocols {
		t.Fatal(response, err)
	}
	last := await(t, "a place after an upgrade", next)
	t.Cleanup(func() { last.Close() })
}

func TestRefusedBeforeUpgrade(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	var served atomic.Bool
	server := Open(dir, "127.0.0.1:0", testServerPeer, func(net.Conn) { served.Store(true) }, func() {})
	t.Cleanup(server.Close)
	server.Start()
	withOrigin := bearer(testDevice + "." + testSecret)
	withOrigin.Set("Origin", "")
	for name, test := range map[string]struct {
		header http.Header
		code   int
		body   string
	}{
		"no secret":    {nil, http.StatusUnauthorized, `{"code":"not_paired"}`},
		"empty secret": {bearer(testDevice + "."), http.StatusUnauthorized, `{"code":"not_paired"}`},
		"wrong secret": {bearer(testDevice + ".wrong"), http.StatusUnauthorized, `{"code":"not_paired"}`},
		"unknown ID":   {bearer(strings.Repeat("f", 32) + "." + testSecret), http.StatusUnauthorized, `{"code":"not_paired"}`},
		"no scheme":    {http.Header{"Authorization": {testDevice + "." + testSecret}}, http.StatusUnauthorized, `{"code":"not_paired"}`},
		"origin":       {withOrigin, http.StatusForbidden, ""},
	} {
		conn, response, err := dialTest("https://"+address(t, server)+"/v1/stream", test.header)
		if err == nil {
			conn.Abort()
			t.Fatal(name, "was let in")
		}
		if response == nil {
			t.Fatal(name, err)
		}
		if body, _ := io.ReadAll(response.Body); response.StatusCode != test.code || string(body) != test.body {
			t.Fatal(name, response.StatusCode, string(body))
		}
	}
	if served.Load() {
		t.Fatal("a refused client reached the handler")
	}
}

func TestSilentConnectionsAreClosed(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, _ := openTest(t, dir)
	server.requestTimeout = 50 * time.Millisecond
	server.Start()
	silent, err := net.Dial("tcp", address(t, server))
	if err != nil {
		t.Fatal(err)
	}
	afterTLS, err := tls.Dial("tcp", address(t, server), &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	for name, conn := range map[string]net.Conn{"before TLS": silent, "after TLS": afterTLS} {
		t.Cleanup(func() { conn.Close() })
		conn.SetReadDeadline(time.Now().Add(5 * time.Second))
		if _, err := io.Copy(io.Discard, conn); errors.Is(err, os.ErrDeadlineExceeded) {
			t.Error(name, "it stayed open")
		}
	}
}

// Both can happen between the first look at the secret and the end of the upgrade.
func TestAStreamIsCheckedAgainAfterTheUpgrade(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, _ := openTest(t, dir)
	server.Start()
	conn := connect(t, server)
	if err := server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	if server.attach(testDevice, testSecret, conn) {
		t.Error("let in while off")
	}
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	if err := server.RemoveDevice(testDevice); err != nil {
		t.Fatal(err)
	}
	if server.attach(testDevice, testSecret, conn) {
		t.Error("let in after it was removed")
	}
}

func servedKey(t *testing.T, server *Server) string {
	t.Helper()
	conn, err := tls.Dial("tcp", address(t, server), &tls.Config{InsecureSkipVerify: true})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	state := conn.ConnectionState()
	certificate := state.PeerCertificates[0]
	if state.Version != tls.VersionTLS13 || certificate.PublicKeyAlgorithm != x509.ECDSA {
		t.Fatal(state.Version, certificate.PublicKeyAlgorithm)
	}
	sum := sha256.Sum256(certificate.RawSubjectPublicKeyInfo)
	return base64.RawURLEncoding.EncodeToString(sum[:])
}

func TestOffByDefaultThenFollowsTheSavedSetting(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	server, _ := openTest(t, dir)
	server.Start()
	if got := server.Status(); got.Enabled || got.Listening || got.Key != "" || got.Devices == nil || got.Addresses == nil {
		t.Fatalf("%+v", got)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatal(entries, err)
	}

	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	key := server.Status().Key
	if got := servedKey(t, server); got != key {
		t.Fatal(got, key)
	}
	if _, err := tls.Dial("tcp", address(t, server), &tls.Config{InsecureSkipVerify: true, MaxVersion: tls.VersionTLS12}); err == nil {
		t.Fatal("TLS 1.2 was accepted")
	}
	for _, name := range []string{accessName, keyName} {
		if info, err := os.Stat(filepath.Join(dir, name)); err != nil || info.Mode().Perm() != 0600 {
			t.Fatal(name, info.Mode(), err)
		}
	}
	server.Close()

	server, _ = openTest(t, dir)
	server.Start()
	if got := server.Status(); !got.Listening || got.Key != key || servedKey(t, server) != key {
		t.Fatalf("%+v", got)
	}
	target := address(t, server)
	if err := server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	if conn, err := net.Dial("tcp", target); err == nil {
		conn.Close()
		t.Fatal("still listening")
	}
	if got := server.Status(); got.Enabled || got.Listening || got.Key != key {
		t.Fatalf("%+v", got)
	}
}

func TestTakenPortKeepsTheSetting(t *testing.T) {
	t.Parallel()
	other, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	dir := t.TempDir()
	server := Open(dir, other.Addr().String(), testServerPeer, func(net.Conn) {}, func() {})
	t.Cleanup(server.Close)
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	if got := server.Status(); !got.Enabled || got.Listening || got.Error != "port_in_use" {
		t.Fatalf("%+v", got)
	}
	if _, _, err := server.StartPairing(); err == nil || err.Error() != "port_in_use" {
		t.Fatal(err)
	}
	other.Close()
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	if got := server.Status(); !got.Listening || got.Error != "" {
		t.Fatalf("%+v", got)
	}
}

func TestADamagedAccessFileLetsNobodyInAndIsReplaced(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	damaged := `{"version":1,"enabled":true,"devices":[{"id":"short"}]}`
	if err := os.WriteFile(filepath.Join(dir, accessName), []byte(damaged), 0600); err != nil {
		t.Fatal(err)
	}
	server, _ := openTest(t, dir)
	server.Start()
	if got := server.Status(); got.Enabled || got.Listening || got.Devices == nil || len(got.Devices) != 0 {
		t.Fatalf("%+v", got)
	}
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	server.Close()

	server, _ = openTest(t, dir)
	server.Start()
	if got := server.Status(); !got.Listening {
		t.Fatalf("%+v", got)
	}
}

func TestBrokenKeyIsNotReplaced(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	path := filepath.Join(dir, keyName)
	if err := os.WriteFile(path, []byte("not a key"), 0600); err != nil {
		t.Fatal(err)
	}
	server, _ := openTest(t, dir)
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	if got := server.Status(); got.Listening || got.Error != "listen_failed" {
		t.Fatalf("%+v", got)
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "not a key" {
		t.Fatal(string(data), err)
	}
}

func TestConnectedAndLastSeen(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, changes := openTest(t, dir)
	var seconds atomic.Int64
	start := time.Date(2027, 1, 1, 12, 0, 0, 0, time.UTC)
	server.now = func() time.Time {
		return start.Add(time.Duration(seconds.Load())*time.Second + time.Millisecond)
	}
	server.Start()
	<-changes

	check := func(connected bool, lastSeen int, changed int) {
		t.Helper()
		for range changed {
			await(t, "a change", changes)
		}
		if len(changes) != 0 {
			t.Fatal("unexpected change")
		}
		device := server.Status().Devices[0]
		want := start.Add(time.Duration(lastSeen) * time.Second)
		if device.Connected != connected || device.LastSeenAt == nil || *device.LastSeenAt != want {
			t.Fatalf("connected %t, last seen %v, want %t, %v", device.Connected, device.LastSeenAt, connected, want)
		}
	}
	first := connect(t, server)
	check(true, 0, 1)
	seconds.Store(30)
	second := connect(t, server)
	check(true, 0, 0)
	seconds.Store(90)
	third := connect(t, server)
	check(true, 90, 1)
	seconds.Store(200)
	for _, conn := range []*Conn{first, second, third} {
		conn.Close()
	}
	check(false, 200, 1)
}
