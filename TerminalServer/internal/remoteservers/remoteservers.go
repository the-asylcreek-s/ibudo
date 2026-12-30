package remoteservers

import (
	"cmp"
	"context"
	"encoding/hex"
	"math/rand/v2"
	"net/netip"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/sshprofile"
)

const (
	remoteServerLimit = 64
	remoteAddTimeout  = 25 * time.Second
	remoteProbePeriod = 15 * time.Second
)

// timing is when the registry tries, retries and looks for better. Tests shorten it.
type timing struct {
	vpnAfter   time.Duration // the head start of the local network when connecting
	firstRetry time.Duration
	look       time.Duration // between looks for a better route
	// A check of a network link that has not answered after this long is raced.
	slowLAN, slowVPN time.Duration
	quiet            time.Duration // unanswered terminal input asks for a check after this long
	// A network address that fails within proven of being taken is left alone for avoid.
	proven, avoid time.Duration
	// budget bounds a run of failed reconnects. It sums attempt and backoff time rather than
	// wall time, so time asleep does not use it up.
	budget time.Duration
}

// slow is how long a check of a route of this kind may go unanswered.
func (t timing) slow(route string) time.Duration {
	if route == "vpn" {
		return t.slowVPN
	}
	return t.slowLAN
}

var defaultTiming = timing{
	vpnAfter: 300 * time.Millisecond, firstRetry: time.Second,
	look: time.Minute, proven: time.Minute, avoid: 5 * time.Minute, budget: 10 * time.Minute,
	slowLAN: time.Second, slowVPN: 2500 * time.Millisecond, quiet: time.Second,
}

// SavedServer is reached either through an SSH profile or over the network.
type SavedServer struct {
	ID             string        `json:"id"`
	ProfileID      string        `json:"profileID,omitempty"`
	DisplayName    string        `json:"displayName"`
	InstallationID string        `json:"installationID"`
	Color          string        `json:"color,omitempty"`
	Disabled       bool          `json:"disabled,omitempty"`
	Network        *SavedNetwork `json:"network,omitempty"`
}

type SavedNetwork struct {
	Key  string `json:"key"` // SHA-256 of the server's public key, base64url
	Port uint16 `json:"port"`
	// Typed is the address given when pairing. It stays when the reported ones replace the rest.
	Typed     string                   `json:"typed,omitempty"`
	Addresses []hostapi.NetworkAddress `json:"addresses,omitempty"` // as the other Mac last reported them
}

type remoteServerEndpoint struct {
	SocketPath string `json:"socketPath"`
	Epoch      string `json:"epoch"`
}

type Version struct {
	Hostname               string `json:"hostname,omitempty"`
	ProtocolVersion        int    `json:"protocolVersion,omitempty"`
	MinimumProtocolVersion int    `json:"minimumProtocolVersion,omitempty"`
	Build                  string `json:"build,omitempty"`
	ServerVersion          string `json:"serverVersion,omitempty"`
	DeviceKind             string `json:"deviceKind,omitempty"`
}

type remoteServerReason struct {
	Code string `json:"code"`
}

type Row struct {
	SavedServer
	Version
	ProfileLabel string                `json:"profileLabel,omitempty"`
	Target       string                `json:"target,omitempty"`
	Status       string                `json:"status"`
	Reason       *remoteServerReason   `json:"reason,omitempty"`
	Endpoint     *remoteServerEndpoint `json:"endpoint,omitempty"`
	Route        string                `json:"route,omitempty"`
	Routes       []RouteState          `json:"routes,omitempty"` // List fills it
	address      string                // the IP a connected network route reached
}

type Probe struct {
	Version
	InstallationID string
	Epoch          string
	Network        *hostapi.NetworkInfo // as this check found it
}

type Link struct {
	Info       Probe
	SocketPath string
	Route      string // "lan" or "vpn"; empty over SSH
	// RemoteSocket is the other Mac's socket path, reused to skip discovery on reconnect.
	RemoteSocket string
	Exited       <-chan struct{}
	Suspect      <-chan struct{} // a reason to check the link at once
	probe        func(context.Context) (Probe, string)
	Close        func()
	// Over the network, the address or name dialled and the IP that answered.
	host, reached string
	rt            *route // over the network, what serve puts behind a socket
	front         *front // of a served link, whose route can change
}

