// Package portscan lists the TCP ports this machine listens on. The terminal server and the SSH
// remote helper share it.
package portscan

import (
	"cmp"
	"context"
	"errors"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"
)

const (
	scanTimeout  = 5 * time.Second
	maxListeners = 256
	maxAddresses = 16
)

type Result struct {
	Listeners []Listener `json:"listeners"`
}

// Listener is one port held by one process. PID and Command are empty when the process is unknown.
type Listener struct {
	Port      int       `json:"port"`
	PID       int       `json:"pid,omitempty"`
	Command   string    `json:"command,omitempty"`
	Addresses []Address `json:"addresses"`
}

// Address has no brackets. "*" is the wildcard lsof prints.
type Address struct {
	Address string `json:"address"`
	IPv6    bool   `json:"ipv6,omitempty"`
}

var errTooLarge = errors.New("port scan output exceeded its limit")

// Code is the protocol error code for a Scan error.
func Code(err error) string {
	switch {
	case errors.Is(err, context.Canceled):
		return "cancelled"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	case errors.Is(err, errTooLarge):
		return "too_large"
	}
	return "internal_error"
}

func ipAddress(ip netip.Addr) Address {
	ip = ip.Unmap()
	return Address{Address: ip.String(), IPv6: ip.Is6()}
}

type rowKey struct {
	port, pid int
	command   string
}

// rows collects listening sockets into one row per port and process.
type rows map[rowKey]map[Address]bool

func (r rows) add(port, pid int, command string, address Address) {
	key := rowKey{port, pid, command}
	if r[key] == nil {
		r[key] = map[Address]bool{}
	}
	r[key][address] = true
}

func (r rows) result() Result {
	listeners := make([]Listener, 0, len(r))
	for key, set := range r {
		addresses := make([]Address, 0, len(set))
		for address := range set {
			addresses = append(addresses, address)
		}
		// lsof prints "*" for both families, so the text alone does not order them.
		slices.SortFunc(addresses, func(a, b Address) int {
			if order := strings.Compare(a.Address, b.Address); order != 0 || a.IPv6 == b.IPv6 {
				return order
			}
			if a.IPv6 {
				return 1
			}
			return -1
		})
		listeners = append(listeners, Listener{key.port, key.pid, key.command, addresses[:min(len(addresses), maxAddresses)]})
	}
	slices.SortFunc(listeners, func(a, b Listener) int {
		return cmp.Or(a.Port-b.Port, a.PID-b.PID, strings.Compare(a.Command, b.Command))
	})
	return Result{Listeners: listeners[:min(len(listeners), maxListeners)]}
}

// Several viewers refreshing at once share one scan: a caller that arrives while a scan is in
// flight waits for that scan. The scan itself stops only when every waiter has gone.
var flight struct {
	sync.Mutex
	call *scanCall
}

type scanCall struct {
	done    chan struct{}
	result  Result
	err     error
	waiters int
	cancel  context.CancelFunc
}

// Scan lists the listening ports.
func Scan(ctx context.Context) (Result, error) {
	flight.Lock()
	call := flight.call
	if call == nil {
		scanCtx, cancel := context.WithCancel(context.WithoutCancel(ctx))
		call = &scanCall{done: make(chan struct{}), cancel: cancel}
		flight.call = call
		go func() {
			result, err := runScan(scanCtx)
			cancel()
			flight.Lock()
			if flight.call == call {
				flight.call = nil
			}
			flight.Unlock()
			call.result, call.err = result, err
			close(call.done)
		}()
	}
	call.waiters++
	flight.Unlock()
	select {
	case <-call.done:
		return call.result, call.err
	case <-ctx.Done():
		flight.Lock()
		call.waiters--
		if call.waiters == 0 {
			if flight.call == call {
				flight.call = nil
			}
			call.cancel()
		}
		flight.Unlock()
		return Result{}, ctx.Err()
	}
}

// runScan is replaceable so tests can count executions.
var runScan = scan
