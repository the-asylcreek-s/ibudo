package remoteservers

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

// directDialLimit bounds the first connection to a saved address. Later ones have the limit
// of a health check.
const directDialLimit = 2500 * time.Millisecond

// vpnLimit bounds a dial or a health check over a VPN, which can go through a slow relay.
const vpnLimit = 10 * time.Second

// linkConn is a network stream that the end of its link cuts at once: a polite close of a
// silent server holds a pending read for seconds.
type linkConn struct {
	*network.Conn
	release func() bool // ends the wait for the end of the link
	cut     bool        // Close cuts too, for a health check that has run out of time
}

func (c linkConn) Close() error {
	c.release()
	if c.cut {
		c.Abort()
		return nil
	}
	return c.Conn.Close()
}

// dialDirect reaches the other Mac's server at one address. The link is checked but not yet
// served, so that one that loses a race costs no socket and no ready channels.
func (r *Registry) dialDirect(ctx context.Context, id, secret, key string, port uint16, host string, first time.Duration) (*Link, Failure) {
	ended, end := context.WithCancel(context.Background())
	target, limit := net.JoinHostPort(host, strconv.Itoa(int(port))), first
	dial := func(ctx context.Context) (linkConn, error) {
		ctx, cancel := context.WithTimeout(ctx, limit)
		defer cancel()
		conn, err := network.Dial(ctx, target, key, id, secret)
		if err != nil {
			return linkConn{}, err
		}
		return linkConn{Conn: conn, release: context.AfterFunc(ended, conn.Abort)}, nil
	}
	var reached *net.TCPAddr
	var dialErr error // of the last dial of a health check
	var watch linkConn
	watching := make(chan error, 1)
	watchCtx, stopWatching := context.WithCancel(ctx) // that of the check ends with it
	defer stopWatching()
	check := func(ctx context.Context) (channelConn, error) {
		conn, err := dial(ctx)
		dialErr = err
		if err != nil {
			return nil, err
		}
		if reached == nil {
			// Later dials go to the address that answered, so that ready channels do not
			// resolve a name each time. Nothing else dials yet.
			reached = conn.RemoteAddr().(*net.TCPAddr)
			target, limit = reached.String(), max(first, remoteProbeDeadline)
			// The sentinel is opened beside the rest of the check, which mostly takes longer.
			go func() {
				var err error
				watch, err = dial(watchCtx)
				watching <- err
			}()
		}
		conn.cut = true
		return conn, nil
	}
	info, code := probeRemoteServer(ctx, max(first, remoteProbeDeadline), check)
	if code != "" {
		end()
		phase := "checkVersion"
		if reached == nil {
			phase = "connect"
		}
		switch {
		case dialErr != nil:
			code = dialErr.Error() // network's errors are named by their codes
		case code != remoteViewerVersionLower && code != remoteServerVersionLower:
			code = "network_unreachable"
		}
		return nil, Failure{code, phase}
	}
	if err := <-watching; err != nil {
		end()
		return nil, Failure{err.Error(), "checkVersion"}
	}

	// No process ends when a network link is lost. A stream that cannot be opened is a sign, and
	// so is input that gets no answer.
	rt := &route{end: end, suspect: make(chan struct{}, 1), quiet: r.timing.quiet, sentinel: newSentinel(watch)}
	var down atomic.Bool
	rt.dial = func(ctx context.Context) (channelConn, error) {
		conn, err := dial(ctx)
		if err != nil {
			// Only the first failure, as ready channels try again every second.
			if !down.Swap(true) {
				rt.doubt()
			}
			return nil, err
		}
		down.Store(false)
		return conn, nil
	}
	link := &Link{
		Info: info, Route: reachedKind(info.Network, reached.AddrPort().Addr()), Suspect: rt.suspect, rt: rt, Close: end,
		host: host, reached: reached.AddrPort().Addr().Unmap().String(),
		probe: func(ctx context.Context) (Probe, string) {
			// New connections can work while every open one has died, in a sleep or with a
			// changed address. The sentinel answers for the open ones.
			answered := make(chan string, 1)
			go func() {
				// Its answer still counts in a race, after the check has failed.
				ctx, cancel := context.WithTimeout(rt.ctx, limit)
				defer cancel()
				answered <- rt.ping(ctx)
			}()
			return probeLink(ctx, limit, check, func() string {
				if errors.Is(dialErr, network.ErrNotPaired) {
					return "not_paired"
				}
				return ""
			}, &rt.typing.received, info, func() string {
				select {
				case code := <-answered:
					return code
				case <-ctx.Done():
					return remoteProbeTimedOut
				}
			})
		},
	}
	limit = remoteProbeDeadline
	if r.tunnelled(link.reached) {
		link.Route = "vpn"
	}
	if link.Route == "vpn" {
		limit = vpnLimit
	}
	rt.slow = r.timing.slow(link.Route)
	return link, Failure{}
}

// reachedKind is what the other Mac says of the address it answered at: only it can tell that a
// private address belongs to a VPN.
func reachedKind(reported *hostapi.NetworkInfo, ip netip.Addr) string {
	if reported != nil {
		for _, a := range learnable(reported.Addresses) {
			if a.Address == ip.Unmap().String() {
				return a.Kind
			}
		}
	}
	return network.AddressKind(ip)
}

// serve puts a network link behind a socket of its own.
func (l *Link) serve() Failure {
	fail := func() Failure {
		l.Close()
		return Failure{"network_unreachable", "connect"}
	}
	directory, err := os.MkdirTemp("/tmp", "ibudo-forward-")
	if err != nil {
		return fail()
	}
	socket := filepath.Join(directory, "s")
	f, err := startFront(socket, l.rt)
	if err != nil {
		_ = os.RemoveAll(directory)
		return fail()
	}
	l.SocketPath, l.front, l.Close = socket, f, func() {
		f.stop()
		_ = os.RemoveAll(directory)
	}
	return Failure{}
}