type remoteServerEntry struct {
	row   Row
	retry chan struct{}
	kick  chan struct{}
	stop  context.CancelFunc
	done  chan struct{}
	// By network address. They outlast a reconnect.
	avoided     map[string]time.Time // left alone until then
	unreachable map[string]int       // the attempt to connect in which the last try failed
	attempts    int
}

type Failure struct {
	Code  string
	Phase string
}

type remoteServerConnect func(ctx context.Context, profile sshprofile.Profile, remoteSocket string) (*Link, Failure)

type remoteServerAdd struct {
	done    chan struct{}
	row     Row
	failure Failure
}

type Registry struct {
	path         string
	keysPath     string
	installation string
	self         network.Peer  // this Mac, as it tells a Mac it pairs with
	codes        chan struct{} // holds one add by code at a time
	loadProfile  func(context.Context, string) (sshprofile.Profile, string)
	connect      remoteServerConnect
	dial         networkDial
	timing       timing
	networkUp    func() bool
	tunnelled    func(address string) bool
	invalidate   func() uint64
	record       func(activity.Event)
	ctx          context.Context
	cancel       context.CancelFunc
	mu           sync.Mutex
	workers      sync.WaitGroup
	entries      []*remoteServerEntry
	secrets      map[string]string // of network servers, by installation ID
	adding       map[string]*remoteServerAdd
	unavailable  bool
}

func New(dir string, self network.Peer, invalidate func() uint64, record func(activity.Event), loadProfile func(context.Context, string) (sshprofile.Profile, string), connect remoteServerConnect) *Registry {
	return newRegistry(dir, self.ID, invalidate, record, loadProfile, connect, localNetworkUp, func(r *Registry) { r.self, r.tunnelled = self, tunnelled })
}

// configure runs before any server starts.
func newRegistry(dir, installation string, invalidate func() uint64, record func(activity.Event), loadProfile func(context.Context, string) (sshprofile.Profile, string), connect remoteServerConnect, networkUp func() bool, configure ...func(*Registry)) *Registry {
	ctx, cancel := context.WithCancel(context.Background())
	r := &Registry{
		path: filepath.Join(dir, "remote-servers.json"), keysPath: filepath.Join(dir, keysName), installation: installation, invalidate: invalidate, record: record,
		loadProfile: loadProfile, connect: connect, networkUp: networkUp, tunnelled: func(string) bool { return false }, ctx: ctx, cancel: cancel, adding: make(map[string]*remoteServerAdd),
		codes: make(chan struct{}, 1), timing: defaultTiming,
	}
	r.dial = r.dialDirect
	for _, change := range configure {
		change(r)
	}
	saved, err := Load(r.path, installation)
	r.unavailable = err != nil
	r.secrets = loadKeys(r.keysPath)
	r.mu.Lock()
	for _, entry := range saved {
		if entry.Disabled {
			r.entries = append(r.entries, &remoteServerEntry{
				row: Row{SavedServer: entry, Status: "off"},
			})
			continue
		}
		r.start(Row{SavedServer: entry, Status: "connecting"}, nil)
	}
	r.mu.Unlock()
	return r
}

// Path is for tests.
func (r *Registry) Path() string { return r.path }

func (r *Registry) Close() {
	r.mu.Lock()
	r.cancel()
	r.mu.Unlock()
	r.workers.Wait()
}

func (r *Registry) List() ([]Row, string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable {
		return nil, "registry_unavailable"
	}
	rows := make([]Row, 0, len(r.entries))
	for _, entry := range r.entries {
		row := entry.row
		row.Routes = routes(entry)
		// Any peer may list, and another Mac's addresses are not its business.
		row.Network = nil
		rows = append(rows, row)
	}
	return rows, ""
}

