package remoteservers

import (
	"context"
	"errors"
	"maps"
	"net/netip"
	"slices"
	"sync"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

// networkDial is dialDirect, which tests replace.
type networkDial func(ctx context.Context, id, secret, key string, port uint16, host string, limit time.Duration) (*Link, Failure)

type attempt func(context.Context) (*Link, Failure)

type stage struct {
	after time.Duration // since the stage before it started; 0 waits until nothing runs
	tries []attempt
}

// race starts the stages in turn, each when it is due or as soon as nothing is running, and
// returns the first link any try makes. Otherwise it returns the code of each failure.
func race(ctx context.Context, workers *sync.WaitGroup, stages ...stage) (*Link, []string) {
	stages = slices.DeleteFunc(stages, func(s stage) bool { return len(s.tries) == 0 })
	ctx, cancel := context.WithCancel(ctx)
	type result struct {
		link *Link
		code string
	}
	results := make(chan result)
	running := 0
	var due <-chan time.Time
	start := func() {
		for _, try := range stages[0].tries {
			running++
			go func() {
				link, failure := try(ctx)
				results <- result{link, failure.Code}
			}()
		}
		stages, due = stages[1:], nil
		if len(stages) > 0 && stages[0].after > 0 {
			due = time.After(stages[0].after)
		}
	}
	// The losers end in their own time, as stopping an ssh can take a moment.
	defer func() {
		cancel()
		if left := running; left > 0 {
			workers.Go(func() {
				for range left {
					if lost := <-results; lost.link != nil {
						lost.link.Close()
					}
				}
			})
		}
	}()
	var codes []string
	for {
		if running == 0 {
			if len(stages) == 0 || ctx.Err() != nil {
				return nil, codes
			}
			start()
		}
		select {
		case <-due:
			start()
		case got := <-results:
			running--
			if got.link != nil {
				return got.link, codes
			}
			codes = append(codes, got.code)
		}
	}
}

// candidates are the addresses to try: those the other Mac reports, and the typed one.
func (n *SavedNetwork) candidates() []hostapi.NetworkAddress {
	listed := func(a hostapi.NetworkAddress) bool { return a.Address == n.Typed }
	if n.Typed == "" || slices.ContainsFunc(n.Addresses, listed) {
		return n.Addresses
	}
	return append(slices.Clip(n.Addresses), hostapi.NetworkAddress{Address: n.Typed, Kind: hostKind(n.Typed)})
}

// hostKind is the kind of an address of which only the name or IP is known.
func hostKind(host string) string {
	if ip, err := netip.ParseAddr(host); err == nil {
		return network.AddressKind(ip)
	}
	return "lan"
}

func (r *Registry) over(saved SavedNetwork, secret, host string, limit time.Duration) attempt {
	return func(ctx context.Context) (*Link, Failure) {
		return r.dial(ctx, r.installation, secret, saved.Key, saved.Port, host, limit)
	}
}

// tunnelled reports whether the way from here to an IP address goes through a VPN.
func tunnelled(address string) bool {
	ip, err := netip.ParseAddr(address)
	return err == nil && network.Tunnelled(ip)
}

// noted keeps for the list whether the try of host worked. A cancelled one says nothing.
func (r *Registry) noted(entry *remoteServerEntry, host string, try attempt) attempt {
	r.mu.Lock()
	number := entry.attempts
	r.mu.Unlock()
	return func(ctx context.Context) (*Link, Failure) {
		link, failure := try(ctx)
		if errors.Is(ctx.Err(), context.Canceled) {
			return link, failure
		}
		r.mu.Lock()
		defer r.mu.Unlock()
		before := len(entry.unreachable)
		if link == nil {
			entry.unreachable[host] = number
		} else {
			delete(entry.unreachable, host)
			delete(entry.unreachable, link.reached)
		}
		if len(entry.unreachable) != before {
			r.invalidate()
		}
		return link, failure
	}
}

// unlessAvoided refuses a link whose name led to an address that is being avoided.
func (r *Registry) unlessAvoided(entry *remoteServerEntry, try attempt) attempt {
	return func(ctx context.Context) (*Link, Failure) {
		link, failure := try(ctx)
		if link != nil && r.avoiding(entry, link.reached) {
			link.Close()
			return nil, Failure{"network_unreachable", "connect"}
		}
		return link, failure
	}
}

func expect(installation string, try attempt) attempt {
	return func(ctx context.Context) (*Link, Failure) {
		link, failure := try(ctx)
		if link != nil && link.Info.InstallationID != installation {
			link.Close()
			return nil, Failure{"identity_mismatch", "checkVersion"}
		}
		return link, failure
	}
}

// open connects the way the server was added, and names the reason if that does not work. kicked
// reports whether it took a kick, which reach explains.
func (r *Registry) open(ctx context.Context, entry *remoteServerEntry, kick <-chan struct{}, row *Row, remoteSocket string) (opened *Link, code string, kicked bool) {
	if row.Network == nil {
		profile, code := r.loadProfile(ctx, row.ProfileID)
		row.setProfile(profile)
		if code != "" {
			return nil, code, false
		}
		link, failure := expect(row.InstallationID, func(ctx context.Context) (*Link, Failure) {
			return r.connect(ctx, profile, remoteSocket)
		})(ctx)
		return link, failure.Code, false
	}
	if r.secret(row.InstallationID) == "" {
		return nil, "not_paired", false
	}
	link, failed, kicked := r.reach(ctx, entry, kick)
	if link == nil {
		return nil, reason(failed), kicked
	}
	if failure := link.serve(); failure.Code != "" {
		return nil, failure.Code, kicked
	}
	return link, "", kicked
}

// reach returns a checked link that is not served, or why each try failed. A kick says that the
// network has changed, so it tries again, beside what is under way: on a network that keeps
// changing, starting over would never leave the time to connect. After a kick, which kicked
// reports, what was found or heard before it may no longer hold.
func (r *Registry) reach(ctx context.Context, entry *remoteServerEntry, kick <-chan struct{}) (found *Link, failed []string, kicked bool) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	type result struct {
		link   *Link
		failed []string
	}
	results := make(chan result)
	running := 0
	start := func() {
		running++
		go func() {
			link, failed := r.reachOnce(ctx, entry)
			results <- result{link, failed}
		}()
	}
	select {
	case <-kick: // from before this, so no second try
		kicked = true
	default:
	}
	start()
	var got result
	for running > 0 && got.link == nil {
		kicks := kick
		if running == 3 {
			kicks = nil // it waits, as each holds connections to the other Mac
		}
		select {
		case <-kicks:
			kicked = true
			start()
		case got = <-results:
			running--
		}
	}
	cancel()
	for range running {
		if lost := <-results; lost.link != nil {
			lost.link.Close()
		}
	}
	return got.link, got.failed, kicked
}

