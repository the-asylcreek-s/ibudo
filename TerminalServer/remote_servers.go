package main

import (
	"context"
	"encoding/hex"
	"math/rand/v2"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

const (
	remoteServerLimit = 64
	remoteAddTimeout  = 25 * time.Second
	remoteProbePeriod = 15 * time.Second
)

// remoteReconnectBudget bounds a run of failed reconnects. It sums attempt and
// backoff time rather than wall time, so time asleep does not use it up.
var remoteReconnectBudget = 10 * time.Minute

type savedRemoteServer struct {
	ID             string `json:"id"`
	ProfileID      string `json:"profileID"`
	DisplayName    string `json:"displayName"`
	InstallationID string `json:"installationID"`
	Color          string `json:"color,omitempty"`
	Disabled       bool   `json:"disabled,omitempty"`
}

type remoteServerEndpoint struct {
	SocketPath string `json:"socketPath"`
	Epoch      string `json:"epoch"`
}

type remoteServerVersion struct {
	Hostname        string `json:"hostname,omitempty"`
	ProtocolVersion int    `json:"protocolVersion,omitempty"`
	Build           string `json:"build,omitempty"`
	DeviceKind      string `json:"deviceKind,omitempty"`
}

type remoteServerReason struct {
	Code string `json:"code"`
}

type remoteServerRow struct {
	savedRemoteServer
	remoteServerVersion
	ProfileLabel string                `json:"profileLabel,omitempty"`
	Target       string                `json:"target,omitempty"`
	Status       string                `json:"status"`
	Reason       *remoteServerReason   `json:"reason,omitempty"`
	Endpoint     *remoteServerEndpoint `json:"endpoint,omitempty"`
}

type remoteServerProbe struct {
	remoteServerVersion
	InstallationID string
	Epoch          string
}

type remoteServerLink struct {
	info       remoteServerProbe
	socketPath string
	exited     <-chan struct{}
	probe      func(context.Context) (remoteServerProbe, string)
	close      func()
}

type remoteServerEntry struct {
	row   remoteServerRow
	retry chan struct{}
	stop  context.CancelFunc
	done  chan struct{}
}

type remoteServerFailure struct {
	code  string
	phase string
}

type remoteServerConnect func(context.Context, sshprofile.Profile) (*remoteServerLink, remoteServerFailure)

type remoteServerAdd struct {
	done    chan struct{}
	row     remoteServerRow
	failure remoteServerFailure
}

type remoteServers struct {
	path         string
	installation string
	loadProfile  func(context.Context, string) (sshprofile.Profile, string)
	connect      remoteServerConnect
	invalidate   func() uint64
	record       func(activity.Event)
	ctx          context.Context
	cancel       context.CancelFunc
	mu           sync.Mutex
	workers      sync.WaitGroup
	entries      []*remoteServerEntry
	adding       map[string]*remoteServerAdd
	unavailable  bool
}

func newRemoteServers(dir, installation string, invalidate func() uint64, record func(activity.Event), loadProfile func(context.Context, string) (sshprofile.Profile, string), connect remoteServerConnect) *remoteServers {
	ctx, cancel := context.WithCancel(context.Background())
	r := &remoteServers{
		path: filepath.Join(dir, "remote-servers.json"), installation: installation, invalidate: invalidate, record: record,
		loadProfile: loadProfile, connect: connect, ctx: ctx, cancel: cancel, adding: make(map[string]*remoteServerAdd),
	}
	saved, err := loadRemoteServers(r.path, installation)
	r.unavailable = err != nil
	r.mu.Lock()
	for _, entry := range saved {
		if entry.Disabled {
			r.entries = append(r.entries, &remoteServerEntry{
				row: remoteServerRow{savedRemoteServer: entry, Status: "off"},
			})
			continue
		}
		r.start(remoteServerRow{savedRemoteServer: entry, Status: "connecting"}, nil)
	}
	r.mu.Unlock()
	return r
}

func (r *remoteServers) close() {
	r.mu.Lock()
	r.cancel()
	r.mu.Unlock()
	r.workers.Wait()
}

func (r *remoteServers) list() ([]remoteServerRow, string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable {
		return nil, "registry_unavailable"
	}
	rows := make([]remoteServerRow, 0, len(r.entries))
	for _, entry := range r.entries {
		rows = append(rows, entry.row)
	}
	return rows, ""
}

func (r *remoteServers) add(ctx context.Context, profileID, displayName string) (remoteServerRow, remoteServerFailure) {
	ctx, cancel := context.WithTimeout(ctx, remoteAddTimeout)
	defer cancel()
	profileID = strings.ToUpper(profileID)
	r.mu.Lock()
	if r.unavailable || r.ctx.Err() != nil {
		r.mu.Unlock()
		return remoteServerRow{}, remoteServerFailure{code: "registry_unavailable"}
	}
	for _, entry := range r.entries {
		if entry.row.ProfileID == profileID {
			row := entry.row
			r.mu.Unlock()
			return row, remoteServerFailure{}
		}
	}
	if pending := r.adding[profileID]; pending != nil {
		r.mu.Unlock()
		select {
		case <-pending.done:
			return pending.row, pending.failure
		case <-ctx.Done():
			return remoteServerRow{}, remoteServerFailure{"ssh_failed", "connect"}
		}
	}
	if len(r.entries)+len(r.adding) >= remoteServerLimit {
		r.mu.Unlock()
		return remoteServerRow{}, remoteServerFailure{code: "registry_unavailable"}
	}
	pending := &remoteServerAdd{done: make(chan struct{})}
	r.adding[profileID] = pending
	r.workers.Add(1)
	r.mu.Unlock()

	defer r.workers.Done()
	stop := context.AfterFunc(r.ctx, cancel)
	defer stop()
	row, failure := r.connectAndSave(ctx, profileID, displayName, pending)
	if failure.code != "" {
		r.mu.Lock()
		r.finishAdd(profileID, pending, row, failure)
		r.mu.Unlock()
	}
	return row, failure
}

func (r *remoteServers) finishAdd(profileID string, pending *remoteServerAdd, row remoteServerRow, failure remoteServerFailure) {
	pending.row, pending.failure = row, failure
	delete(r.adding, profileID)
	close(pending.done)
}

func (r *remoteServers) connectAndSave(ctx context.Context, profileID, displayName string, pending *remoteServerAdd) (remoteServerRow, remoteServerFailure) {
	profile, code := r.loadProfile(ctx, profileID)
	if code != "" {
		return remoteServerRow{}, remoteServerFailure{code, "connect"}
	}
	link, failure := r.connect(ctx, profile)
	if failure.code != "" {
		return remoteServerRow{}, failure
	}
	saved := false
	defer func() {
		if !saved {
			link.close()
		}
	}()
	r.mu.Lock()
	defer r.mu.Unlock()
	if ctx.Err() != nil || r.ctx.Err() != nil {
		return remoteServerRow{}, remoteServerFailure{"ssh_failed", "checkVersion"}
	}
	if link.info.InstallationID == r.installation {
		return remoteServerRow{}, remoteServerFailure{"duplicate_server", "checkVersion"}
	}
	for _, entry := range r.entries {
		if entry.row.InstallationID == link.info.InstallationID {
			return remoteServerRow{}, remoteServerFailure{"duplicate_server", "checkVersion"}
		}
	}
	id, err := hostapi.NewUUID()
	if err != nil {
		return remoteServerRow{}, remoteServerFailure{"registry_unavailable", "checkVersion"}
	}
	if displayName == "" {
		displayName = link.info.Hostname
	}
	row := remoteServerRow{savedRemoteServer: savedRemoteServer{
		ID: id, ProfileID: profileID, DisplayName: displayName,
		InstallationID: link.info.InstallationID, Color: r.nextColor(),
	}}
	row.setProfile(profile)
	row.setConnected(link)
	if saveRemoteServers(r.path, append(r.savedRows(""), row.savedRemoteServer)) != nil {
		return remoteServerRow{}, remoteServerFailure{"registry_unavailable", "checkVersion"}
	}
	r.start(row, link)
	saved = true
	r.invalidate()
	r.finishAdd(profileID, pending, row, remoteServerFailure{})
	return row, remoteServerFailure{}
}

func (r *remoteServers) savedRows(excluding string) []savedRemoteServer {
	rows := make([]savedRemoteServer, 0, len(r.entries))
	for _, entry := range r.entries {
		if entry.row.ID != excluding {
			rows = append(rows, entry.row.savedRemoteServer)
		}
	}
	return rows
}

func (r *remoteServers) retry(id string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable || r.ctx.Err() != nil {
		return "registry_unavailable"
	}
	for _, entry := range r.entries {
		if entry.row.ID == strings.ToUpper(id) && !entry.row.Disabled && entry.row.Status != "connecting" {
			select {
			case entry.retry <- struct{}{}:
			default:
			}
			break
		}
	}
	return ""
}

func (r *remoteServers) setEnabled(id string, enabled bool) string {
	r.mu.Lock()
	if r.unavailable || r.ctx.Err() != nil {
		r.mu.Unlock()
		return "registry_unavailable"
	}
	id = strings.ToUpper(id)
	disabled := !enabled
	for _, entry := range r.entries {
		if entry.row.ID != id {
			continue
		}
		if entry.row.Disabled == disabled {
			var done chan struct{}
			if disabled {
				done = entry.done
			}
			r.mu.Unlock()
			if done != nil {
				<-done
			}
			return ""
		}
		rows := r.savedRows("")
		for i := range rows {
			if rows[i].ID == id {
				rows[i].Disabled = disabled
				break
			}
		}
		if saveRemoteServers(r.path, rows) != nil {
			r.mu.Unlock()
			return "registry_unavailable"
		}
		entry.row.Disabled = disabled
		entry.row.Reason = nil
		entry.row.Endpoint = nil
		if disabled {
			entry.row.Status = "off"
			stop, done := entry.stop, entry.done
			entry.stop = nil
			if stop != nil {
				stop()
			}
			r.invalidate()
			r.mu.Unlock()
			if done != nil {
				<-done
			}
			return ""
		}
		entry.row.Status = "connecting"
		r.launchSupervisor(entry, entry.row, nil)
		r.invalidate()
		r.mu.Unlock()
		return ""
	}
	r.mu.Unlock()
	return "registry_unavailable"
}

func (r *remoteServers) remove(id string) string {
	r.mu.Lock()
	if r.unavailable || r.ctx.Err() != nil {
		r.mu.Unlock()
		return "registry_unavailable"
	}
	for i, entry := range r.entries {
		if entry.row.ID != strings.ToUpper(id) {
			continue
		}
		if saveRemoteServers(r.path, r.savedRows(entry.row.ID)) != nil {
			r.mu.Unlock()
			return "registry_unavailable"
		}
		r.entries = append(r.entries[:i], r.entries[i+1:]...)
		stop, done := entry.stop, entry.done
		entry.stop = nil
		if stop != nil {
			stop()
		}
		r.invalidate()
		r.mu.Unlock()
		if done != nil {
			<-done
		}
		return ""
	}
	r.mu.Unlock()
	return ""
}

// Start is called while holding mu.
func (r *remoteServers) start(row remoteServerRow, link *remoteServerLink) {
	entry := &remoteServerEntry{row: row}
	r.entries = append(r.entries, entry)
	r.launchSupervisor(entry, row, link)
}

// launchSupervisor is called while holding mu.
func (r *remoteServers) launchSupervisor(entry *remoteServerEntry, row remoteServerRow, link *remoteServerLink) {
	prevDone := entry.done
	ctx, cancel := context.WithCancel(r.ctx)
	retry := make(chan struct{}, 1)
	done := make(chan struct{})
	entry.retry = retry
	entry.stop = cancel
	entry.done = done
	r.workers.Add(1)
	go func() {
		defer r.workers.Done()
		defer close(done)
		if prevDone != nil {
			<-prevDone
		}
		r.supervise(ctx, entry, retry, row, link)
	}()
}

func (r *remoteServers) publish(ctx context.Context, entry *remoteServerEntry, row remoteServerRow) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if ctx.Err() == nil {
		if row.Status == "connecting" && entry.retry != nil {
			// A Retry arriving just as a new attempt starts is coalesced into it.
			select {
			case <-entry.retry:
			default:
			}
		}
		// The supervisor keeps its own runtime row across reconnects.
		// Preferences may have changed while the connection was in flight.
		if row.Status == "connected" && entry.row.Color == "" {
			_ = r.saveColor(entry, r.nextColor())
		}
		row.savedRemoteServer = entry.row.savedRemoteServer
		entry.row = row
		r.invalidate()
	}
}

