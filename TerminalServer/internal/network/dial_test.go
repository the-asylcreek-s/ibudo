package network

import (
	"context"
	"encoding/base64"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/dns/dnsmessage"
)

func TestDialOpensASignedInStream(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, _ := openTest(t, dir)
	server.Start()
	conn, err := Dial(t.Context(), address(t, server), server.Status().Key, testDevice, testSecret)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(conn.Abort)
	expect(t, conn, "hello")
	if !conn.Idle() {
		t.Fatal("a quiet stream is not idle")
	}
	if err := server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(5 * time.Second); conn.Idle(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("a cut stream stayed idle")
		}
	}
}

func TestSmallUpdatesCrossTheNetworkCompressed(t *testing.T) {
	t.Parallel()
	const line, lines = "\x1b[32mCompiling\x1b[0m Sources/IbudoCore/WorkspaceTabLayout.swift with -O for arm64-apple-macosx15\r\n", 2000
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server := Open(dir, "127.0.0.1:0", testServerPeer, func(conn net.Conn) {
		for range lines {
			io.WriteString(conn, line+line)
		}
		conn.Close()
	}, func() {})
	t.Cleanup(server.Close)
	server.Start()
	between, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer between.Close()
	crossed := make(chan int64, 1)
	go func() {
		client, err := between.Accept()
		if err != nil {
			return
		}
		defer client.Close()
		backend, err := net.Dial("tcp", address(t, server))
		if err != nil {
			return
		}
		defer backend.Close()
		go io.Copy(backend, client)
		n, _ := io.Copy(client, backend)
		crossed <- n
	}()
	conn, err := Dial(t.Context(), between.Addr().String(), server.Status().Key, testDevice, testSecret)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(conn.Abort)
	got := await(t, "the output", readAll(conn))
	if got.err != nil || string(got.data) != strings.Repeat(line, 2*lines) {
		t.Fatalf("read %d bytes, %v", len(got.data), got.err)
	}
	conn.Close()
	if n := await(t, "the stream to end", crossed); n > int64(len(got.data))/3 {
		t.Fatalf("%d bytes crossed the network for %d bytes of output", n, len(got.data))
	}
}

func TestDialRefusedByARemovedDevice(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, _ := openTest(t, dir)
	server.Start()
	conn, err := Dial(t.Context(), address(t, server), server.Status().Key, testDevice, "old secret")
	if conn != nil || !errors.Is(err, ErrNotPaired) {
		t.Fatal(conn, err)
	}
}

func TestDialSendsNothingToAnotherKey(t *testing.T) {
	t.Parallel()
	var requests atomic.Int32
	other := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { requests.Add(1) }))
	key := base64.RawURLEncoding.EncodeToString(make([]byte, 32))
	conn, err := Dial(t.Context(), other.Listener.Addr().String(), key, testDevice, testSecret)
	// Close waits for every request.
	other.Close()
	if conn != nil || !errors.Is(err, ErrWrongKey) || requests.Load() != 0 {
		t.Fatalf("conn %v, error %v, requests %d", conn, err, requests.Load())
	}
}

func TestDialToAServerThatIsTurningOff(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	writeAccess(t, dir, true)
	server, _ := openTest(t, dir)
	server.Start()
	refusal := func() int {
		// The listener is gone by now, so this stands for a request that had already come in.
		request := httptest.NewRequest(http.MethodGet, "/v1/stream", nil)
		request.Header = bearer(testDevice + "." + testSecret)
		response := httptest.NewRecorder()
		server.stream(response, request)
		return response.Code
	}
	if err := server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	if got := refusal(); got != http.StatusServiceUnavailable {
		t.Fatal("turned off:", got)
	}
	if err := server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	server.Close()
	if got := refusal(); got != http.StatusServiceUnavailable {
		t.Fatal("closed:", got)
	}
}

func TestDialGivesUpOnASilentServer(t *testing.T) {
	t.Parallel()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	closed := make(chan error, 1)
	go func() {
		conn, err := listener.Accept()
		cancel()
		if err == nil {
			defer conn.Close()
			_, err = io.Copy(io.Discard, conn)
		}
		closed <- err
	}()
	if _, err := Dial(ctx, listener.Addr().String(), "key", testDevice, testSecret); !errors.Is(err, ErrUnreachable) {
		t.Fatal(err)
	}
	// The socket goes too, not only the wait for it.
	if err := await(t, "the abandoned connection to close", closed); err != nil {
		t.Fatal(err)
	}
}

// resolverFor answers every name with these addresses, without the network.
func resolverFor(addresses ...string) *net.Resolver {
	return &net.Resolver{PreferGo: true, Dial: func(context.Context, string, string) (net.Conn, error) {
		client, server := net.Pipe()
		go func() {
			defer server.Close()
			// A pipe is a stream, so each message has its length in front.
			length := make([]byte, 2)
			if _, err := io.ReadFull(server, length); err != nil {
				return
			}
			data := make([]byte, int(length[0])<<8|int(length[1]))
			if _, err := io.ReadFull(server, data); err != nil {
				return
			}
			var query dnsmessage.Message
			if query.Unpack(data) != nil || len(query.Questions) != 1 {
				return
			}
			question := query.Questions[0]
			reply := dnsmessage.Message{
				Header:    dnsmessage.Header{ID: query.ID, Response: true},
				Questions: query.Questions,
			}
			for _, address := range addresses {
				if ip := netip.MustParseAddr(address); ip.Is4() && question.Type == dnsmessage.TypeA {
					reply.Answers = append(reply.Answers, dnsmessage.Resource{
						Header: dnsmessage.ResourceHeader{Name: question.Name, Class: question.Class},
						Body:   &dnsmessage.AResource{A: ip.As4()},
					})
				}
			}
			packed, err := reply.AppendPack(make([]byte, 2))
			if err != nil {
				return
			}
			packed[0], packed[1] = byte((len(packed)-2)>>8), byte(len(packed)-2)
			server.Write(packed)
		}()
		return client, nil
	}}
}

