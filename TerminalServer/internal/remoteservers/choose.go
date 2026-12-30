package remoteservers

import (
	"cmp"
	"context"
	"errors"
	"net/netip"
	"slices"
	"sync"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/sshprofile"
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

func (r *Registry) over(entry *remoteServerEntry, saved SavedNetwork, secret, host string) attempt {
	return func(ctx context.Context) (*Link, Failure) {
		link, failure := r.dial(ctx, r.installation, secret, saved.Key, saved.Port, host, directDialLimit)
		// Kept with the secret, as a late answer says nothing about one paired since.
		if failure.Code == "not_paired" {
			r.mu.Lock()
			defer r.mu.Unlock()
			entry.refused = secret
		}
		return link, failure
	}
}

// noted keeps for the list whether the try of key worked. A cancelled one says nothing.
func (r *Registry) noted(entry *remoteServerEntry, key string, try attempt) attempt {
	return func(ctx context.Context) (*Link, Failure) {
		link, failure := try(ctx)
		if errors.Is(ctx.Err(), context.Canceled) {
			return link, failure
		}
		r.mu.Lock()
		defer r.mu.Unlock()
		changed := entry.unreachable[key] != (link == nil)
		entry.unreachable[key] = link == nil
		if link != nil && link.reached != "" {
			changed = changed || entry.unreachable[link.reached]
			entry.unreachable[link.reached] = false
		}
		if changed {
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

// open tries every way to the server, the local network first, then VPN, then SSH, then the
// addresses being avoided, and names the reason if none works.
func (r *Registry) open(ctx context.Context, entry *remoteServerEntry, row *Row, remoteSocket string) (*Link, string) {
	var profile sshprofile.Profile
	var missing string
	if row.ProfileID != "" {
		profile, missing = r.loadProfile(ctx, row.ProfileID)
	}
	row.setProfile(profile)
	var local, vpn, ssh, avoided []attempt
	var codes []string
	if saved := row.Network; saved != nil {
		if secret := r.secret(row.InstallationID); secret == "" {
			codes = append(codes, "not_paired")
		} else {
			for _, candidate := range saved.candidates() {
				try, tries := r.over(entry, *saved, secret, candidate.Address), &local
				if candidate.Kind == "vpn" {
					tries = &vpn
				}
				if r.avoiding(entry, candidate.Address) {
					tries = &avoided
				} else {
					try = r.unlessAvoided(entry, try)
				}
				*tries = append(*tries, r.noted(entry, candidate.Address, expect(row.InstallationID, try)))
			}
		}
	}
	// Read only when nothing passed, and so the SSH try has ended.
	var sshCode string
	if row.ProfileID != "" {
		try := r.noted(entry, "ssh", expect(row.InstallationID, func(ctx context.Context) (*Link, Failure) {
			if missing != "" {
				return nil, Failure{missing, "connect"}
			}
			return r.connect(ctx, profile, remoteSocket)
		}))
		ssh = append(ssh, func(ctx context.Context) (*Link, Failure) {
			link, failure := try(ctx)
			sshCode = failure.Code
			return link, failure
		})
	}
	link, failed := race(ctx, &r.workers,
		stage{tries: local}, stage{r.timing.vpnAfter, vpn}, stage{r.timing.sshAfter, ssh}, stage{tries: avoided})
	if link == nil {
		return nil, reason(append(codes, failed...), sshCode)
	}
	if failure := link.serve(); failure.Code != "" {
		return nil, failure.Code
	}
	return link, ""
}

// reason names why no way worked, by what the user can best act on. ssh is the code of the SSH
// try, "" without a profile.
func reason(codes []string, ssh string) string {
	for _, code := range []string{"not_paired", remoteViewerVersionLower, remoteServerVersionLower, "identity_mismatch"} {
		if slices.Contains(codes, code) {
			return code
		}
	}
	// The rest, such as public_address, say no more over the network than that it failed.
	return cmp.Or(ssh, "network_unreachable")
}
