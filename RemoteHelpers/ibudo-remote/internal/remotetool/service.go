package remotetool

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"ibudo-remote/foreground"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/procinfo"
	"os"
	"reflect"
	"sort"
	"sync"
	"time"
)

const Lifetime = 15 * time.Second

type entry struct {
	registration        Registration
	socketPath          string
	rpcPath             string
	clientID            string
	processID           int
	foregroundProcessID int
	foreground          bool
	sequence            uint64
	expires             time.Time
	// owned entries are produced by the helper itself (RegisterOwned), not by a tool's own
	// heartbeats, so they never expire; their producer removes them with Unregister.
	owned   bool
	closeFn func() // runs once when the entry is removed; must not block or call the Service
	anchor  tmuxAnchor
}

// tmuxAnchor is the pane a discovered tmux client shows: where an owner can reach the tool.
type tmuxAnchor struct {
	panePID int
	paneTTY string
	paneID  string
	command string // pane_current_command; a change tells observers a program started or ended
}

// TmuxPane is the active pane of a discovered tmux client.
type TmuxPane struct {
	ClientTTY string
	PaneID    string
	PID       int // the pane's own process, usually its shell
	TTY       string
	Command   string // pane_current_command
}

func (a tmuxAnchor) pane(clientTTY string) TmuxPane {
	return TmuxPane{ClientTTY: clientTTY, PaneID: a.paneID, PID: a.panePID, TTY: a.paneTTY, Command: a.command}
}

type Service struct {
	mu                sync.Mutex
	address           SessionAddress
	channel           remotecwd.Channel
	configured        bool
	entries           map[string]*entry
	generations       map[string]uint64
	generation        uint64
	revision          uint64
	lastSnapshot      Snapshot
	enqueue           func(Snapshot) bool
	now               func() time.Time
	done              chan struct{}
	closeOnce         sync.Once
	forwardComment    func(Request) (any, error)
	forwardOpen       func(Request) (any, error)
	tmuxNotifications *tmuxNotifications
	expiryTimer       *time.Timer
	retryTimer        *time.Timer // redelivers lastSnapshot after the sink refused it
	retryDelay        time.Duration
	retryArmed        bool
	pending           bool // the sink has not yet accepted lastSnapshot
	foreground        foreground.Tracker
	closeHooks        []func()
	tmuxPaneHook      func(TmuxPane, bool)
	// hostActionForTesting, when set, replaces the unlocked checks and action of HostAction.
	hostActionForTesting func(entry, Request) error
}

func New(enqueue func(Snapshot) bool) *Service {
	return &Service{entries: map[string]*entry{}, generations: map[string]uint64{}, enqueue: enqueue, now: time.Now, retryDelay: defaultRetryDelay, done: make(chan struct{})}
}

// Foreground is where this service's pane foreground job is reported and where tool
// discoverers register.
func (s *Service) Foreground() *foreground.Tracker { return &s.foreground }

