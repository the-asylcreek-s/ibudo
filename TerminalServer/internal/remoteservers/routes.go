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

// RouteState is one way to a server, as the list shows it.
type RouteState struct {
	Kind    string `json:"kind"`              // lan, vpn or ssh
	Address string `json:"address,omitempty"` // none for ssh
	Status  string `json:"status,omitempty"`  // in_use, ready or unreachable; none while off
}

// routes lists the network addresses, lan first, and then SSH. It is called while holding mu.
func routes(entry *remoteServerEntry) []RouteState {
	row := entry.row
	inUse := ""
	if row.Status == "connected" {
		if inUse = row.address; row.Route == "ssh" {
			inUse = "ssh"
		}
	}
	var listed []RouteState
	add := func(kind, address, key string) {
		status := "ready"
		switch {
		case row.Status == "off":
			status = ""
		case key == inUse:
			status = "in_use"
		case entry.unreachable[key]:
			status = "unreachable"
		}
		listed = append(listed, RouteState{kind, address, status})
	}
	if saved := row.Network; saved != nil {
		// Only IPs are shown: the other Mac's name stands for one of them.
		for _, a := range saved.Addresses {
			if _, err := netip.ParseAddr(a.Address); err == nil {
				add(a.Kind, a.Address, a.Address)
			}
		}
		reached := func(route RouteState) bool { return route.Address == inUse }
		if inUse != "" && inUse != "ssh" && !slices.ContainsFunc(listed, reached) {
			add(row.Route, inUse, inUse)
		}
		if len(listed) == 0 && saved.Typed != "" {
			add(hostKind(saved.Typed), saved.Typed, saved.Typed)
		}
		// "lan" sorts before "vpn", and each kind keeps its order.
		slices.SortStableFunc(listed, func(a, b RouteState) int { return strings.Compare(a.Kind, b.Kind) })
	}
	if row.ProfileID != "" {
		add("ssh", "", "ssh")
	}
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
	rows := r.savedRows("")
	for i := range rows {
		if rows[i].ID == entry.row.ID {
			rows[i].Network = &next
		}
	}
	// The next check tries a failed save again.
	if Save(r.path, rows) == nil {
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
