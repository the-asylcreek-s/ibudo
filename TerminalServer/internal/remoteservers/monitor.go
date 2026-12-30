package remoteservers

import (
	"context"
	"sync"
	"time"
)

// monitor checks a connected link until it fails. A network link moves to another route when its
// own stops answering, and from a VPN to the local network when that passes.
// It returns why, or "" when it is stopped or asked to reconnect.
func (r *Registry) monitor(ctx context.Context, entry *remoteServerEntry, row *Row, retry <-chan struct{}, kick chan struct{}, link *Link) string {
	checks := time.NewTicker(remoteProbePeriod)
	defer checks.Stop()
	looks := time.NewTicker(r.timing.look)
	defer looks.Stop()
	since := time.Now() // when the route in use was taken
	probed, looked, raced := make(chan string, 1), make(chan *Link, 1), make(chan *Link, 1)
	var stopProbe, stopLook, stopRace context.CancelFunc
	again := false // a kick arrived during a look
	// About the last check of a network link.
	var asked time.Time       // when it began
	var slow <-chan time.Time // when to race it, until that has begun
	failed := ""              // how it ended, while a race decides
	late := false             // it has been raced
	kicked := false           // a kick came meanwhile, so what was heard before may no longer hold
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
		failed, late, kicked = "", false, false
		if link.Route != "" {
			asked, slow = time.Now(), time.After(r.timing.slow(link.Route))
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
		// From the check, so that kicks do not prolong it.
		raceCtx, cancel := context.WithDeadline(ctx, asked.Add(r.timing.slow(link.Route)+limit))
		stopRace = cancel
		go func() {
			found, _, again := r.reach(raceCtx, entry, kick)
			kicked = kicked || again // the loop reads it only once this has ended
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
		// A check in flight answers for the link, so a new reason to check waits for it. A race
		// takes the kicks itself.
		suspect, kicks := link.Suspect, kick
		if stopProbe != nil || stopRace != nil {
			suspect = nil
			if !late || stopRace != nil {
				kicks = nil
			}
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
		case <-kicks:
			if stopProbe != nil {
				// The network may have just come back.
				kicked = true
				startRace()
				break
			}
			startProbe()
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
			if found == nil {
				code = failed // "" while the check still runs
				break
			}
			if found.Info.Epoch != link.Info.Epoch {
				found.Close()
				code = "connection_lost"
				break
			}
			answered, moves := link.rt.answered.Load(), found.reached != link.reached
			if answered && !moves {
				// Only the new connection of the check was bad.
				found.Close()
				cancelProbe()
				break
			}
			// At the same address the ping left first and needs fewer round trips. Another
			// address can just be nearer, so there the sentinel gets its time to answer.
			dead := !answered && (!moves || time.Since(asked) >= r.timing.slow(link.Route))
			if !answered && moves && time.Since(since) < r.timing.proven {
				r.avoid(entry, link)
			}
			old := link.rt
			take(found) // new streams move first
			if dead {
				old.cut()
			} else {
				link.front.askReplaced()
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
			if kicked {
				signal(kick) // to connect again at once
			}
			return code
		}
		if stopProbe == nil && stopRace == nil && kicked {
			startProbe()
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