// signal leaves one kick waiting.
func signal(kick chan<- struct{}) {
	select {
	case kick <- struct{}{}:
	default:
	}
}

// reachOnce tries every address, the local network first, then VPN, then those being avoided.
func (r *Registry) reachOnce(ctx context.Context, entry *remoteServerEntry) (*Link, []string) {
	saved := r.saved(entry)
	secret := r.secret(saved.InstallationID)
	r.mu.Lock()
	entry.attempts++
	r.mu.Unlock()
	var local, vpn, avoided []attempt
	for _, candidate := range saved.Network.candidates() {
		tries, limit := &local, directDialLimit
		if candidate.Kind == "vpn" || r.tunnelled(candidate.Address) {
			tries, limit = &vpn, vpnLimit
		}
		try := r.over(*saved.Network, secret, candidate.Address, limit)
		if r.avoiding(entry, candidate.Address) {
			tries = &avoided
		} else {
			try = r.unlessAvoided(entry, try)
		}
		*tries = append(*tries, r.noted(entry, candidate.Address, expect(saved.InstallationID, try)))
	}
	link, failed := race(ctx, &r.workers, stage{tries: local}, stage{r.timing.vpnAfter, vpn}, stage{tries: avoided})
	if link != nil {
		// The other Mac may have been off when an earlier attempt failed.
		r.mu.Lock()
		before := len(entry.unreachable)
		maps.DeleteFunc(entry.unreachable, func(_ string, attempt int) bool { return attempt != entry.attempts })
		if len(entry.unreachable) != before {
			r.invalidate()
		}
		r.mu.Unlock()
	}
	return link, failed
}

// reason names why no address worked, by what the user can best act on.
func reason(codes []string) string {
	for _, code := range []string{"not_paired", remoteViewerVersionLower, remoteServerVersionLower, "identity_mismatch",
		"network_silent", "network_refused", "not_ibudo"} {
		if slices.Contains(codes, code) {
			return code
		}
	}
	// A saved name often fails away from home, which says nothing if another address was tried.
	if slices.Equal(slices.Compact(codes), []string{"name_not_found"}) {
		return "name_not_found"
	}
	// The rest, such as public_address, say no more than that it failed.
	return "network_unreachable"
}
