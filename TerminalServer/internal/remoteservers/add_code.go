package remoteservers

import (
	"cmp"
	"context"
	"net"
	"slices"
	"strconv"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

// AddByCode pairs with the Mac at address, using the code it shows, and saves it. A Mac that was
// added with a code before keeps its row, which is turned on.
func (r *Registry) AddByCode(ctx context.Context, address, code, displayName string) (Row, Failure) {
	host, port, ok := splitAddress(address)
	if !ok {
		return Row{}, Failure{Code: "invalid_request"}
	}
	ctx, cancel := context.WithTimeout(ctx, remoteAddTimeout)
	defer cancel()
	// One at a time: a pairing replaces the secret of the one before, which must not be saved last.
	select {
	case r.codes <- struct{}{}:
		defer func() { <-r.codes }()
	case <-ctx.Done():
		return Row{}, Failure{"network_unreachable", "connect"}
	}
	r.mu.Lock()
	if r.unavailable || r.ctx.Err() != nil {
		r.mu.Unlock()
		return Row{}, Failure{Code: "registry_unavailable"}
	}
	r.workers.Add(1)
	r.mu.Unlock()
	defer r.workers.Done()
	stop := context.AfterFunc(r.ctx, cancel)
	defer stop()

	limit := func(host string, lan time.Duration) time.Duration {
		if hostKind(host) == "vpn" || r.tunnelled(host) {
			return vpnLimit
		}
		return lan
	}
	dialCtx, dialled := context.WithTimeout(ctx, limit(host, directDialLimit))
	conn, err := network.DialTCP(dialCtx, net.JoinHostPort(host, strconv.Itoa(int(port))))
	dialled()
	// The errors of network are named by their codes.
	if err != nil {
		return Row{}, Failure{err.Error(), "connect"}
	}
	reached, _, _ := net.SplitHostPort(conn.RemoteAddr().String())
	paired, err := network.Pair(ctx, conn, code, r.self)
	if err != nil {
		return Row{}, Failure{err.Error(), "pair"}
	}
	saved := SavedNetwork{Key: paired.Key, Port: port, Typed: host}
	// Giving up on this check costs the user the code, so it gets longer than a race allows.
	link, failure := expect(paired.InstallationID, r.over(saved, paired.Secret, host, limit(reached, remoteProbeDeadline)))(ctx)
	if link != nil {
		if failure = link.serve(); failure.Code != "" {
			link = nil
		}
	}
	if failure.Code != "" {
		// The address and the code were right.
		failure.Phase = "checkVersion"
	}
	return r.savePaired(ctx, paired.InstallationID, paired.Secret, &saved, displayName, link, failure)
}

// savePaired puts a pairing into the registry. link is nil when the check after it failed.
func (r *Registry) savePaired(ctx context.Context, installation, secret string, saved *SavedNetwork, displayName string, link *Link, failure Failure) (Row, Failure) {
	kept := false
	defer func() {
		if !kept && link != nil {
			link.Close()
		}
	}()
	r.mu.Lock()
	defer r.mu.Unlock()
	// Load refuses a file that holds this Mac.
	if installation == r.installation {
		return Row{}, Failure{"duplicate_server", "checkVersion"}
	}
	index := slices.IndexFunc(r.entries, func(entry *remoteServerEntry) bool { return entry.row.InstallationID == installation })
	var row Row
	if index >= 0 {
		row = r.entries[index].row
		// A Mac that pairs only claims its installation ID, and must not take over the row of
		// another.
		if row.Network == nil {
			return Row{}, Failure{"saved_over_ssh", "checkVersion"}
		}
		if row.Network.Key != saved.Key {
			return Row{}, Failure{"identity_mismatch", "checkVersion"}
		}
		// The other Mac has already replaced the secret, so the new one is saved even when the
		// check failed.
		row.setConnecting()
	} else {
		if link == nil {
			return Row{}, failure
		}
		if ctx.Err() != nil || r.ctx.Err() != nil {
			return Row{}, Failure{"network_unreachable", "checkVersion"}
		}
		id, err := hostapi.NewUUID()
		if err != nil || len(r.entries)+len(r.adding) >= remoteServerLimit {
			return Row{}, Failure{"registry_unavailable", "checkVersion"}
		}
		row = Row{SavedServer: SavedServer{
			ID: id, DisplayName: cmp.Or(displayName, link.Info.Hostname), InstallationID: installation,
		}}
	}
	row.Network, row.Disabled = saved, false
	if link != nil {
		row.Color = cmp.Or(row.Color, r.nextColor())
		row.setConnected(link)
	}
	rows := r.savedRows("")
	if index >= 0 {
		rows[index] = row.SavedServer
	} else {
		rows = append(rows, row.SavedServer)
	}
	// The secret first, so that no saved row is left without one.
	r.secrets[installation] = secret
	if saveKeys(r.keysPath, r.secrets) != nil || Save(r.path, rows) != nil {
		return Row{}, Failure{"registry_unavailable", "checkVersion"}
	}
	if index < 0 {
		r.start(row, link)
	} else {
		r.restart(r.entries[index], row, link)
	}
	kept = true
	r.invalidate()
	row.Network = nil // as in List
	return row, failure
}

// splitAddress reads a host name or IP address with an optional port. An IPv6 address may be in
// brackets.
func splitAddress(address string) (host string, port uint16, ok bool) {
	host, number, err := net.SplitHostPort(address)
	if err != nil {
		host, number = address, strconv.Itoa(network.Port)
		if len(host) > 2 && host[0] == '[' && host[len(host)-1] == ']' {
			host = host[1 : len(host)-1]
		}
	}
	parsed, err := strconv.ParseUint(number, 10, 16)
	return host, uint16(parsed), err == nil && parsed != 0 && validHost(host)
}