func (r *Registry) Add(ctx context.Context, profileID, displayName string) (Row, Failure) {
	ctx, cancel := context.WithTimeout(ctx, remoteAddTimeout)
	defer cancel()
	profileID = strings.ToUpper(profileID)
	r.mu.Lock()
	if r.unavailable || r.ctx.Err() != nil {
		r.mu.Unlock()
		return Row{}, Failure{Code: "registry_unavailable"}
	}
	for _, entry := range r.entries {
		if entry.row.ProfileID == profileID {
			row := entry.row
			r.mu.Unlock()
			return row, Failure{}
		}
	}
	if pending := r.adding[profileID]; pending != nil {
		r.mu.Unlock()
		select {
		case <-pending.done:
			return pending.row, pending.failure
		case <-ctx.Done():
			return Row{}, Failure{"ssh_failed", "connect"}
		}
	}
	if len(r.entries)+len(r.adding) >= remoteServerLimit {
		r.mu.Unlock()
		return Row{}, Failure{Code: "registry_unavailable"}
	}
	pending := &remoteServerAdd{done: make(chan struct{})}
	r.adding[profileID] = pending
	r.workers.Add(1)
	r.mu.Unlock()

	defer r.workers.Done()
	stop := context.AfterFunc(r.ctx, cancel)
	defer stop()
	row, failure := r.connectAndSave(ctx, profileID, displayName, pending)
	if failure.Code != "" {
		r.mu.Lock()
		r.finishAdd(profileID, pending, row, failure)
		r.mu.Unlock()
	}
	return row, failure
}

func (r *Registry) finishAdd(profileID string, pending *remoteServerAdd, row Row, failure Failure) {
	pending.row, pending.failure = row, failure
	delete(r.adding, profileID)
	close(pending.done)
}

func (r *Registry) connectAndSave(ctx context.Context, profileID, displayName string, pending *remoteServerAdd) (Row, Failure) {
	profile, code := r.loadProfile(ctx, profileID)
	if code != "" {
		return Row{}, Failure{code, "connect"}
	}
	link, failure := r.connect(ctx, profile, "")
	if failure.Code != "" {
		return Row{}, failure
	}
	saved := false
	defer func() {
		if !saved {
			link.Close()
		}
	}()
	r.mu.Lock()
	defer r.mu.Unlock()
	if ctx.Err() != nil || r.ctx.Err() != nil {
		return Row{}, Failure{"ssh_failed", "checkVersion"}
	}
	if link.Info.InstallationID == r.installation {
		return Row{}, Failure{"duplicate_server", "checkVersion"}
	}
	for _, entry := range r.entries {
		if entry.row.InstallationID == link.Info.InstallationID {
			return Row{}, Failure{"duplicate_server", "checkVersion"}
		}
	}
	id, err := hostapi.NewUUID()
	if err != nil {
		return Row{}, Failure{"registry_unavailable", "checkVersion"}
	}
	if displayName == "" {
		displayName = link.Info.Hostname
	}
	row := Row{SavedServer: SavedServer{
		ID: id, ProfileID: profileID, DisplayName: displayName,
		InstallationID: link.Info.InstallationID, Color: r.nextColor(),
	}}
	row.setProfile(profile)
	row.setConnected(link)
	if Save(r.path, append(r.savedRows(""), row.SavedServer)) != nil {
		return Row{}, Failure{"registry_unavailable", "checkVersion"}
	}
	r.start(row, link)
	saved = true
	r.invalidate()
	r.finishAdd(profileID, pending, row, Failure{})
	return row, Failure{}
}

func (r *Registry) savedRows(excluding string) []SavedServer {
	rows := make([]SavedServer, 0, len(r.entries))
	for _, entry := range r.entries {
		if entry.row.ID != excluding {
			rows = append(rows, entry.row.SavedServer)
		}
	}
	return rows
}

// forgetSecret is called while holding mu. A secret left behind does no harm, so a failed save
// is ignored.
func (r *Registry) forgetSecret(installation string) {
	if _, ok := r.secrets[installation]; ok {
		delete(r.secrets, installation)
		_ = saveKeys(r.keysPath, r.secrets)
	}
}

