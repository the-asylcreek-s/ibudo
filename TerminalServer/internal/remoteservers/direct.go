package remoteservers

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"sync/atomic"
	"time"

	"ibudo-terminal-server/internal/network"
)

// directDialLimit bounds the first connection to a saved address. Later ones have the limit
// of a health check.
const directDialLimit = 2500 * time.Millisecond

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

// connectDirect reaches the other Mac's server over the network.
func connectDirect(ctx context.Context, id, secret string, saved SavedNetwork) (*Link, Failure) {
	if secret == "" {
		return nil, Failure{"not_paired", "connect"}
	}
	ended, end := context.WithCancel(context.Background())
	target, limit := net.JoinHostPort(saved.Addresses[0].Address, strconv.Itoa(int(saved.Port))), directDialLimit
	dial := func(ctx context.Context) (linkConn, error) {
		ctx, cancel := context.WithTimeout(ctx, limit)
		defer cancel()
		conn, err := network.Dial(ctx, target, saved.Key, id, secret)
		if err != nil {
			return linkConn{}, err
		}
		return linkConn{Conn: conn, release: context.AfterFunc(ended, conn.Abort)}, nil
	}
	var reached *net.TCPAddr
	var dialErr error // of the last dial of a health check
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
			target, limit = reached.String(), remoteProbeDeadline
		}
		conn.cut = true
		return conn, nil
	}
	info, code := probeRemoteServer(ctx, check)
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

	directory, err := os.MkdirTemp("/tmp", "ibudo-forward-")
	if err != nil {
		end()
		return nil, Failure{"network_unreachable", "connect"}
	}
	socket := filepath.Join(directory, "s")
	// No process ends when a network link is lost. A stream that cannot be opened is the sign.
	suspect := make(chan struct{}, 1)
	var down atomic.Bool
	f, err := startFront(socket, func(ctx context.Context) (channelConn, error) {
		conn, err := dial(ctx)
		if err != nil {
			// Only the first failure, as ready channels try again every second.
			if !down.Swap(true) {
				select {
				case suspect <- struct{}{}:
				default:
				}
			}
			return nil, err
		}
		down.Store(false)
		return conn, nil
	})
	if err != nil {
		end()
		_ = os.RemoveAll(directory)
		return nil, Failure{"network_unreachable", "connect"}
	}
	return &Link{
		Info: info, SocketPath: socket, Route: network.AddressKind(reached.AddrPort().Addr()), Suspect: suspect,
		probe: func(ctx context.Context) (Probe, string) {
			return probeLink(ctx, check, func() string {
				if errors.Is(dialErr, network.ErrNotPaired) {
					return "not_paired"
				}
				return ""
			}, &f.typing.received, info)
		},
		Close: func() {
			// Cut first, as stopping the front closes its streams politely.
			end()
			f.stop()
			_ = os.RemoveAll(directory)
		},
	}, Failure{}
}