// giveUp turns a server off as the Settings toggle does, so only turning it
// back on reconnects it. The reason goes to activity, not the row.
func (r *remoteServers) giveUp(ctx context.Context, entry *remoteServerEntry, code string) {
	r.mu.Lock()
	if ctx.Err() != nil {
		r.mu.Unlock()
		return
	}
	entry.row.Disabled = true
	entry.row.Status, entry.row.Reason, entry.row.Endpoint = "off", nil, nil
	// A failed save still turns the server off until the next launch.
	_ = saveRemoteServers(r.path, r.savedRows(""))
	entry.stop()
	entry.stop = nil
	r.invalidate()
	row := entry.row
	r.mu.Unlock()
	if r.record == nil {
		return
	}
	id := activity.OwnerEventID("remote_server", r.installation, row.ID, time.Now().UTC().Format(time.RFC3339Nano))
	// Activity derives display text on the server, so the summary carries the explanation.
	event := activity.OwnerEvent(id, id, "ssh", "remote_server.reconnect_gave_up", "failed",
		map[string]any{"display_name": row.DisplayName, "code": code})
	event.DiagnosticCode = "reconnect_gave_up"
	event.Context = activity.Context{HostAlias: activity.Text(row.DisplayName), ScopeType: activity.Text("host"), ScopeID: activity.Text(row.ID)}
	r.record(event)
}