// save writes the saved rows with changed in place of the one with its ID. It is called while
// holding mu.
func (r *Registry) save(changed SavedServer) error {
	rows := r.savedRows("")
	for i := range rows {
		if rows[i].ID == changed.ID {
			rows[i] = changed
		}
	}
	return Save(r.path, rows)
}

func (r *Registry) saved(entry *remoteServerEntry) SavedServer {
	r.mu.Lock()
	defer r.mu.Unlock()
	return entry.row.SavedServer
}

func (r *Registry) Retry(id string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable || r.ctx.Err() != nil {
		return "registry_unavailable"
	}
	for _, entry := range r.entries {
		if entry.row.ID == strings.ToUpper(id) && !entry.row.Disabled && entry.row.Status != "connecting" {
			clear(entry.avoided)
			select {
			case entry.retry <- struct{}{}:
			default:
			}
			break
		}
	}
	return ""
}

// Kick asks every running server to check its link now, or to retry at once
// when it is waiting to reconnect. Off and given-up servers stay off.
func (r *Registry) Kick() string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.unavailable || r.ctx.Err() != nil {
		return "registry_unavailable"
	}
	for _, entry := range r.entries {
		if entry.stop == nil {
			continue
		}
		signal(entry.kick)
	}
	return ""
}

func (r *Registry) SetEnabled(id string, enabled bool) string {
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
		if Save(r.path, rows) != nil {
			r.mu.Unlock()
			return "registry_unavailable"
		}
		entry.row.Disabled = disabled
		entry.row.Reason = nil
		entry.row.Endpoint, entry.row.Route = nil, ""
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

func (r *Registry) Remove(id string) string {
	r.mu.Lock()
	if r.unavailable || r.ctx.Err() != nil {
		r.mu.Unlock()
		return "registry_unavailable"
	}
	for i, entry := range r.entries {
		if entry.row.ID != strings.ToUpper(id) {
			continue
		}
		if Save(r.path, r.savedRows(entry.row.ID)) != nil {
			r.mu.Unlock()
			return "registry_unavailable"
		}
		r.forgetSecret(entry.row.InstallationID)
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
func (r *Registry) start(row Row, link *Link) {
	entry := &remoteServerEntry{row: row}
	r.entries = append(r.entries, entry)
	r.launchSupervisor(entry, row, link)
}

// restart stops the supervisor, publishes row and carries on with link, if there is one. It is
// called while holding mu.
func (r *Registry) restart(entry *remoteServerEntry, row Row, link *Link) {
	if entry.stop != nil {
		entry.stop()
	}
	entry.row = row
	r.launchSupervisor(entry, row, link)
}

// launchSupervisor is called while holding mu.
func (r *Registry) launchSupervisor(entry *remoteServerEntry, row Row, link *Link) {
	entry.avoided, entry.unreachable = make(map[string]time.Time), make(map[string]int)
	prevDone := entry.done
	ctx, cancel := context.WithCancel(r.ctx)
	retry := make(chan struct{}, 1)
	kick := make(chan struct{}, 1)
	done := make(chan struct{})
	entry.retry = retry
	entry.kick = kick
	entry.stop = cancel
	entry.done = done
	r.workers.Add(1)
	go func() {
		defer r.workers.Done()
		defer close(done)
		if prevDone != nil {
			<-prevDone
		}
		r.supervise(ctx, entry, retry, kick, row, link)
	}()
}

func (r *Registry) publish(ctx context.Context, entry *remoteServerEntry, row Row) {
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
		row.SavedServer = entry.row.SavedServer
		entry.row = row
		r.invalidate()
	}
}

// giveUp turns a server off as the Settings toggle does, so only turning it
// back on reconnects it. The reason goes to activity, not the row.
func (r *Registry) giveUp(ctx context.Context, entry *remoteServerEntry, code string) {
	r.mu.Lock()
	if ctx.Err() != nil {
		r.mu.Unlock()
		return
	}
	entry.row.Disabled = true
	entry.row.Status, entry.row.Reason = "off", nil
	entry.row.Endpoint, entry.row.Route = nil, ""
	// A failed save still turns the server off until the next launch.
	_ = Save(r.path, r.savedRows(""))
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

func (r *Registry) supervise(ctx context.Context, entry *remoteServerEntry, retry <-chan struct{}, kick chan struct{}, row Row, link *Link) {
	backoff := r.timing.firstRetry
	var failing time.Duration
	var remoteSocket, epoch string
	for {
		if ctx.Err() != nil {
			if link != nil {
				link.Close()
			}
			return
		}
		code := ""
		if link == nil {
			started := time.Now()
			attempt, cancel := context.WithTimeout(ctx, remoteAddTimeout)
			// The saved row can change while this runs, so it is read again when it matters.
			row.SavedServer = r.saved(entry)
			var kicked bool
			link, code, kicked = r.open(attempt, entry, kick, &row, remoteSocket)
			cancel()
			if kicked {
				backoff = r.timing.firstRetry
				if link != nil {
					signal(kick) // to have it checked again
				}
			}
			if link == nil {
				if code == "identity_mismatch" {
					remoteSocket = ""
				}
				// Time spent offline says nothing about the other Mac, so it does not count.
				if r.networkUp() {
					failing += min(time.Since(started), remoteAddTimeout)
				}
			} else {
				row.setConnected(link)
				r.publish(ctx, entry, row)
			}
		}
		if link != nil {
			failing = 0
			remoteSocket = link.RemoteSocket
			if epoch != "" && epoch != link.Info.Epoch {
				// The last link ended because the other server did, not because of its address.
				r.mu.Lock()
				clear(entry.avoided)
				r.mu.Unlock()
			}
			epoch = link.Info.Epoch
			connectedAt := time.Now()
			r.learn(ctx, entry, link.Info.Network)
			code = r.monitor(ctx, entry, &row, retry, kick, link)
			if time.Since(connectedAt) >= 30*time.Second || code == "" {
				backoff = r.timing.firstRetry
			}
			row.Endpoint, row.Route = nil, ""
			if code == "" {
				row.Status, row.Reason = "connecting", nil
			} else {
				row.Status, row.Reason = "offline", &remoteServerReason{code}
			}
			r.publish(ctx, entry, row)
			link.Close()
			link = nil
		} else {
			// A Mac reached over the network comes and goes, so it is never turned off.
			if failing >= r.timing.budget && row.Network == nil {
				r.giveUp(ctx, entry, code)
				return
			}
			row.Status, row.Reason = "offline", &remoteServerReason{code}
			r.publish(ctx, entry, row)
		}
		if code != "" {
			delay := min(backoff+rand.N(backoff/10), 30*time.Second)
			timer := time.NewTimer(delay)
			expired, kicked := timer.C, kick
			// A Mac that no longer accepts this one waits for the user: Retry, turning it off
			// and on, or adding it again.
			if code == "not_paired" {
				expired, kicked = nil, nil
			}
			select {
			case <-ctx.Done():
			case <-retry:
				backoff, failing = r.timing.firstRetry, 0
			case <-kicked:
				backoff = r.timing.firstRetry
			case <-expired:
				backoff = min(2*backoff, 30*time.Second)
				if r.networkUp() {
					failing += delay
				}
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

func (r *Registry) secret(installation string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.secrets[installation]
}

func (row *Row) setConnected(link *Link) {
	row.Version = link.Info.Version
	row.Status, row.Reason = "connected", nil
	row.Endpoint = &remoteServerEndpoint{link.SocketPath, link.Info.Epoch}
	row.Route, row.address = cmp.Or(link.Route, "ssh"), link.reached
	// The other Mac lists only IPv4, so its name is easier to recognise than an IPv6 address.
	if ip, err := netip.ParseAddr(link.reached); err == nil && ip.Is6() {
		row.address = link.host
	}
}

func (row *Row) setConnecting() {
	row.Status, row.Reason, row.Endpoint, row.Route = "connecting", nil, nil, ""
}

func (row *Row) setProfile(profile sshprofile.Profile) {
	row.ProfileLabel, row.Target = profile.DisplayName, profile.Address
}

func validRemoteServerIdentity(id string) bool {
	decoded, err := hex.DecodeString(id)
	return err == nil && len(decoded) == 16 && id == strings.ToLower(id)
}