// scheduleExpiry arms one timer for the earliest registration expiry, so an idle
// service holds no ticker. Requires s.mu.
func (s *Service) scheduleExpiry() {
	if s.expiryTimer != nil {
		s.expiryTimer.Stop()
		s.expiryTimer = nil
	}
	var earliest time.Time
	for _, e := range s.entries {
		if !e.owned && (earliest.IsZero() || e.expires.Before(earliest)) {
			earliest = e.expires
		}
	}
	select {
	case <-s.done:
		return
	default:
	}
	if earliest.IsZero() {
		return
	}
	s.expiryTimer = time.AfterFunc(max(earliest.Sub(s.now()), 50*time.Millisecond), func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		select {
		case <-s.done:
			return
		default:
		}
		s.expire()
		s.scheduleExpiry()
	})
}
func (s *Service) Configure(c Configuration) error {
	derived, err := DeriveChannel(c.Channel)
	if err != nil {
		return err
	}
	channel, err := remotecwd.ParseChannel(derived)
	if err != nil || !validSession(c.Address) {
		return errors.New("invalid_configuration")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.address = c.Address
	s.channel = channel
	s.configured = true
	s.clearEntries()
	s.generations = map[string]uint64{}
	s.publish()
	return nil
}
func (s *Service) Close() {
	s.closeOnce.Do(func() {
		close(s.done)
		s.mu.Lock()
		s.configured = false
		s.clearEntries()
		s.pending = false
		if s.retryTimer != nil {
			s.retryTimer.Stop()
		}
		hooks := s.closeHooks
		s.closeHooks = nil
		s.mu.Unlock()
		for _, hook := range hooks {
			hook()
		}
	})
}

// OnClose runs hook once, after the service has closed and dropped its entries, without the
// service lock held. A hook added to a closed service runs at once.
func (s *Service) OnClose(hook func()) {
	s.mu.Lock()
	select {
	case <-s.done: // Close closes done before it takes the lock, so it cannot collect this hook
		s.mu.Unlock()
		hook()
	default:
		s.closeHooks = append(s.closeHooks, hook)
		s.mu.Unlock()
	}
}

// OnTmuxPane sets the one observer of discovered tmux clients' active panes. It is called with
// present true when a client's pane, or the command running in it, changes (and once for each
// client already known), and with present false when the helper stops following the client. It
// runs without the service lock, but on the discoverer's goroutine, so it must not block.
func (s *Service) OnTmuxPane(hook func(pane TmuxPane, present bool)) {
	s.mu.Lock()
	s.tmuxPaneHook = hook
	var known []TmuxPane
	for _, e := range s.entries {
		if e.owned && e.registration.Address.ToolKind == "tmux" && e.anchor.panePID > 0 {
			known = append(known, e.anchor.pane(e.clientID))
		}
	}
	s.mu.Unlock()
	for _, pane := range known {
		hook(pane, true)
	}
}

func (s *Service) notifyTmuxPane(pane TmuxPane, present bool) {
	s.mu.Lock()
	hook := s.tmuxPaneHook
	s.mu.Unlock()
	if hook != nil {
		hook(pane, present)
	}
}

// TmuxAnchor reports the pane the discovered tmux client on clientTTY shows.
func (s *Service) TmuxAnchor(clientTTY string) (panePID int, paneTTY string, ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, e := range s.entries {
		if e.owned && e.registration.Address.ToolKind == "tmux" && e.clientID == clientTTY && e.anchor.panePID > 0 {
			return e.anchor.panePID, e.anchor.paneTTY, true
		}
	}
	return 0, "", false
}
func token() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return ""
	}
	return hex.EncodeToString(b)
}
func (s *Service) publish() Snapshot {
	s.revision++
	v := Snapshot{Method: "tool.snapshot", Address: s.address, Revision: s.revision, Registrations: []Registration{}}
	tmuxCandidates := []*entry{}
	for _, e := range s.entries {
		if e.registration.Address.ToolKind == "tmux" {
			tmuxCandidates = append(tmuxCandidates, e)
		}
	}
	currentPane := ""
	if len(tmuxCandidates) == 1 {
		currentPane = tmuxCandidates[0].registration.Tmux.PaneID
	}
	nvimCandidates := []*entry{}
	for _, e := range s.entries {
		if e.registration.Address.ToolKind == "nvim" && (e.registration.TmuxPaneID == "" || e.registration.TmuxPaneID == currentPane) {
			if e.foreground {
				nvimCandidates = append(nvimCandidates, e)
			}
		}
	}
	for _, e := range s.entries {
		reg := e.registration
		reg.IsCurrent = (len(tmuxCandidates) == 1 && e == tmuxCandidates[0]) || (len(nvimCandidates) == 1 && e == nvimCandidates[0])
		v.Registrations = append(v.Registrations, reg)
	}
	sort.Slice(v.Registrations, func(i, j int) bool {
		return v.Registrations[i].RegistrationGeneration < v.Registrations[j].RegistrationGeneration
	})
	s.lastSnapshot = v
	s.deliver()
	s.scheduleExpiry()
	return v
}

// defaultRetryDelay is how long a refused snapshot waits before the next delivery attempt.
const defaultRetryDelay = 250 * time.Millisecond

