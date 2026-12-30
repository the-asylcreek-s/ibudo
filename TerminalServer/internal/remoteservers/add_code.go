package remoteservers

import (
	"cmp"
	"context"
	"net"
	"slices"
	"strconv"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

// AddByCode pairs with the Mac at address, using the code it shows, and saves it. A Mac that is
// already saved keeps its row, which gets the network route and is turned on.
func (r *Registry) AddByCode(ctx context.Context, address, code, displayName string) (Row, Failure) {
	host, port, ok := splitAddress(address)
	if !ok {
		return Row{}, Failure{Code: "invalid_request"}
	}
	ctx, cancel := context.WithTimeout(ctx, remoteAddTimeout)
	defer cancel()
	// One at a time: a pairing replaces the secret of the one before, and two must not make two rows.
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

	dialCtx, dialled := context.WithTimeout(ctx, directDialLimit)
	conn, err := network.DialTCP(dialCtx, net.JoinHostPort(host, strconv.Itoa(int(port))))
	dialled()
	// The errors of network are named by their codes.
	if err != nil {
		return Row{}, Failure{err.Error(), "connect"}
	}
	paired, err := network.Pair(ctx, conn, code, r.self)
	if err != nil {
		return Row{}, Failure{err.Error(), "pair"}
	}
	saved := SavedNetwork{Key: paired.Key, Port: port, Typed: host}
	// Giving up on this check costs the user the code, so it gets longer than a race allows.
	link, failure := expect(paired.Server.ID, func(ctx context.Context) (*Link, Failure) {
		return r.dial(ctx, r.installation, paired.Secret, saved.Key, saved.Port, host, remoteProbeDeadline)
	})(ctx)
	if link != nil {
		if failure = link.serve(); failure.Code != "" {
			link = nil
		}
	}
	if link != nil {
		// Just before saving, as the other Mac chooses how long the rest takes.
		if refused := r.confirmKey(ctx, paired.Server.ID, paired.Key); refused.Code != "" {
			link.Close()
			return Row{}, refused
		}
	}
	return r.savePaired(ctx, paired.Server.ID, paired.Secret, &saved, displayName, link, failure)
}

// confirmKey asks a saved server that is connected over SSH, and has no saved key yet, whether key
// is its own. A Mac that pairs only claims its installation ID, and must not take over the row of
// another.
func (r *Registry) confirmKey(ctx context.Context, installation, key string) Failure {
	var endpoint *remoteServerEndpoint
	r.mu.Lock()
	for _, entry := range r.entries {
		if entry.row.InstallationID == installation && entry.row.Network == nil {
			endpoint = entry.row.Endpoint
		}
	}
	r.mu.Unlock()
	if endpoint == nil {
		return Failure{}
	}
	info, code := probeRemoteServer(ctx, dialUnix(endpoint.SocketPath))
	switch {
	case code != "":
		return Failure{"connection_lost", "checkVersion"}
	case info.Network == nil || info.Network.Key != key:
		return Failure{"identity_mismatch", "checkVersion"}
	}
	return Failure{}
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
	}
	// The other Mac has already replaced the secret of a row that had one, so there the new one is
	// saved even when the check failed.
	switch {
	case row.Network != nil && row.Network.Key != saved.Key:
		return Row{}, Failure{"identity_mismatch", "checkVersion"}
	case row.Network == nil && link == nil:
		return Row{}, failure
	case row.Network == nil && (ctx.Err() != nil || r.ctx.Err() != nil):
		return Row{}, Failure{"network_unreachable", "checkVersion"}
	}
	if index >= 0 {
		row.setConnecting()
	} else {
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
