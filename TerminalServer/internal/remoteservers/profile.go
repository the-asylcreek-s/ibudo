package remoteservers

import (
	"cmp"
	"context"
	"slices"
	"strings"

	"ibudo-terminal-server/internal/sshprofile"
)

// SetProfile saves an SSH profile for a server, once a connection with it reaches the same Mac.
func (r *Registry) SetProfile(ctx context.Context, id, profileID string) Failure {
	ctx, cancel := context.WithTimeout(ctx, remoteAddTimeout)
	defer cancel()
	profileID = strings.ToUpper(profileID)
	r.mu.Lock()
	entry, failure := r.wantsProfile(id, profileID, "connect")
	if entry == nil {
		r.mu.Unlock()
		return failure
	}
	r.workers.Add(1)
	r.mu.Unlock()
	defer r.workers.Done()
	stop := context.AfterFunc(r.ctx, cancel)
	defer stop()

	profile, link, failure := r.connectProfile(ctx, profileID)
	if failure.Code != "" {
		return failure
	}
	kept := false
	defer func() {
		if !kept {
			link.Close()
		}
	}()
	r.mu.Lock()
	defer r.mu.Unlock()
	if ctx.Err() != nil {
		return Failure{"ssh_failed", "checkVersion"}
	}
	if entry, failure = r.wantsProfile(id, profileID, "checkVersion"); entry == nil {
		return failure
	}
	if link.Info.InstallationID != entry.row.InstallationID {
		return Failure{"identity_mismatch", "checkVersion"}
	}
	kept, failure = r.giveProfile(entry, profileID, profile, link)
	return failure
}

// wantsProfile finds the server to put the profile on. It returns nil without a failure when the
// server has it already. It is called while holding mu.
func (r *Registry) wantsProfile(id, profileID, phase string) (*remoteServerEntry, Failure) {
	entry := r.find(id)
	switch {
	case r.unavailable || r.ctx.Err() != nil || entry == nil:
		return nil, Failure{Code: "registry_unavailable"}
	case entry.row.ProfileID == profileID:
		return nil, Failure{}
	case r.profileUsed(profileID):
		return nil, Failure{"duplicate_server", phase}
	}
	return entry, Failure{}
}

func (r *Registry) profileUsed(profileID string) bool {
	return slices.ContainsFunc(r.entries, func(entry *remoteServerEntry) bool { return entry.row.ProfileID == profileID })
}

func (r *Registry) connectProfile(ctx context.Context, profileID string) (sshprofile.Profile, *Link, Failure) {
	profile, code := r.loadProfile(ctx, profileID)
	if code != "" {
		return profile, nil, Failure{code, "connect"}
	}
	link, failure := r.connect(ctx, profile, "")
	return profile, link, failure
}

// giveProfile saves the profile that link has proved. A server that is off or reached over the
// network goes on as it is. Any other carries on with link, which kept reports. It is called
// while holding mu.
func (r *Registry) giveProfile(entry *remoteServerEntry, profileID string, profile sshprofile.Profile, link *Link) (kept bool, _ Failure) {
	row := entry.row
	row.ProfileID = profileID
	row.setProfile(profile)
	carryOn := !row.offOrOverNetwork()
	if carryOn {
		row.Color = cmp.Or(row.Color, r.nextColor())
		row.setConnected(link)
	}
	if r.save(row.SavedServer) != nil {
		return false, Failure{"registry_unavailable", "checkVersion"}
	}
	if carryOn {
		r.restart(entry, row, link)
	} else {
		entry.row = row
	}
	r.invalidate()
	return carryOn, Failure{}
}

// RemoveProfile leaves a server with its network routes only.
func (r *Registry) RemoveProfile(ctx context.Context, id string) Failure {
	ctx, cancel := context.WithTimeout(ctx, remoteAddTimeout)
	defer cancel()
	var link *Link // over the network, to take over from SSH
	kept := false
	defer func() {
		if link != nil && !kept {
			link.Close()
		}
	}()
	r.mu.Lock()
	defer r.mu.Unlock()
	for {
		entry := r.find(id)
		switch {
		case r.unavailable || r.ctx.Err() != nil || entry == nil:
			return Failure{Code: "registry_unavailable"}
		case entry.row.ProfileID == "":
			return Failure{}
		case entry.row.Network == nil:
			return Failure{Code: "last_route"}
		}
		row := entry.row
		// SSH is given up only once another way to the same run of the server has worked.
		if link == nil && row.Status == "connected" && row.Route == "ssh" {
			current := Probe{Epoch: row.Endpoint.Epoch}
			r.workers.Add(1)
			r.mu.Unlock()
			link = r.reachNetwork(ctx, entry, current)
			r.workers.Done()
			r.mu.Lock()
			if link == nil {
				return Failure{"network_unreachable", "connect"}
			}
			// The server may have changed meanwhile.
			continue
		}
		carryOn := !row.offOrOverNetwork()
		row.ProfileID, row.ProfileLabel, row.Target = "", "", ""
		if carryOn && link != nil {
			row.setConnected(link)
		} else if carryOn {
			row.setConnecting()
		}
		if r.save(row.SavedServer) != nil {
			return Failure{Code: "registry_unavailable"}
		}
		if carryOn {
			// Also ends a try that is using the removed profile.
			r.restart(entry, row, link)
			kept = true
		} else {
			entry.row = row
		}
		r.invalidate()
		return Failure{}
	}
}

// reachNetwork returns a served network link to the same run of the server, or nil.
func (r *Registry) reachNetwork(ctx context.Context, entry *remoteServerEntry, current Probe) *Link {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(r.ctx, cancel)
	defer stop()
	link := r.look(ctx, entry, current, "")
	if link == nil || link.serve().Code != "" {
		return nil
	}
	return link
}