func (r *remoteServers) supervise(ctx context.Context, entry *remoteServerEntry, retry <-chan struct{}, row remoteServerRow, link *remoteServerLink) {
	backoff := time.Second
	var failing time.Duration
	for {
		if ctx.Err() != nil {
			if link != nil {
				link.close()
			}
			return
		}
		code := ""
		if link == nil {
			started := time.Now()
			attempt, cancel := context.WithTimeout(ctx, remoteAddTimeout)
			profile, profileCode := r.loadProfile(attempt, row.ProfileID)
			row.setProfile(profile)
			code = profileCode
			if code == "" {
				var failure remoteServerFailure
				link, failure = r.connect(attempt, profile)
				code = failure.code
				if link != nil && link.info.InstallationID != row.InstallationID {
					link.close()
					link, code = nil, "identity_mismatch"
				}
			}
			cancel()
			if link == nil {
				failing += min(time.Since(started), remoteAddTimeout)
			} else {
				row.setConnected(link)
				r.publish(ctx, entry, row)
			}
		}
		if link != nil {
			failing = 0
			connectedAt := time.Now()
			code = monitorRemoteServer(ctx, retry, link)
			if time.Since(connectedAt) >= 30*time.Second || code == "" {
				backoff = time.Second
			}
			row.Endpoint = nil
			if code == "" {
				row.Status, row.Reason = "connecting", nil
			} else {
				row.Status, row.Reason = "offline", &remoteServerReason{code}
			}
			r.publish(ctx, entry, row)
			link.close()
			link = nil
		} else {
			if failing >= remoteReconnectBudget {
				r.giveUp(ctx, entry, code)
				return
			}
			row.Status, row.Reason = "offline", &remoteServerReason{code}
			r.publish(ctx, entry, row)
		}
		if code != "" {
			delay := min(backoff+rand.N(backoff/10), 30*time.Second)
			timer := time.NewTimer(delay)
			select {
			case <-ctx.Done():
			case <-retry:
				backoff, failing = time.Second, 0
			case <-timer.C:
				backoff = min(2*backoff, 30*time.Second)
				failing += delay
			}
			timer.Stop()
			if ctx.Err() != nil {
				return
			}
			row.Status = "connecting"
			switch code {
			case remoteViewerVersionLower, remoteServerVersionLower:
				// Keep the mismatch visible until the new attempt publishes its result.
			default:
				row.Reason = nil
			}
			r.publish(ctx, entry, row)
		}
	}
}