func TestDialRefusesANameThatResolvesToAPublicAddress(t *testing.T) {
	t.Parallel()
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	conn, err := dialTCP(ctx, resolverFor("203.0.113.7", "198.51.100.9"), "mac.example.:2704")
	if conn != nil || !errors.Is(err, ErrPublicAddress) {
		t.Fatal(conn, err)
	}

	// A port that nothing listens on.
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_, port, _ := net.SplitHostPort(listener.Addr().String())
	listener.Close()
	// With a private address among them, that one's refusal counts, as it is tried first.
	conn, err = dialTCP(ctx, resolverFor("203.0.113.7", "127.0.0.1"), "mac.example.:"+port)
	if conn != nil || !errors.Is(err, ErrRefused) {
		t.Fatal(conn, err)
	}
}

func TestDialAndPairSayWhyNothingAnswered(t *testing.T) {
	t.Parallel()
	listen := func() net.Listener {
		listener, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { listener.Close() })
		return listener
	}
	tcp := func(handle func(net.Conn)) string {
		listener := listen()
		go func() {
			for {
				conn, err := listener.Accept()
				if err != nil {
					return
				}
				go func() {
					defer conn.Close()
					handle(conn)
				}()
			}
		}()
		return listener.Addr().String()
	}
	web := func(server *httptest.Server) (string, string) {
		t.Cleanup(server.Close)
		var key string
		if certificate := server.Certificate(); certificate != nil {
			key = keyFingerprint(certificate.RawSubjectPublicKeyInfo)
		}
		return server.Listener.Addr().String(), key
	}
	closed := listen()
	closed.Close()
	// Nothing accepts from it, so TCP connects and then nothing comes.
	mute := listen().Addr().String()
	otherProtocol := tcp(func(conn net.Conn) {
		io.WriteString(conn, "SSH-2.0-OpenSSH_10.0\r\n")
		io.Copy(io.Discard, conn)
	})
	hangsUp := tcp(func(conn net.Conn) { conn.Read(make([]byte, 1)) })
	noAnswer, noAnswerKey := web(httptest.NewTLSServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		// The server notices that the client left only after the body.
		io.Copy(io.Discard, r.Body)
		<-r.Context().Done()
	})))
	plain, _ := web(httptest.NewServer(http.NotFoundHandler()))
	otherSite, _ := web(httptest.NewTLSServer(http.NotFoundHandler()))
	off, offKey := web(httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		refuse(w, http.StatusServiceUnavailable, ErrOff.Error())
	})))
	for _, test := range []struct {
		name, address, key string
		dial, pair         error
	}{
		{"nothing listens", closed.Addr().String(), "", ErrRefused, ErrRefused},
		{"no TLS", mute, "", ErrSilent, ErrSilent},
		{"no HTTP answer", noAnswer, noAnswerKey, ErrSilent, ErrSilent},
		{"another protocol", otherProtocol, "", ErrNotIbudo, ErrNotIbudo},
		{"plain HTTP", plain, "", ErrNotIbudo, ErrNotIbudo},
		{"another website", otherSite, "", ErrWrongKey, ErrNotIbudo},
		{"turning off", off, offKey, ErrRefused, ErrNotIbudo},
		{"hangs up", hangsUp, "", ErrUnreachable, ErrUnreachable},
	} {
		limit := 10 * time.Second
		if test.dial == ErrSilent {
			limit = 500 * time.Millisecond
		}
		ctx, cancel := context.WithTimeout(t.Context(), limit)
		if _, err := Dial(ctx, test.address, test.key, testDevice, testSecret); !errors.Is(err, test.dial) {
			t.Errorf("%s: Dial gave %v, want %v", test.name, err, test.dial)
		}
		cancel()
		ctx, cancel = context.WithTimeout(t.Context(), limit)
		conn, err := DialTCP(ctx, test.address)
		if err == nil {
			_, err = Pair(ctx, conn, "K7QF-3MXD-9HTR", testBook)
		}
		if !errors.Is(err, test.pair) {
			t.Errorf("%s: pairing gave %v, want %v", test.name, err, test.pair)
		}
		cancel()
	}
}

func TestDialOfANameThatDoesNotResolve(t *testing.T) {
	t.Parallel()
	// Never answers, as for a .local name whose Mac is away.
	silent := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, _, _ string) (net.Conn, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}}
	cancelled, cancel := context.WithCancel(t.Context())
	cancel()
	short, stop := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer stop()
	for name, test := range map[string]struct {
		ctx      context.Context
		resolver *net.Resolver
		want     error
	}{
		"no such name": {t.Context(), resolverFor(), ErrNameNotFound},
		"no answer":    {short, silent, ErrNameNotFound},
		"cancelled":    {cancelled, silent, ErrUnreachable},
	} {
		if _, err := dialTCP(test.ctx, test.resolver, "mac.example.:2704"); !errors.Is(err, test.want) {
			t.Errorf("%s: %v, want %v", name, err, test.want)
		}
	}
}
