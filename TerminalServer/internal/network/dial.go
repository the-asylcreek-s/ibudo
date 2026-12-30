package network

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/coder/websocket"
)

// Why a stream did not open. Anything else is ErrUnreachable. The texts are codes, as in pairing.go.
var (
	ErrNotPaired     = errors.New("not_paired")
	ErrWrongKey      = errors.New("identity_mismatch")
	ErrPublicAddress = errors.New("public_address")
	ErrRefused       = errors.New("network_refused")
	ErrSilent        = errors.New("network_silent")
	ErrNameNotFound  = errors.New("name_not_found")
	ErrNotIbudo      = errors.New("not_ibudo")
)

// DialTCP connects to host:port, but only at a private address.
func DialTCP(ctx context.Context, address string) (net.Conn, error) {
	return dialTCP(ctx, nil, address)
}

func dialTCP(ctx context.Context, resolver *net.Resolver, address string) (net.Conn, error) {
	var private atomic.Bool // the dialer tries IPv4 and IPv6 side by side
	dialer := net.Dialer{
		Resolver: resolver,
		// A quiet stream on a path that has gone ends after 30 s, not when TCP gives up.
		KeepAliveConfig: net.KeepAliveConfig{Enable: true, Idle: 15 * time.Second, Interval: 5 * time.Second, Count: 3},
		// This sees each address a name resolved to, just before connecting to it, so a name
		// cannot resolve to something else between a check and the connection.
		ControlContext: func(_ context.Context, _, target string, _ syscall.RawConn) error {
			resolved, err := netip.ParseAddrPort(target)
			if err != nil || !PrivateAddress(resolved.Addr()) {
				return ErrPublicAddress
			}
			private.Store(true)
			return nil
		},
	}
	conn, err := dialer.DialContext(ctx, "tcp", address)
	var lookup *net.DNSError
	switch {
	case err == nil:
		return conn, nil
	// The error is that of the first address, which says nothing about the others.
	case errors.Is(err, ErrPublicAddress) && !private.Load():
		return nil, ErrPublicAddress
	// A cancelled lookup fails like any other.
	case errors.Is(ctx.Err(), context.Canceled):
	case errors.Is(err, syscall.ECONNREFUSED):
		return nil, ErrRefused
	case errors.As(err, &lookup):
		return nil, ErrNameNotFound
	}
	return nil, ErrUnreachable
}

// Dial opens one signed-in stream to the server at address, a host:port. key is that server's,
// as in Status, id is this Mac's installation ID and secret is what pairing gave it.
func Dial(ctx context.Context, address, key, id, secret string) (*Conn, error) {
	// Dialled here, as the transport's own dial goes on past the limit of ctx, and its error
	// is then lost.
	socket, err := DialTCP(ctx, address)
	if err != nil {
		return nil, err
	}
	transport := &http.Transport{
		DialContext: func(context.Context, string, string) (net.Conn, error) { return socket, nil },
		TLSClientConfig: &tls.Config{
			InsecureSkipVerify: true,
			MinVersion:         tls.VersionTLS13,
			// Runs before the request, and so the secret, is sent.
			VerifyConnection: func(state tls.ConnectionState) error {
				if keyFingerprint(state.PeerCertificates[0].RawSubjectPublicKeyInfo) != key {
					return ErrWrongKey
				}
				return nil
			},
		},
	}
	// The host in the URL is not used, as DialContext gives the socket.
	ws, response, err := websocket.Dial(ctx, "wss://ibudo/v1/stream", &websocket.DialOptions{
		HTTPClient: &http.Client{
			Transport:     transport,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		HTTPHeader:      http.Header{"Authorization": {"Bearer " + id + "." + secret}},
		CompressionMode: compression,
	})
	if err == nil {
		return newConn(ws, socket), nil
	}
	// The transport goes on with a handshake that nobody waits for any more. This ends it.
	socket.Close()
	switch {
	case errors.Is(err, ErrWrongKey):
		return nil, ErrWrongKey
	case response == nil:
		return nil, unanswered(ctx, err)
	case response.StatusCode == http.StatusUnauthorized:
		return nil, ErrNotPaired
	case response.StatusCode == http.StatusServiceUnavailable:
		return nil, ErrRefused
	}
	return nil, ErrUnreachable
}

// unanswered is why an open connection gave no answer.
func unanswered(ctx context.Context, err error) error {
	var notTLS tls.RecordHeaderError
	switch {
	// The HTTP client has its own error for a server that speaks plain HTTP.
	case errors.Is(err, http.ErrSchemeMismatch), errors.As(err, &notTLS):
		return ErrNotIbudo
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		return ErrSilent
	}
	// Our own server also resets and closes connections, while it stops.
	return ErrUnreachable
}
