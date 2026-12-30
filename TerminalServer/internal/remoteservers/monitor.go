package remoteservers

import (
	"context"
	"slices"
	"sync"
	"time"
)

// routeRank orders the kinds of route, best first. SSH has no kind.
func routeRank(kind string) int { return slices.Index([]string{"lan", "vpn", ""}, kind) }

// monitor checks a connected link, and moves it to a better route when one passes, until it
// fails. It returns why, or "" when it is stopped or asked to reconnect.
func (r *Registry) monitor(ctx context.Context, entry *remoteServerEntry, row *Row, retry, kick <-chan struct{}, link *Link) string {
	checks := time.NewTicker(remoteProbePeriod)
	defer checks.Stop()
	looks := time.NewTicker(r.timing.look)
	defer looks.Stop()
	since := time.Now() // when the route in use was taken
	probed, looked := make(chan string, 1), make(chan *Link, 1)
	var stopProbe, stopLook context.CancelFunc
	again := false // a kick, or a new route, arrived during a look
	// Only the check in flight touches these: this link has asked for a network route, which it
	// does once, and it has just got one.
	asked, gained := false, false
	cancelProbe := func() {
		if stopProbe != nil {
			stopProbe()
			<-probed
			stopProbe = nil
		}
	}
	defer func() {
		cancelProbe()
		if stopLook != nil {
			stopLook()
			if found := <-looked; found != nil {
				found.Close()
			}
		}
	}()
	startProbe := func() {
		if stopProbe != nil {
			return
		}
		probeCtx, cancel := context.WithCancel(ctx)
		stopProbe = cancel
		go func() {
			info, code := checkRemoteServer(probeCtx, link)
			if code == "" {
				r.learn(probeCtx, entry, info.Network)
				if !asked && link.provision != nil && info.Network != nil && r.saved(entry).Network == nil {
					asked = true
					gained = r.provision(probeCtx, entry, link.provision)
				}
			}
			probed <- code
		}()
	}
	startLook := func() {
		if stopLook != nil {
			return
		}
		lookCtx, cancel := context.WithCancel(ctx)
		stopLook = cancel
		info, kind := link.Info, link.Route
		go func() { looked <- r.look(lookCtx, entry, info, kind) }()
	}
	// Connecting may have found the saved route refused.
	r.dropRefused(ctx, entry, link)
	for {
		// A check in flight answers for the link, so a new reason to check waits for it.
		suspect := link.Suspect
		if stopProbe != nil {
			suspect = nil
		}
		code := ""
		select {
		case <-ctx.Done():
			return ""
		case <-retry:
			return ""
		case <-link.Exited:
			code = "connection_lost"
		case <-checks.C:
			startProbe()
		case <-suspect:
			startProbe()
		case <-kick:
			startProbe()
			// The network may have changed since a look in flight began.
			again = stopLook != nil
			startLook()
		case <-looks.C:
			startLook()
		case code = <-probed:
			stopProbe()
			stopProbe = nil
			if gained {
				gained = false
				// A look in flight began without the new route.
				again = stopLook != nil
				startLook()
			}
		case found := <-looked:
			stopLook()
			stopLook = nil
			if found != nil {
				// A late failure of the old route must not end the link.
				cancelProbe()
				link.use(found)
				since = time.Now()
				r.learn(ctx, entry, link.Info.Network)
				row.setConnected(link)
				r.publish(ctx, entry, *row)
			}
			r.dropRefused(ctx, entry, link)
			if again {
				again = false
				startLook()
			}
		}
		if code != "" {
			if time.Since(since) < r.timing.proven {
				r.avoid(entry, link)
			}
			return code
		}
	}
}

func checkRemoteServer(ctx context.Context, link *Link) (Probe, string) {
	info, code := link.probe(ctx)
	switch {
	case code != "":
	case info.InstallationID != link.Info.InstallationID:
		code = "identity_mismatch"
	case info.Epoch != link.Info.Epoch:
		code = "connection_lost"
	}
	return info, code
}

// look tries, at once, every address that could be better than the route in use. It returns the
// best link to the same server run, not yet served, or nil.
func (r *Registry) look(ctx context.Context, entry *remoteServerEntry, current Probe, kind string) *Link {
	saved := r.saved(entry)
	if saved.Network == nil {
		return nil
	}
	secret := r.secret(saved.InstallationID)
	if secret == "" {
		return nil
	}
	rank := routeRank(kind)
	var tries []attempt
	for _, candidate := range saved.Network.candidates() {
		if routeRank(candidate.Kind) < rank && !r.avoiding(entry, candidate.Address) {
			try := expect(saved.InstallationID, r.unlessAvoided(entry, r.over(entry, *saved.Network, secret, candidate.Address)))
			tries = append(tries, r.noted(entry, candidate.Address, try))
		}
	}
	found := make([]*Link, len(tries))
	var trying sync.WaitGroup
	for i, try := range tries {
		trying.Go(func() { found[i], _ = try(ctx) })
	}
	trying.Wait()
	var best *Link
	for _, link := range found {
		if link == nil {
			continue
		}
		// A name shows its kind only once reached.
		if link.Info.Epoch == current.Epoch && routeRank(link.Route) < rank {
			if best != nil {
				best.Close()
			}
			best, rank = link, routeRank(link.Route)
		} else {
			link.Close()
		}
	}
	return best
}

// use moves a served link to the route of next, a network link that is not. Streams that are
// open stay on the old route.
func (l *Link) use(next *Link) {
	l.front.use(next.rt)
	l.Info, l.Route, l.host, l.reached = next.Info, next.Route, next.host, next.reached
	l.Exited, l.Suspect, l.probe = next.Exited, next.Suspect, next.probe
	l.provision = next.provision
}

// avoid leaves alone for a while the network address of a link that failed soon after it was
// taken. Without a network of its own, this Mac is to blame.
func (r *Registry) avoid(entry *remoteServerEntry, link *Link) {
	if link.host == "" || !r.networkUp() {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	until := time.Now().Add(r.timing.avoid)
	entry.avoided[link.host], entry.avoided[link.reached] = until, until
}

func (r *Registry) avoiding(entry *remoteServerEntry, host string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return time.Now().Before(entry.avoided[host])
}
