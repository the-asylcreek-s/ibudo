package network

import (
	"net"
	"net/http"
	"net/netip"
	"sync"
)

// unsignedLimit is how many connections may be open without being signed in. A busy paired
// Mac opens about 32 streams at once, so the next one waits instead of being refused.
const unsignedLimit = 32

// Meshes such as NetBird and Tailscale use this range. netip does not count it as private.
var sharedRange = netip.MustParsePrefix("100.64.0.0/10")

// PrivateAddress reports whether address is on this machine, a home network or a mesh.
func PrivateAddress(address netip.Addr) bool {
	// A zoned address matches no prefix.
	address = address.Unmap().WithZone("")
	return address.IsPrivate() || address.IsLoopback() || sharedRange.Contains(address) ||
		address.Is6() && address.IsLinkLocalUnicast()
}

// listener hands out private peers only, and only while there is a free place.
type listener struct {
	net.Listener
	places chan struct{}
	closed chan struct{}
	once   sync.Once
}

func limit(inner net.Listener) *listener {
	return &listener{Listener: inner, places: make(chan struct{}, unsignedLimit), closed: make(chan struct{})}
}

func (l *listener) Accept() (net.Conn, error) {
	select {
	case l.places <- struct{}{}:
	case <-l.closed:
		return nil, net.ErrClosed
	}
	for {
		conn, err := l.Listener.Accept()
		if err != nil {
			<-l.places
			return nil, err
		}
		if peer, ok := conn.RemoteAddr().(*net.TCPAddr); ok && PrivateAddress(peer.AddrPort().Addr()) {
			return conn, nil
		}
		conn.Close()
	}
}

func (l *listener) Close() error {
	l.once.Do(func() { close(l.closed) })
	return l.Listener.Close()
}

// connState frees a connection's place once it is signed in (hijacked) or gone.
func (l *listener) connState(_ net.Conn, state http.ConnState) {
	if state == http.StateHijacked || state == http.StateClosed {
		<-l.places
	}
}
