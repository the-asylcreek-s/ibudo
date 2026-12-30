package remoteservers

import (
	"context"
	"sync"
	"time"
)

// monitor checks a connected link until it fails. A network link moves to another route when its
// own stops answering, and from a VPN to the local network when that passes.
// It returns why, or "" when it is stopped or asked to reconnect.
func (r *Registry) monitor(ctx context.Context, entry *remoteServerEntry, row *Row, retry, kick <-chan struct{}, link *Link) string {
	checks := time.NewTicker(remoteProbePeriod)
	defer checks.Stop()
	looks := time.NewTicker(r.timing.look)
	defer looks.Stop()
	since := time.Now() // when the route in use was taken
	probed, looked, raced := make(chan string, 1), make(chan *Link, 1), make(chan *Link, 1)
	var stopProbe, stopLook, stopRace context.CancelFunc
	again := false // a kick arrived during a look
	// About the last check of a network link.
	var slow <-chan time.Time // when to race it, until that has begun
	failed := ""              // how it ended, while a race decides
	late := false             // it has been raced
	cancelProbe := func() {
		if stopProbe != nil {
			stopProbe()
			<-probed
			stopProbe = nil
		}
		slow = nil
	}
	// drain ends a look or a race, and closes what it found.
	drain := func(stop *context.CancelFunc, result <-chan *Link) {
		if *stop != nil {
			(*stop)()
			if found := <-result; found != nil {
				found.Close()
			}
			*stop = nil
		}
	}
	defer func() {
		cancelProbe()
		drain(&stopLook, looked)
		drain(&stopRace, raced)
	}()
	startProbe := func() {
		if stopProbe != nil || stopRace != nil {
			return
		}
		failed, late = "", false
		if link.Route != "" {
			slow = time.After(r.timing.slow(link.Route))
			link.rt.answered.Store(false)
			link.front.askReplaced()
		}
		probeCtx, cancel := context.WithCancel(ctx)
		stopProbe = cancel
		go func() {
			info, code := checkRemoteServer(probeCtx, link)
			if code == "" {
				r.learn(probeCtx, entry, info.Network)
			}
			probed <- code
		}()
	}
	// startRace connects beside the link, to every address.
	startRace := func() {
		drain(&stopRace, raced)
		drain(&stopLook, looked)
		slow, again, late = nil, false, true
		// A silent VPN address must not keep a dead link connected.
		limit := remoteProbeDeadline
		if link.Route == "vpn" {
			limit = vpnLimit
		}
		raceCtx, cancel := context.WithTimeout(ctx, limit)
		stopRace = cancel
		go func() {
			found, _ := r.reach(raceCtx, entry, r.saved(entry))
			raced <- found
		}()
	}
	startLook := func() {
		if stopLook != nil || stopRace != nil || link.Route != "vpn" {
			return
		}
		lookCtx, cancel := context.WithCancel(ctx)
		stopLook = cancel
		info := link.Info
		go func() { looked <- r.look(lookCtx, entry, info) }()
	}
	// take moves the link to the route of found.
	take := func(found *Link) {
		// Stopping ends a look or a race, whose result can still be read before the stop is.
		if ctx.Err() != nil {
			found.Close()
			return
		}
		// A late failure of the old route must not end the link.
		cancelProbe()
		link.use(found)
		since = time.Now()
		r.learn(ctx, entry, link.Info.Network)
		row.setConnected(link)
		r.publish(ctx, entry, *row)
	}
	for {
		// A check in flight answers for the link, so a new reason to check waits for it.
		suspect := link.Suspect
		if stopProbe != nil || stopRace != nil {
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
			raceNow := late && (stopProbe != nil || stopRace != nil)
			if raceNow {
				// The network may have just come back, and the sentinel answered before it went.
				cancelProbe()
				drain(&stopRace, raced)
			}
			startProbe()
			if raceNow {
				startRace()
			}
			// The network may have changed since a look in flight began.
			again = stopLook != nil
			startLook()
		case <-looks.C:
			startLook()
		case <-slow:
			startRace()
		case code = <-probed:
			stopProbe()
			stopProbe = nil
			if code == "connection_lost" && (slow != nil || stopRace != nil) {
				if slow != nil {
					startRace()
				}
				failed, code = code, "" // the race decides
			} else {
				slow = nil
				drain(&stopRace, raced)
			}
		case found := <-raced:
			stopRace()
			stopRace = nil
			switch {
			case found == nil:
				code = failed // "" while the check still runs
			case found.Info.Epoch != link.Info.Epoch:
				found.Close()
				code = "connection_lost"
			case link.rt.answered.Load() && found.reached == link.reached:
				// Only the new connection of the check was bad.
				found.Close()
				cancelProbe()
			case link.rt.answered.Load():
				take(found) // the open streams still work where they are
			default:
				// An address the race has just reached is not to blame.
				if time.Since(since) < r.timing.proven && found.reached != link.reached {
					r.avoid(entry, link)
				}
				old := link.rt
				take(found) // new streams move first
				old.cut()
			}
		case found := <-looked:
			stopLook()
			stopLook = nil
			if found != nil {
				take(found)
			}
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

// look tries, at once, every address on the local network. It returns a link to the same server
// run, not yet served, or nil.
func (r *Registry) look(ctx context.Context, entry *remoteServerEntry, current Probe) *Link {
	saved := r.saved(entry)
	secret := r.secret(saved.InstallationID)
	var tries []attempt
	for _, candidate := range saved.Network.candidates() {
		if candidate.Kind == "lan" && !r.tunnelled(candidate.Address) && !r.avoiding(entry, candidate.Address) {
			try := expect(saved.InstallationID, r.unlessAvoided(entry, r.over(*saved.Network, secret, candidate.Address, directDialLimit)))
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
		switch {
		case link == nil:
		// A name shows its kind only once reached.
		case best == nil && link.Info.Epoch == current.Epoch && link.Route == "lan":
			best = link
		default:
			link.Close()
		}
	}
	return best
}

// use moves a served link to the route of next, a network link that is not. Streams that are
// open stay on the old route.
func (l *Link) use(next *Link) {
	// Every route of the link asks for a check in the same place.
	next.rt.suspect = l.rt.suspect
	l.front.use(next.rt)
	l.rt = next.rt
	l.Info, l.Route, l.host, l.reached = next.Info, next.Route, next.host, next.reached
	l.Exited, l.probe = next.Exited, next.probe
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