// deliver hands lastSnapshot to the sink. A refusal keeps the entries and retries the latest
// snapshot until the sink accepts one, so the observer converges once its queue drains. Requires s.mu.
func (s *Service) deliver() {
	if s.enqueue == nil {
		return
	}
	if s.enqueue(s.lastSnapshot) {
		s.pending = false
		s.retryArmed = false
		if s.retryTimer != nil {
			s.retryTimer.Stop()
		}
		return
	}
	s.pending = true
	s.armRetry()
}

// armRetry schedules one redelivery unless one is already scheduled. Requires s.mu.
func (s *Service) armRetry() {
	select {
	case <-s.done:
		return
	default:
	}
	if s.retryArmed {
		return
	}
	s.retryArmed = true
	if s.retryTimer == nil {
		s.retryTimer = time.AfterFunc(s.retryDelay, s.redeliver)
	} else {
		s.retryTimer.Reset(s.retryDelay)
	}
}

func (s *Service) redeliver() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.retryArmed = false
	select {
	case <-s.done:
		return
	default:
	}
	if s.pending {
		s.deliver()
	}
}
func (s *Service) expire() {
	changed := false
	for id, e := range s.entries {
		if !e.owned && !s.now().Before(e.expires) {
			s.removeEntry(id)
			changed = true
		}
	}
	if changed {
		s.publish()
	}
}

// Observation preserves the revision published by the tool engine.
func (s *Service) Observation() (Snapshot, time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.configured {
		return Snapshot{}, time.Time{}
	}
	s.expire()
	var until time.Time
	for _, entry := range s.entries {
		expires := entry.expires
		if entry.owned { // no heartbeat renews these; the observer needs remaining time > 0
			expires = s.now().Add(Lifetime)
		}
		if until.IsZero() || expires.Before(until) {
			until = expires
		}
	}
	return s.lastSnapshot, until
}

