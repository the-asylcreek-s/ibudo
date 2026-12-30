package network

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

var (
	testServerPeer = Peer{ID: "ffffffffffffffffffffffffffffffff", Name: "mini.local", DeviceKind: "desktop"}
	testBook       = Peer{ID: testDevice, Name: "book", DeviceKind: "laptop"}
)

// pairingServer is a listening server with no paired devices. Its changes start empty.
func pairingServer(t *testing.T, dir string) (*Server, <-chan struct{}) {
	t.Helper()
	server, changes := openTest(t, dir)
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	<-changes
	return server, changes
}

func startPairing(t *testing.T, server *Server) string {
	t.Helper()
	code, _, err := server.StartPairing()
	if err != nil {
		t.Fatal(err)
	}
	if parsed, ok := parseCode(code); !ok || parsed != code {
		t.Fatal("not a code as it is signed with")
	}
	return code
}

func pairAt(t *testing.T, target, code string, self Peer) (Paired, error) {
	t.Helper()
	conn, err := net.Dial("tcp", target)
	if err != nil {
		t.Error(err)
		return Paired{}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	return Pair(ctx, conn, code, self)
}

func expectPair(t *testing.T, server *Server, code string, self Peer, want error) Paired {
	t.Helper()
	paired, err := pairAt(t, address(t, server), code, self)
	if !errors.Is(err, want) || want != nil && paired != (Paired{}) {
		t.Fatalf("pairing gave %v, want %v", err, want)
	}
	return paired
}

func wrongCode(code string) string {
	if code[0] == '2' {
		return "3" + code[1:]
	}
	return "2" + code[1:]
}

func openStream(t *testing.T, server *Server, secret string) (*Conn, *http.Response, error) {
	t.Helper()
	conn, response, err := dialTest("https://"+address(t, server)+"/v1/stream", bearer(testBook.ID+"."+secret))
	if err == nil {
		t.Cleanup(conn.Abort)
		expect(t, conn, "hello")
	}
	return conn, response, err
}

func TestPairOnceThenAgain(t *testing.T) {
	t.Parallel()
	server, changes := pairingServer(t, t.TempDir())
	code := startPairing(t, server)
	await(t, "a started pairing", changes)
	typed := strings.ToLower(code[:4] + "-" + code[4:8] + " " + code[8:])
	first := expectPair(t, server, typed, testBook, nil)
	await(t, "a used code", changes)
	got := server.Status()
	if first.InstallationID != testServerPeer.ID || first.Key != got.Key || got.Pairing != nil {
		t.Fatal(first.InstallationID, first.Key == got.Key, got.Pairing)
	}
	expectPair(t, server, code, testBook, ErrCodeExpired)

	open, _, err := openStream(t, server, first.Secret)
	if err != nil {
		t.Fatal(err)
	}
	renamed := testBook
	renamed.Name = "  book two "
	second := expectPair(t, server, startPairing(t, server), renamed, nil)
	open.SetReadDeadline(time.Now().Add(15 * time.Second))
	if _, err := open.Read(make([]byte, 1)); err == nil || errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal("the replaced stream stayed open:", err)
	}
	if _, response, err := openStream(t, server, first.Secret); err == nil || response == nil || response.StatusCode != http.StatusUnauthorized {
		t.Fatal("the old secret still works:", err)
	}
	if _, _, err := openStream(t, server, second.Secret); err != nil {
		t.Fatal(err)
	}
	if devices := server.Status().Devices; len(devices) != 1 || devices[0].Name != "book two" {
		t.Fatal(devices)
	}
}

func TestTwoDevicesCannotShareACode(t *testing.T) {
	t.Parallel()
	server, _ := pairingServer(t, t.TempDir())
	code, target := startPairing(t, server), address(t, server)
	other := testBook
	other.ID = strings.Repeat("a", 32)
	results := make(chan error, 2)
	for _, self := range []Peer{testBook, other} {
		go func() {
			_, err := pairAt(t, target, code, self)
			results <- err
		}()
	}
	first, second := await(t, "a result", results), await(t, "a result", results)
	if first != nil {
		first, second = second, first
	}
	if first != nil || !errors.Is(second, ErrCodeExpired) || len(server.Status().Devices) != 1 {
		t.Fatal(first, second)
	}
}