func monitorRemoteServer(ctx context.Context, retry <-chan struct{}, link *remoteServerLink) string {
	ticker := time.NewTicker(remoteProbePeriod)
	defer ticker.Stop()
	tick := ticker.C
	result := make(chan string, 1)
	var stopProbe context.CancelFunc
	defer func() {
		if stopProbe != nil {
			stopProbe()
			<-result
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return ""
		case <-retry:
			return ""
		case <-link.exited:
			return "connection_lost"
		case <-tick:
			probeCtx, cancel := context.WithCancel(ctx)
			stopProbe = cancel
			tick = nil
			go func() { result <- checkRemoteServer(probeCtx, link) }()
		case code := <-result:
			stopProbe()
			stopProbe = nil
			if code != "" {
				return code
			}
			tick = ticker.C
		}
	}
}

func checkRemoteServer(ctx context.Context, link *remoteServerLink) string {
	info, code := link.probe(ctx)
	if code != "" {
		return code
	}
	if info.InstallationID != link.info.InstallationID {
		return "identity_mismatch"
	}
	if info.Epoch != link.info.Epoch {
		return "connection_lost"
	}
	return ""
}

func (row *remoteServerRow) setConnected(link *remoteServerLink) {
	row.remoteServerVersion = link.info.remoteServerVersion
	row.Status, row.Reason = "connected", nil
	row.Endpoint = &remoteServerEndpoint{link.socketPath, link.info.Epoch}
}

func (row *remoteServerRow) setProfile(profile sshprofile.Profile) {
	row.ProfileLabel, row.Target = profile.DisplayName, profile.Address
}

func validRemoteServerIdentity(id string) bool {
	decoded, err := hex.DecodeString(id)
	return err == nil && len(decoded) == 16 && id == strings.ToLower(id)
}
