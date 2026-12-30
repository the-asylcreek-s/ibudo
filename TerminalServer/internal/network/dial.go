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
	switch {
	case err == nil:
		return conn, nil
	// The error is that of the first address, which says nothing about the others.
	case errors.Is(err, ErrPublicAddress) && !private.Load():
		return nil, ErrPublicAddress
	}
	return nil, ErrUnreachable
}

// Dial opens one signed-in stream to the server at address, a host:port. key is that server's,
// as in Status, id is this Mac's installation ID and secret is what pairing gave it.
func Dial(ctx context.Context, address, key, id, secret string) (*Conn, error) {
	var socket net.Conn
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			conn, err := DialTCP(ctx, address)
			socket = conn
			return conn, err
		},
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
	// The transport goes on with a handshake that nobody waits for any more. This ends it.
	defer transport.CloseIdleConnections()
	// The host in the URL is not used, as DialContext goes to address.
	ws, response, err := websocket.Dial(ctx, "wss://ibudo/v1/stream", &websocket.DialOptions{
		HTTPClient: &http.Client{
			Transport:     transport,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		HTTPHeader: http.Header{"Authorization": {"Bearer " + id + "." + secret}},
	})
	switch {
	case err == nil:
		return newConn(ws, socket), nil
	case response != nil && response.StatusCode == http.StatusUnauthorized:
		return nil, ErrNotPaired
	case errors.Is(err, ErrWrongKey):
		return nil, ErrWrongKey
	case errors.Is(err, ErrPublicAddress):
		return nil, ErrPublicAddress
	}
	return nil, ErrUnreachable
}