func TestFifthWrongTryCancelsTheCode(t *testing.T) {
	t.Parallel()
	server, changes := pairingServer(t, t.TempDir())
	code := startPairing(t, server)
	await(t, "a started pairing", changes)
	for range pairingTries - 1 {
		expectPair(t, server, wrongCode(code), testBook, ErrWrongCode)
	}
	// Neither of these is a try.
	expectPair(t, server, code[1:], testBook, ErrWrongCode)
	expectPair(t, server, code, Peer{ID: "short", Name: "book"}, ErrInvalidRequest)
	if len(changes) != 0 || server.Status().Pairing == nil {
		t.Fatal("the code ended early")
	}
	expectPair(t, server, wrongCode(code), testBook, ErrWrongCode)
	await(t, "a cancelled pairing", changes)
	expectPair(t, server, code, testBook, ErrCodeExpired)
}

func TestCodeStaysUsableAfterRefusalsThatAreNotGuesses(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	server, _ := pairingServer(t, dir)
	code := startPairing(t, server)
	expectPair(t, server, code, testServerPeer, ErrDuplicateServer)
	// The device cannot be saved.
	if err := os.Chmod(dir, 0500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0700) })
	expectPair(t, server, code, testBook, ErrUnavailable)
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	expectPair(t, server, code, testBook, nil)
}

func TestCodeExpiresByTheWallClock(t *testing.T) {
	t.Parallel()
	server, changes := openTest(t, t.TempDir())
	var passed atomic.Int64
	start := time.Now()
	server.now = func() time.Time { return start.Add(time.Duration(passed.Load())) }
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	code, expiresAt, err := server.StartPairing()
	// Not Equal: a monotonic reading left in expiresAt would stand still while the Mac sleeps.
	if err != nil || expiresAt != start.UTC().Truncate(time.Second).Add(5*time.Minute) {
		t.Fatal(expiresAt, err)
	}
	passed.Store(int64(5*time.Minute - time.Second))
	expectPair(t, server, code, testBook, nil)

	code = startPairing(t, server)
	// The timer has five minutes left, as after a sleep.
	passed.Add(int64(5 * time.Minute))
	if server.Status().Pairing != nil {
		t.Fatal("an expired code is shown")
	}
	for len(changes) > 0 {
		<-changes
	}
	expectPair(t, server, code, testBook, ErrCodeExpired)
	await(t, "an expired pairing", changes)
}

func TestTimerEndsOnlyItsOwnCode(t *testing.T) {
	t.Parallel()
	server, changes := pairingServer(t, t.TempDir())
	current := func() *pairing {
		server.mu.Lock()
		defer server.mu.Unlock()
		return server.pairing
	}
	startPairing(t, server)
	replaced := current()
	code := startPairing(t, server)
	<-changes
	<-changes
	server.expire(replaced)
	if len(changes) != 0 {
		t.Fatal("a late timer ended the new code")
	}
	expectPair(t, server, code, testBook, nil)

	startPairing(t, server)
	for len(changes) > 0 {
		<-changes
	}
	server.expire(current())
	await(t, "an expired pairing", changes)
	if server.Status().Pairing != nil {
		t.Fatal("still there")
	}
}

func TestCancelledCode(t *testing.T) {
	t.Parallel()
	server, changes := pairingServer(t, t.TempDir())
	code := startPairing(t, server)
	if err := server.CancelPairing(); err != nil {
		t.Fatal(err)
	}
	if len(changes) != 2 {
		t.Fatal("changes:", len(changes))
	}
	expectPair(t, server, code, testBook, ErrCodeExpired)

	code = startPairing(t, server)
	if err := server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	if _, _, err := server.StartPairing(); !errors.Is(err, ErrOff) {
		t.Fatal(err)
	}
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	expectPair(t, server, code, testBook, ErrCodeExpired)
}