func (s *Service) Current() Snapshot {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expire()
	return s.publish()
}
func (s *Service) Apply(r Request) (any, error) {
	if IsEditorRequest(r.Method) {
		return s.forwardEditorRequest(r)
	}
	if r.Comment != nil {
		return nil, errors.New("invalid_tool_message")
	}
	pid := r.ProcessID
	uiPID := r.ForegroundProcessID
	if r.Method != "tool.register" {
		s.mu.Lock()
		if e := s.entries[r.RegistrationID]; e != nil && e.registration.CapabilityID == r.CapabilityID {
			pid = e.processID
			if r.Method != "tool.context.update" {
				uiPID = e.foregroundProcessID
			}
		}
		s.mu.Unlock()
	}
	foreground := false
	if pid > 0 {
		foreground = processForeground(pid, uiPID)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expire()
	if !s.configured || r.Address.SessionAddress != s.address || !validAddress(r.Address) {
		return nil, errors.New("stale_tool_identity")
	}
	if r.Method == "tool.register" {
		return s.register(r, foreground, false, nil)
	}
	if r.ForegroundProcessID < 0 || r.ForegroundProcessID > 2147483647 || (r.Method != "tool.context.update" && r.ForegroundProcessID != 0) {
		return nil, errors.New("invalid_tool_message")
	}
	if r.Method != "tool.context.update" && r.Method != "tool.heartbeat" && r.Method != "tool.unregister" && r.Method != "context.current" {
		return nil, errors.New("unsupported_method")
	}
	if r.ProcessID != 0 || r.TmuxPaneID != "" || r.ClientID != "" || r.SocketPath != "" || r.RPCPath != "" || r.TargetID != "" || r.TargetKind != "" || r.AbsoluteRemotePath != "" || r.OpenMode != "" {
		return nil, errors.New("invalid_tool_message")
	}
	e := s.entries[r.RegistrationID]
	if e == nil || e.registration.Address != r.Address || e.registration.CapabilityID != r.CapabilityID || e.registration.RegistrationGeneration != r.RegistrationGeneration || r.Sequence != e.sequence+1 {
		return nil, errors.New("stale_tool_identity")
	}
	if r.Method != "tool.context.update" && (r.CWD != nil || r.Tmux != nil || r.CurrentFile != nil || len(r.Buffers) > 0) {
		return nil, errors.New("invalid_tool_message")
	}
	if r.Method == "tool.context.update" {
		if err := validateContext(r); err != nil {
			return nil, err
		}
		candidate := e.registration
		candidate.CWD = r.CWD
		candidate.Tmux = r.Tmux
		candidate.CurrentFile = r.CurrentFile
		candidate.Buffers = r.Buffers
		if candidate.Buffers == nil {
			candidate.Buffers = []string{}
		}
		if !s.fits(candidate, e.registration.RegistrationID) {
			return nil, errors.New("snapshot_limit")
		}
		e.registration.CWD = r.CWD
		e.registration.Tmux = r.Tmux
		e.registration.CurrentFile = r.CurrentFile
		e.registration.Buffers = candidate.Buffers
	}
	e.foreground = foreground
	if r.Method == "tool.context.update" {
		e.foregroundProcessID = uiPID
	}
	e.sequence = r.Sequence
	e.expires = s.now().Add(Lifetime)
	if r.Method == "tool.unregister" {
		s.removeEntry(r.RegistrationID)
	}
	snapshot := s.publish()
	if r.Method == "context.current" {
		return snapshot, nil
	}
	return map[string]string{"status": "ok"}, nil
}

// clearEntries drops every entry and runs their close functions. Requires s.mu.
func (s *Service) clearEntries() {
	for _, e := range s.entries {
		s.closeEntry(e)
	}
	s.entries = map[string]*entry{}
}

// removeEntry drops one entry. Requires s.mu.
func (s *Service) removeEntry(id string) {
	if e := s.entries[id]; e != nil {
		delete(s.entries, id)
		s.closeEntry(e)
	}
}

func (s *Service) closeEntry(e *entry) {
	if e.closeFn != nil {
		e.closeFn()
		e.closeFn = nil
	}
}

// RegisterOwned registers a tool the helper discovered itself. It takes the same tool.register
// fields as Apply (Address, context, and the tool's own SocketPath/ClientID or RPCPath/ProcessID)
// and returns the Registration whose RegistrationID later calls use. The entry lives until
// Unregister, Configure or Close; ToolGeneration must keep rising per tool instance. closeFn,
// if set, runs once when the entry is removed, whatever the reason, and must not block or call
// the Service.
func (s *Service) RegisterOwned(r Request, closeFn func()) (Registration, error) {
	return s.registerOwned(r, closeFn, tmuxAnchor{})
}

func (s *Service) registerOwned(r Request, closeFn func(), anchor tmuxAnchor) (Registration, error) {
	foreground := r.ProcessID > 0 && processForeground(r.ProcessID, r.ForegroundProcessID)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expire()
	if !s.configured || r.Address.SessionAddress != s.address || !validAddress(r.Address) {
		return Registration{}, errors.New("stale_tool_identity")
	}
	v, err := s.register(r, foreground, true, closeFn)
	if err != nil {
		return Registration{}, err
	}
	reg := v.(Registration)
	s.entries[reg.RegistrationID].anchor = anchor
	return reg, nil
}

// Session is the address a registration must carry, with ok false while unconfigured.
func (s *Service) Session() (SessionAddress, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.address, s.configured
}

// UpdateOwned replaces the context (CWD, Tmux, CurrentFile, Buffers) and foreground state of an
// owned entry. Only those fields and ForegroundProcessID of r are read; identity stays as registered.
func (s *Service) UpdateOwned(id string, r Request) error {
	return s.updateOwned(id, r, nil)
}

func (s *Service) updateOwned(id string, r Request, anchor *tmuxAnchor) error {
	s.mu.Lock()
	e := s.entries[id]
	if e == nil || !e.owned {
		s.mu.Unlock()
		return errors.New("stale_tool_identity")
	}
	pid := e.processID
	s.mu.Unlock()
	foreground := pid > 0 && processForeground(pid, r.ForegroundProcessID)

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.entries[id] != e {
		return errors.New("stale_tool_identity")
	}
	r.Address = e.registration.Address
	if err := validateContext(r); err != nil {
		return err
	}
	candidate := e.registration
	candidate.CWD, candidate.Tmux, candidate.CurrentFile, candidate.Buffers = r.CWD, r.Tmux, r.CurrentFile, r.Buffers
	if candidate.Buffers == nil {
		candidate.Buffers = []string{}
	}
	if !s.fits(candidate, id) {
		return errors.New("snapshot_limit")
	}
	changed := !reflect.DeepEqual(e.registration, candidate) || e.foreground != foreground || e.foregroundProcessID != r.ForegroundProcessID
	e.registration = candidate
	e.foreground = foreground
	e.foregroundProcessID = r.ForegroundProcessID
	if anchor != nil {
		e.anchor = *anchor
	}
	if changed { // an anchor-only update, such as a new pane command, is not news to the app
		s.publish()
	}
	return nil
}

// Unregister removes an owned entry, if it is still there, and publishes the change.
func (s *Service) Unregister(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := s.entries[id]; e != nil && e.owned {
		s.removeEntry(id)
		s.publish()
	}
}

func (s *Service) register(r Request, foreground, owned bool, closeFn func()) (any, error) {
	if r.RegistrationID != "" || r.CapabilityID != "" || r.RegistrationGeneration != 0 || r.Sequence != 0 || r.TargetID != "" || r.TargetKind != "" || r.AbsoluteRemotePath != "" || r.OpenMode != "" {
		return nil, errors.New("invalid_tool_message")
	}
	if err := validateContext(r); err != nil {
		return nil, err
	}
	if r.Address.ToolKind == "tmux" {
		if r.ProcessID != 0 || r.ForegroundProcessID != 0 || r.TmuxPaneID != "" {
			return nil, errors.New("invalid_tool_message")
		}
		if !validPath(r.SocketPath) || !validPath(r.ClientID) || r.RPCPath != "" {
			return nil, errors.New("invalid_tool_message")
		}
	} else {
		if !validPath(r.RPCPath) || r.SocketPath != "" || r.ClientID != "" || r.ProcessID <= 0 || r.ProcessID > 2147483647 || r.ForegroundProcessID < 0 || r.ForegroundProcessID > 2147483647 || (r.TmuxPaneID != "" && !validID(r.TmuxPaneID, '%')) {
			return nil, errors.New("invalid_tool_message")
		}
	}
	var takeover []string
	if r.Address.ToolKind == "tmux" {
		for id, existing := range s.entries {
			if existing.registration.Address.ToolKind == "tmux" && existing.socketPath == r.SocketPath && existing.clientID == r.ClientID && existing.registration.Address.ToolInstanceID != r.Address.ToolInstanceID {
				if !owned || existing.owned {
					return nil, errors.New("duplicate_tool_owner")
				}
				takeover = append(takeover, id) // the helper saw this client itself; the plugin's entry yields
			}
		}
	}
	if r.Address.ToolKind == "nvim" {
		for id, existing := range s.entries {
			if existing.registration.Address.ToolKind == "nvim" && existing.rpcPath == r.RPCPath && existing.processID == r.ProcessID && existing.registration.Address.ToolInstanceID != r.Address.ToolInstanceID {
				if existing.owned {
					return nil, errors.New("duplicate_tool_owner")
				}
				if owned {
					takeover = append(takeover, id) // the helper found this Neovim itself; the plugin's entry yields
				}
			}
		}
	}
	key := r.Address.ToolKind + ":" + r.Address.ToolInstanceID
	if r.Address.ToolGeneration <= s.generations[key] || len(s.generations) >= 1024 || len(s.entries) >= 16 {
		return nil, errors.New("registration_limit")
	}
	replacingID := ""
	for id, e := range s.entries {
		if e.registration.Address.ToolKind == r.Address.ToolKind && e.registration.Address.ToolInstanceID == r.Address.ToolInstanceID {
			replacingID = id
		}
	}
	id, capability := token(), token()
	if id == "" || capability == "" {
		return nil, errors.New("unavailable")
	}
	s.generation++
	caps := []string{"nvim.open"}
	if r.Address.ToolKind == "tmux" {
		caps = []string{"tmux.select"}
	}
	reg := Registration{TmuxPaneID: r.TmuxPaneID, Address: r.Address, RegistrationID: id, RegistrationGeneration: s.generation, CapabilityID: capability, CWD: r.CWD, Tmux: r.Tmux, CurrentFile: r.CurrentFile, Buffers: r.Buffers, Capabilities: caps}
	if reg.Buffers == nil {
		reg.Buffers = []string{}
	}
	if !s.fits(reg, replacingID) {
		return nil, errors.New("snapshot_limit")
	}
	if replacingID != "" {
		s.removeEntry(replacingID)
	}
	for _, taken := range takeover {
		s.removeEntry(taken)
	}
	s.entries[id] = &entry{registration: reg, socketPath: r.SocketPath, rpcPath: r.RPCPath, clientID: r.ClientID, processID: r.ProcessID, foregroundProcessID: r.ForegroundProcessID, foreground: foreground, expires: s.now().Add(Lifetime), owned: owned, closeFn: closeFn}
	s.generations[key] = r.Address.ToolGeneration
	s.publish()
	return reg, nil
}
func validateContext(r Request) error {
	if r.Tmux != nil && r.Tmux.Targets == nil {
		r.Tmux.Targets = []Target{}
	}
	if r.CWD != nil && !validPath(*r.CWD) || r.CurrentFile != nil && (!validPath(*r.CurrentFile) || *r.CurrentFile == "/") || len(r.Buffers) > 16 {
		return errors.New("invalid_remote_path")
	}
	for _, p := range r.Buffers {
		if !validPath(p) || p == "/" {
			return errors.New("invalid_remote_path")
		}
	}
	if r.Address.ToolKind == "tmux" {
		if !validTmux(r.Tmux) || r.CurrentFile != nil || len(r.Buffers) > 0 || len(r.Tmux.Targets) > 64 {
			return errors.New("invalid_tool_message")
		}
		for _, t := range r.Tmux.Targets {
			prefix := byte(0)
			switch t.Kind {
			case "session":
				prefix = '$'
			case "window":
				prefix = '@'
			case "pane":
				prefix = '%'
			}
			if prefix == 0 || !validID(t.ID, prefix) || (!text(t.Name) || (t.Subtitle != "" && !text(t.Subtitle))) {
				return errors.New("invalid_tool_message")
			}
		}
	} else if r.Tmux != nil {
		return errors.New("invalid_tool_message")
	}
	return nil
}

func (s *Service) fits(candidate Registration, replacing string) bool {
	registrations := []Registration{candidate}
	for id, e := range s.entries {
		if id != replacing {
			registrations = append(registrations, e.registration)
		}
	}
	data, err := json.Marshal(Snapshot{Method: "tool.snapshot", Address: s.address, Revision: s.revision + 1, Registrations: registrations})
	return err == nil && len(data) <= MaximumSnapshotBytes
}

// observeProcesses reads each process from the kernel. A process that does not exist is absent from the result.
func observeProcesses(pids []int) map[int]procinfo.Info {
	processes := make(map[int]procinfo.Info, len(pids))
	for _, pid := range pids {
		if info, err := procinfo.Read(pid); err == nil {
			processes[pid] = info
		}
	}
	return processes
}

func processForeground(corePID, uiPID int) bool {
	return foregroundProcessPID(corePID, uiPID) != 0
}

// Canonical Neovim's detached core can delegate its foreground TTY to its parent UI.
func foregroundProcessPID(corePID, uiPID int) int {
	if corePID <= 0 || corePID > 2147483647 || uiPID < 0 || uiPID > 2147483647 {
		return 0
	}
	pids := []int{corePID}
	if uiPID > 0 && uiPID != corePID {
		pids = append(pids, uiPID)
	}
	processes := observeProcesses(pids)
	core, ok := processes[corePID]
	if !ok || core.EUID != os.Geteuid() {
		return 0
	}
	if core.Foreground() {
		return corePID
	}
	ui, ok := processes[uiPID]
	if ok && uiPID != corePID && core.PPID == uiPID && ui.EUID == os.Geteuid() && ui.Foreground() {
		return uiPID
	}
	return 0
}
