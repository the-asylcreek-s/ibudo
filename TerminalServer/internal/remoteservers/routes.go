package remoteservers

import (
	"context"
	"math"
	"net/netip"
	"slices"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

const addressLimit = 32

// RouteState is one network address of a server, as the list shows it.
type RouteState struct {
	Kind    string `json:"kind"` // lan or vpn
	Address string `json:"address"`
	Status  string `json:"status,omitempty"` // in_use, ready or unreachable; none while off
}

// routes lists the addresses of a server reached over the network, lan first. It is called while
// holding mu.
func routes(entry *remoteServerEntry) []RouteState {
	row, saved := entry.row, entry.row.Network
	if saved == nil {
		return nil
	}
	inUse := ""
	if row.Status == "connected" {
		inUse = row.address
	}
	var listed []RouteState
	add := func(kind, address string) {
		status := "ready"
		_, failed := entry.unreachable[address]
		switch {
		case row.Status == "off":
			status = ""
		case address == inUse:
			// A VPN can carry an address of the local network.
			kind, status = row.Route, "in_use"
		case failed:
			status = "unreachable"
		}
		listed = append(listed, RouteState{kind, address, status})
	}
	// Only IPs are shown: the other Mac's name stands for one of them.
	for _, a := range saved.Addresses {
		if _, err := netip.ParseAddr(a.Address); err == nil {
			add(a.Kind, a.Address)
		}
	}
	reached := func(route RouteState) bool { return route.Address == inUse }
	if inUse != "" && !slices.ContainsFunc(listed, reached) {
		add(row.Route, inUse)
	}
	if len(listed) == 0 && saved.Typed != "" {
		add(hostKind(saved.Typed), saved.Typed)
	}
	// "lan" sorts before "vpn", and each kind keeps its order.
	slices.SortStableFunc(listed, func(a, b RouteState) int { return strings.Compare(a.Kind, b.Kind) })
	return listed
}

// learn saves where the other Mac now says it can be reached, if it shows the saved key.
func (r *Registry) learn(ctx context.Context, entry *remoteServerEntry, reported *hostapi.NetworkInfo) {
	r.mu.Lock()
	defer r.mu.Unlock()
	saved := entry.row.Network
	if ctx.Err() != nil || saved == nil || reported == nil || reported.Key != saved.Key {
		return
	}
	// Copies of the row share the pointer, so it is replaced and never changed.
	next := *saved
	if addresses := learnable(reported.Addresses); len(addresses) > 0 {
		next.Addresses = addresses
	}
	if reported.Port > 0 && reported.Port <= math.MaxUint16 {
		next.Port = uint16(reported.Port)
	}
	if next.Port == saved.Port && slices.Equal(next.Addresses, saved.Addresses) {
		return
	}
	row := entry.row.SavedServer
	row.Network = &next
	// The next check tries a failed save again.
	if r.save(row) == nil {
		entry.row.Network = &next
		r.invalidate()
	}
}

// learnable keeps the reported addresses that may be dialled and saved: private IPs and names
// on the local network.
func learnable(reported []hostapi.NetworkAddress) []hostapi.NetworkAddress {
	var kept []hostapi.NetworkAddress
	for _, address := range reported {
		ip, err := netip.ParseAddr(address.Address)
		private := err == nil && network.PrivateAddress(ip)
		local := err != nil && strings.HasSuffix(address.Address, ".local")
		if (private || local) && validHost(address.Address) && validKind(address.Kind) && len(kept) < addressLimit {
			kept = append(kept, address)
		}
	}
	return kept
}

func validKind(kind string) bool { return kind == "lan" || kind == "vpn" }