// ownKeyListener is TLS with a key of its own, as someone in the middle would have.
func ownKeyListener(t *testing.T) net.Listener {
	t.Helper()
	other, err := loadIdentity(filepath.Join(t.TempDir(), keyName), true)
	if err != nil {
		t.Fatal(err)
	}
	listener, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{other.certificate}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	return listener
}

func TestSomeoneInTheMiddle(t *testing.T) {
	t.Parallel()
	server, _ := pairingServer(t, t.TempDir())
	code, target := startPairing(t, server), address(t, server)
	middle := ownKeyListener(t)
	go func() {
		victim, err := middle.Accept()
		if err != nil {
			return
		}
		defer victim.Close()
		real, err := tls.Dial("tcp", target, &tls.Config{InsecureSkipVerify: true})
		if err != nil {
			t.Error(err)
			return
		}
		defer real.Close()
		go io.Copy(real, victim)
		io.Copy(victim, real)
	}()
	if paired, err := pairAt(t, middle.Addr().String(), code, testBook); !errors.Is(err, ErrWrongCode) || paired != (Paired{}) {
		t.Fatal(err)
	}
	if len(server.Status().Devices) != 0 {
		t.Fatal("a device was saved")
	}
}

func TestServerThatDoesNotKnowTheCode(t *testing.T) {
	t.Parallel()
	for name, answer := range map[string]func(pairRequest) pairReply{
		"makes up a proof": func(pairRequest) pairReply {
			return pairReply{testServerPeer.ID, "mini", "made up", make([]byte, 32)}
		},
		"returns the client's proof": func(request pairRequest) pairReply {
			return pairReply{InstallationID: request.ID, Proof: request.Proof}
		},
	} {
		fake := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			var request pairRequest
			json.NewDecoder(r.Body).Decode(&request)
			json.NewEncoder(w).Encode(answer(request))
		}))
		t.Cleanup(fake.Close)
		paired, err := pairAt(t, fake.Listener.Addr().String(), "K7QF-3MXD-9HTR", testBook)
		if !errors.Is(err, ErrWrongCode) || paired != (Paired{}) {
			t.Error(name, err)
		}
	}
}

// A secret that is too long could make the file with every Mac's secret unreadable.
func TestPairRefusesASecretOfAnotherForm(t *testing.T) {
	t.Parallel()
	const code = "K7QF3MXD9HTR"
	for secret, want := range map[string]error{
		strings.Repeat("A", 43):    nil,
		strings.Repeat("<", 43):    ErrUnreachable,
		strings.Repeat("A", 50000): ErrUnreachable,
	} {
		fake := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			exported, _ := r.TLS.ExportKeyingMaterial(exporterLabel, nil, sha256.Size)
			json.NewEncoder(w).Encode(pairReply{testServerPeer.ID, "mini", secret, proof(code, "server", exported, testServerPeer.ID, secret)})
		}))
		t.Cleanup(fake.Close)
		if _, err := pairAt(t, fake.Listener.Addr().String(), code, testBook); !errors.Is(err, want) {
			t.Errorf("a secret of %d bytes gave %v, want %v", len(secret), err, want)
		}
	}
}

func TestServerThatKeepsPairingWaiting(t *testing.T) {
	t.Parallel()
	identity, err := loadIdentity(filepath.Join(t.TempDir(), "key"), true)
	if err != nil {
		t.Fatal(err)
	}
	synctest.Test(t, func(t *testing.T) {
		client, rogue := net.Pipe()
		go io.Copy(io.Discard, tls.Server(rogue, &tls.Config{Certificates: []tls.Certificate{identity.certificate}}))
		start := time.Now()
		if _, err := Pair(t.Context(), client, "K7QF-3MXD-9HTR", testBook); !errors.Is(err, ErrSilent) || time.Since(start) != pairLimit {
			t.Fatal(err, time.Since(start))
		}
	})
}
