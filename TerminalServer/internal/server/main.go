package server

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"math"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"reflect"
	"runtime/debug"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
	"unsafe"

	"github.com/creack/pty"
	"ibudo-remote/hosttools"
	"ibudo-remote/terminalnotification"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/files"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/vt"
)

type workspacePaneIdentity struct {
	WorkspaceID    string `json:"workspaceID"`
	WorkspaceTabID string `json:"workspaceTabID"`
	PaneID         string `json:"paneID"`
	PaneIndex      int    `json:"paneIndex"`
}

type request struct {
	Managed              *managedTerminalReference `json:"managed,omitempty"`
	Service              *hostapi.Request          `json:"service,omitempty"`
	Target               *relayTarget              `json:"target,omitempty"`
	Op                   string                    `json:"op"`
	Backend              string                    `json:"backend"`
	TerminalID           string                    `json:"terminalID"`
	Data                 []byte                    `json:"data"`
	Cols                 int                       `json:"cols"`
	Rows                 int                       `json:"rows"`
	CWD                  string                    `json:"cwd"`
	Environment          map[string]string         `json:"environment"`
	EnvironmentOverrides map[string]string         `json:"environmentOverrides,omitempty"`
	PaneIdentity         *workspacePaneIdentity    `json:"paneIdentity,omitempty"`
	Command              *launchCommand            `json:"command"`
	// Appearance is the viewer's resolved theme. Only the size owner's reaches the emulator.
	Appearance *vt.Appearance `json:"appearance"`
	// ScrollbackLimit is Ghostty's scrollback-limit in bytes, applied on creation.
	ScrollbackLimit *uint64 `json:"scrollbackLimit"`
	// ScrollbackLimitLines is Ghostty's scrollback-limit-lines, applied on
	// creation; omitted means no line limit.
	ScrollbackLimitLines *uint64 `json:"scrollbackLimitLines"`
	Recreate             bool    `json:"recreate,omitempty"`
	HostDefaults         bool    `json:"hostDefaults,omitempty"`
	Claim                bool    `json:"claim,omitempty"`
	ResizeSnapshotID     string  `json:"resizeSnapshotID,omitempty"`
	// OutputSequence is the sequence of the last output the viewer fed to its
	// parser before it resized locally. A resize without it always gets a repair.
	OutputSequence *uint64 `json:"outputSequence,omitempty"`
	// CellWidth and CellHeight are the viewer's cell size in pixels, for pixel size reports.
	CellWidth  int `json:"cellWidth"`
	CellHeight int `json:"cellHeight"`

	InputID string `json:"inputID,omitempty"`
	// CatchUp allows a snapshot in place of old output. A script that reads the output leaves it out.
	CatchUp bool `json:"catchUp,omitempty"`
}
type event struct {
	// MinimumProtocolVersion is the oldest terminal protocol the server still speaks.
	MinimumProtocolVersion int `json:"minimumProtocolVersion,omitempty"`

	ProtocolVersion    int         `json:"protocolVersion,omitempty"`
	Type               string      `json:"type"`
	Data               []byte      `json:"data,omitempty"`
	TerminalID         string      `json:"terminalID,omitempty"`
	Backend            string      `json:"backend,omitempty"`
	PID                int         `json:"pid,omitempty"`
	ServerPID          int         `json:"serverPID,omitempty"`
	ServerID           string      `json:"serverID,omitempty"`
	Build              string      `json:"build,omitempty"`
	ServerVersion      string      `json:"serverVersion,omitempty"`
	ServerOwnedStorage bool        `json:"serverOwnedStorage,omitempty"`
	Replaced           bool        `json:"replaced,omitempty"`
	Sequence           uint64      `json:"sequence"`
	Cols               int         `json:"cols,omitempty"`
	Rows               int         `json:"rows,omitempty"`
	SizeOwner          *bool       `json:"sizeOwner,omitempty"`
	Code               string      `json:"code,omitempty"`
	Message            string      `json:"message,omitempty"`
	Busy               bool        `json:"busy"`
	Exited             bool        `json:"exited"`
	ExitCode           *int        `json:"exitCode,omitempty"`
	Terminals          []event     `json:"terminals,omitempty"`
	Context            *vt.Context `json:"context,omitempty"`
	snapshotCause      string
	queued             time.Time

	ResizeSnapshotID      string `json:"resizeSnapshotID,omitempty"`
	InputID               string `json:"inputID,omitempty"`
	InputAcknowledgements bool   `json:"inputAcknowledgements,omitempty"`
}

const (
	// Give the writer room to drain bursts of small PTY reads before resyncing.
	viewerQueueCapacity     = 1024
	maxDeferredViewerEvents = 128
	// maxOutputDelay is how old output on its way to another Mac may get before catchUp.
	maxOutputDelay = time.Second
)

var (
	resyncCount        atomic.Uint64
	overflowCloseCount atomic.Uint64
	// A persistently lagging viewer can resync thousands of times a minute.
	lastResyncLog atomic.Int64
)

func shouldLogResync(now time.Time) bool {
	last := lastResyncLog.Load()
	return now.UnixNano()-last >= int64(time.Second) && lastResyncLog.CompareAndSwap(last, now.UnixNano())
}

type viewer struct {
	conn   net.Conn
	out    chan *event
	lagged sync.Once

	// A lagging viewer skips queued output and later receives one canonical
	// snapshot without blocking the PTY reader.
	// Lock order: terminal.mu before viewer.mu.
	mu        sync.Mutex
	term      *terminal
	catchesUp bool
	stale     bool
	overflow  bool
	deferred  []event
	waiting   int // bytes of output in out

	// history is the size of the last snapshot. Only the writer uses it.
	history int

	// appearance is the viewer's last theme, guarded by term.mu; the terminal applies it
	// while this viewer is the size owner.
	appearance *vt.Appearance
}

func (v *viewer) send(e event) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.overflow {
		return
	}
	if !v.stale {
		e.queued = time.Now()
		select {
		case v.out <- &e:
			if e.Type == "output" {
				v.waiting += len(e.Data)
			}
			return
		default:
		}
		// An unattached connection has no terminal state to resync.
		if v.term == nil {
			v.closeForOverflow(e)
			return
		}
		v.stale = true
		v.lagged.Do(func() {
			log.Printf("viewer lagging, will resync: terminal=%s sequence=%d", e.TerminalID, e.Sequence)
		})
	}
	// The resync snapshot supersedes skipped output; other events still matter.
	if e.Type == "output" || e.Type == "snapshot" {
		return
	}
	if e.Type == "status" {
		for i, pending := range v.deferred {
			if pending.Type == "status" {
				v.deferred = slices.Delete(v.deferred, i, i+1)
				break
			}
		}
	}
	if len(v.deferred) == maxDeferredViewerEvents {
		v.closeForOverflow(e)
		return
	}
	v.deferred = append(v.deferred, e)
}

// Requires v.mu.
func (v *viewer) closeForOverflow(e event) {
	v.overflow = true
	log.Printf("viewer queue overflow: terminal=%q backend=%s sequence=%d pending=%d deferred=%d overflow_close_count=%d",
		e.TerminalID, e.Backend, e.Sequence, len(v.out), len(v.deferred), overflowCloseCount.Add(1))
	v.deferred = nil
	v.conn.Close()
}

// resync runs on the writer once the queue drains. While stale, send enqueues
// nothing, so every later output event follows the snapshot's sequence.
func (v *viewer) resync() ([]event, error) {
	v.mu.Lock()
	t := v.term
	// Producers stop queueing once stale, so an empty queue here stays empty
	// and every skipped output precedes the snapshot.
	ready := !v.overflow && v.stale && len(v.out) == 0
	v.mu.Unlock()
	if !ready {
		return nil, nil
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	var events []event
	// A released terminal has exited, so its deferred events are all that remain.
	if t.emu != nil {
		snapshot, err := t.snapshotEvent("lagging_viewer", t.sizeOwner == v, "")
		if err != nil {
			return nil, err
		}
		events = append(events, snapshot)
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	events = append(events, v.deferred...)
	v.stale, v.deferred = false, nil
	return events, nil
}

// catchUp replaces e, pending and the queue by one snapshot, unless that is more to send than
// the output it replaces. It resets the viewer's scroll position, so the app asks for it only
// from another Mac.
func (v *viewer) catchUp(e event, pending *event) []event {
	v.mu.Lock()
	t, wanted, waiting := v.term, v.catchesUp, len(e.Data)+v.waiting
	v.mu.Unlock()
	if t == nil || !wanted || waiting <= v.history {
		return nil
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.emu == nil || t.exited { // exited must stay behind the last output
		return nil
	}
	snapshot, err := t.snapshotEvent("lagging_viewer", t.sizeOwner == v, "")
	if err != nil {
		return nil
	}
	v.history = len(snapshot.Data)
	v.mu.Lock()
	defer v.mu.Unlock()
	if len(e.Data)+v.waiting <= v.history {
		return nil
	}
	var events []event
	for next := pending; ; next = <-v.out {
		if next != nil && next.Type != "output" && next.Type != "snapshot" {
			events = append(events, *next)
		}
		if len(v.out) == 0 {
			break
		}
	}
	events = append(append(events, snapshot), v.deferred...)
	v.waiting, v.stale, v.deferred = 0, false, nil
	return events
}

type terminal struct {
	// program is set until the command of the pane's program ends. Guarded by mu.
	program *programRun
	// programUnstarted is true while program has yet to start its command, so that input takes mu only
	// then. Set under mu.
	programUnstarted        atomic.Bool
	closedByProgram         bool // set under mu
	tmuxNotificationCovered atomic.Bool
	remoteTmuxNotifications atomic.Pointer[sshToolBridge]
	tools                   *hosttools.Session
	probe                   *foregroundProbe // nil unless the owner serves host requests
	toolsReady              chan struct{}
	toolSlave               *os.File
	toolTTY                 string // the owner PTY's slave device, where a tmux client of this terminal runs
	tmuxRoutes              *tmuxNotifications
	activityContext         activity.Context
	protectedInput          sshProtectedInputGate
	managed                 *managedTerminalReference
	mu                      sync.Mutex
	id                      string
	exitCode                *int
	pid, cols, rows         int
	sequence                uint64
	master                  *os.File
	cmd                     *exec.Cmd
	emu                     *vt.Emulator
	viewers                 map[*viewer]bool
	sizeOwner               *viewer
	pendingResize           *pendingResize
	// appearance is what the emulator's colours were last set from; it stays when no viewer is attached.
	appearance *vt.Appearance
	// ownerResizeRaced means output reached the size owner after it resized its
	// parser and before the server resized its own, so only a snapshot reconciles them.
	ownerResizeRaced bool
	exited           bool
	// closed means the app closed this terminal's pane, so nothing reattaches.
	closed      bool
	hangupGrace time.Duration
	// busyWatching means a goroutine pushes status when busy flips, while viewers are attached.
	busyWatching bool
	lastBusy     bool
	busyInterval time.Duration

	busyCached    bool
	busyCheckedAt time.Time

	// metadata is the last title and directory read() or a fallback commit settled on, under mu.
	// cwdGeneration counts OSC 7 reports and fallbackCWD is the kernel directory of the shell in
	// front when that shell reports none; an OSC 7 clears it. Both under mu. publishMu orders
	// publishes so the latest metadata is always the last one recorded.
	metadata terminalMetadata
	// titleReported is set once this terminal sets or clears its title. Until then the title kept
	// from before a reconnect or a server restart stays.
	titleReported bool
	fallbackCWD   string
	cwdGeneration uint64
	publishMu     sync.Mutex
	// commandsFinishedPending counts tmux OSC 133;D marks not yet added to the metadata.
	commandsFinishedPending atomic.Uint64
}

// defaultBusyPollInterval is how often an attached terminal's foreground job is checked. The
// check is one ioctl on the server, so viewers never poll for busy themselves.
const defaultBusyPollInterval = 250 * time.Millisecond

// watchBusy starts the busy watcher once. Requires t.mu.
func (t *terminal) watchBusy() {
	if t.busyWatching || t.exited {
		return
	}
	t.busyWatching = true
	t.lastBusy = t.busy()
	interval := t.busyInterval
	if interval <= 0 {
		interval = defaultBusyPollInterval
	}
	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for range ticker.C {
			t.mu.Lock()
			if t.exited || len(t.viewers) == 0 {
				t.busyWatching = false
				t.mu.Unlock()
				return
			}
			// Viewers get status only when busy flips.
			if busy := t.busy(); busy != t.lastBusy {
				t.lastBusy = busy
				for v := range t.viewers {
					v.send(t.status(v))
				}
			}
			t.mu.Unlock()
		}
	}()
}

// release frees the emulator once the shell has exited and its pane is closed.
// Requires t.mu.
func (t *terminal) release() {
	if t.exited || t.closed {
		t.cancelResize()
	}
	if t.exited && t.closed && t.emu != nil {
		t.emu.Close()
		t.emu = nil
	}
}

func (t *terminal) event(kind string, data []byte) event {
	return event{Type: kind, Data: data, TerminalID: t.id, Busy: t.busyThrottled(), Exited: t.exited, ExitCode: t.exitCode, Backend: "ghostty", PID: t.pid, ServerPID: os.Getpid(), Sequence: t.sequence, Cols: t.cols, Rows: t.rows}
}

// Requires t.mu. Size ownership is relative to the receiving viewer.
func (t *terminal) status(v *viewer) event {
	status := t.event("status", nil)
	status.SizeOwner = new(t.sizeOwner == v)
	return status
}

type server struct {
	// viewersCreated counts connections that needed a viewer; tests assert stream connections add none.
	viewersCreated       atomic.Int64
	hostToolInstallation hostToolInstallation
	tmuxNotifications    tmuxNotifications
	debugTools           bool
	namespace            string
	mu                   sync.Mutex
	host                 *hostServices
	helperRoot           string
	// helperDigests come from the verified catalog at helperRoot, loaded once
	// because hashing the artifacts is too slow for the connection path.
	helperDigests             []string
	resourcesRoot             string
	hostHome                  string
	hostEnv                   map[string]string
	relaySSHExecutable        string
	sshAuthenticationDeadline time.Duration
	sshHelperRetryDelays      []time.Duration
	sshHelperHealthIdle       time.Duration
	sshHelperHealthDeadline   time.Duration
	toolOpenBudget            time.Duration
	toolOpenChecked           func()
	// id is random per server process, so shells can tell this server from a replacement.
	id           string
	executable   launchedExecutable
	dir          string
	terminals    map[string]*terminal
	connections  map[net.Conn]bool
	cancelledIDs map[string]bool
	// pendingPrograms holds, by pane id, the programs whose terminals have not started. Guarded by mu.
	pendingPrograms map[string]hostapi.Program
	// programWait replaces how long a program waits for a prompt, in tests.
	programWait time.Duration
	// Live shells remain here after their panes close so shutdown can wait for them.
	children map[*terminal]struct{}
	// ledger holds every terminal ID created and not yet closed, with its exit
	// code once the shell exits. It is persisted so a replacement server reports
	// lost sessions instead of spawning new shells.
	ledger           map[string]*int
	persist          ledgerState
	terminalMetadata map[string]terminalMetadata
	// programStatus is each terminal's OSC 7501 records. It is memory only: a restart loses them.
	programStatus  map[string]*programStatusSet
	managedLedger  map[string]*sshConnectionSnapshot
	sshConnections map[string]*sshConnection
	lost           map[string]bool
	invalidManaged map[string]bool
	hangupGrace    time.Duration
	// busyPollInterval overrides defaultBusyPollInterval in tests.
	busyPollInterval time.Duration
}

// applyAppearance sets the colours programs see from the size owner's theme and tells
// programs that asked for scheme changes. Requires t.mu.
func (t *terminal) applyAppearance(a *vt.Appearance) {
	if a == nil || t.emu == nil || t.exited || reflect.DeepEqual(a, t.appearance) {
		return
	}
	if err := t.emu.ApplyAppearance(a); err != nil {
		log.Printf("apply appearance to %s: %v", t.id, err)
		return
	}
	t.appearance = a
	if err := t.emu.ReportColorScheme(); err != nil {
		log.Printf("report colour scheme to %s: %v", t.id, err)
	}
}

func (s *server) userHomeDir() (string, error) {
	if s.hostHome != "" {
		return s.hostHome, nil
	}
	return os.UserHomeDir()
}

func (s *server) command(name string, args ...string) *exec.Cmd {
	c := exec.Command(name, args...)
	c.Dir = filepath.Join(s.dir, "scratch")
	c.Env = []string{"HOME=" + filepath.Join(s.dir, "shell-home"), "PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TERM=xterm-256color", "LANG=en_US.UTF-8", "SHELL=/bin/zsh", "PS1=prototype% "}
	return c
}

func (s *server) get(r request, cols, rows int) (*terminal, error) {
	if r.Backend != "ghostty" {
		return nil, fmt.Errorf("unsupported backend %q", r.Backend)
	}
	id := r.TerminalID
	if !hostapi.ValidTerminalID(id) {
		return nil, fmt.Errorf("invalid terminalID")
	}
	s.mu.Lock()
	existing, err := s.existingTerminalLocked(r)
	if cwd := s.terminalMetadata[id].CWD; r.Recreate && r.HostDefaults && s.lost[id] && cwd != "" {
		r.CWD = cwd
	}
	s.mu.Unlock()
	if existing != nil || err != nil {
		if existing != nil && existing.toolsReady != nil {
			<-existing.toolsReady
		}
		return existing, err
	}
	cmd, err := s.prepareTerminalLaunch(&r)
	if err != nil {
		s.recordTerminalOwnerEvent(id, "failed", nil, false, activity.Context{CWD: activity.Text(r.CWD)})
		return nil, err
	}
	// Installation and tool discovery can block independently of the PTY registry.
	tools := s.prepareHostTools(r, cmd)
	s.mu.Lock()
	existing, err = s.existingTerminalLocked(r)
	if existing != nil || err != nil {
		s.mu.Unlock()
		if tools != nil {
			tools.Close()
		}
		if existing != nil && existing.toolsReady != nil {
			<-existing.toolsReady
		}
		return existing, err
	}
	t, err := s.startTerminalLocked(r, cols, rows, cmd, nil, tools)
	if err == nil && s.lost[id] {
		delete(s.lost, id)
		if err := s.saveLedger(); err != nil {
			log.Printf("terminal ledger write failed: %v", err)
		}
	}
	s.mu.Unlock()
	if err != nil {
		if tools != nil {
			tools.Close()
		}
		s.recordTerminalOwnerEvent(id, "failed", nil, false, activity.Context{CWD: activity.Text(cmd.Dir)})
		return nil, err
	}
	if tools != nil {
		// Keep the slave open until publication so its device cannot be reused.
		tty := t.toolSlave.Name()
		if err := tools.PublishTTY(tty, t.pid); err != nil && !errors.Is(err, net.ErrClosed) {
			log.Printf("owner tool TTY discovery unavailable: %v", err)
		}
		t.toolSlave.Close()
		close(t.toolsReady)
	}
	return t, nil
}

func (s *server) existingTerminalLocked(r request) (*terminal, error) {
	id := r.TerminalID
	if t := s.terminals[id]; t != nil {
		if err := validateManagedAttachment(r, t.managed); err != nil {
			return nil, err
		}
		return t, nil
	}
	if s.invalidManaged[id] {
		return nil, errLost
	}
	// Closed managed records are dropped at restart, so the ID prefix is what
	// still marks them as never recreatable.
	if r.Managed != nil || s.managedLedger[id] != nil || strings.HasPrefix(id, "ssh-") {
		return nil, errManagedTerminalUnavailable
	}
	if s.cancelledIDs[id] {
		return nil, fmt.Errorf("terminal closed")
	}
	if code := s.ledger[id]; code != nil {
		return nil, exitedError{code: *code}
	}
	if s.lost[id] && !r.Recreate {
		return nil, errLost
	}
	return nil, nil
}

// The caller holds s.mu across registration and PTY creation. A managed resource
// is never briefly visible as an ordinary, recreatable local terminal.
func (s *server) startTerminalLocked(r request, cols, rows int, cmd *exec.Cmd, managed *managedTerminalReference, tools *hosttools.Session) (*terminal, error) {
	id := r.TerminalID
	t := &terminal{activityContext: activity.Context{CWD: activity.Text(cmd.Dir)}, id: id, cols: cols, rows: rows, cmd: cmd, managed: managed, viewers: make(map[*viewer]bool), hangupGrace: s.effectiveHangupGrace(), busyInterval: s.busyPollInterval}
	if managed != nil {
		if connection := s.sshConnections[managed.ConnectionID]; connection != nil {
			t.activityContext = sshActivityContext(connection)
		}
	}
	if _, exists := s.ledger[id]; managed == nil || !exists {
		if err := s.remember(id); err != nil {
			return nil, err
		}
	}
	created := false
	defer func() {
		if !created && managed == nil && !s.lost[id] {
			s.forget(id)
		}
	}()
	var err error
	if tools != nil {
		t.tools = tools
		t.toolsReady = make(chan struct{})
		t.master, t.toolSlave, err = startOwnerToolPTY(t.cmd, winsize(r, cols, rows))
		if err == nil {
			t.toolTTY = t.toolSlave.Name()
		}
	} else {
		t.master, err = pty.StartWithSize(t.cmd, winsize(r, cols, rows))
	}
	if err != nil {
		return nil, err
	}
	t.pid = t.cmd.Process.Pid
	if s.host != nil {
		if tools != nil {
			t.probe = newForegroundProbe(s.localForegroundRun(t, tools))
			s.observeTmux()
			s.addTmuxTerminal(t)
		} else if managed != nil {
			t.probe = newForegroundProbe(s.sshForegroundRun(*managed))
		}
	}
	scrollbackLimit := uint64(vt.DefaultScrollbackLimit)
	if r.ScrollbackLimit != nil {
		scrollbackLimit = *r.ScrollbackLimit
	}
	if managed != nil {
		err = prepareSSHProtectedPTY(t)
	}
	if err == nil {
		var raw syscall.RawConn
		raw, err = t.master.SyscallConn()
		if err == nil {
			controlErr := raw.Control(func(fd uintptr) {
				t.emu, err = vt.NewWithScrollback(cols, rows, int(fd), scrollbackLimit, r.ScrollbackLimitLines)
			})
			if controlErr != nil {
				err = controlErr
			}
		}
	}
	if err == nil {
		t.emu.SetReplyWriter(t.master)
		err = t.emu.ConfigureTerminfo(t.cmd.Env)
	}
	if err != nil {
		if t.emu != nil {
			t.emu.Close()
		}
		t.cmd.Process.Kill()
		if t.toolSlave != nil {
			t.toolSlave.Close()
		}
		t.master.Close()
		t.cmd.Wait()
		return nil, err
	}
	created = true
	s.startPendingProgramLocked(t)
	s.recordTerminalOwnerEvent(id, "created", nil, false, t.activityContext)
	if s.children == nil {
		s.children = make(map[*terminal]struct{})
	}
	s.children[t] = struct{}{}
	s.terminals[id] = t
	go s.read(t)
	return t, nil
}

// Requires t.mu and follows the emulator write for these bytes.
func (t *terminal) sendOutput(b []byte) {
	t.sequence++
	if len(t.viewers) == 0 {
		return
	}
	e := t.event("output", slices.Clone(b))
	for v := range t.viewers {
		v.send(e)
	}
}

func (s *server) read(t *terminal) {
	var notifications terminalnotification.Parser
	readPTYOutput(t.master, func(b []byte) {
		if s.host != nil {
			notifications.Consume(b, func(title, body string) {
				s.recordPTYNotification(t, title, body)
			})
		}
		t.mu.Lock()
		t.emu.Write(b)
		statusEvents := t.emu.TakeStatusEvents() // always taken, so the buffer stays empty
		// The emulator flags a title or directory change, so a flood of output copies no strings.
		titleChange, pwdChanged := t.emu.TakeMetadataChanges()
		foregroundMayHaveChanged := false
		if t.probe != nil {
			_, altChanged := t.emu.TakeScreenChange()
			foregroundMayHaveChanged = altChanged || slices.ContainsFunc(statusEvents, func(e vt.StatusEvent) bool { return e.Type == vt.StatusPromptStart })
		}
		metadata := t.metadata
		if s.host != nil {
			switch titleChange {
			case vt.TitleSet:
				if title := t.emu.TitleReport(); title != "" {
					metadata.Title = title
				}
			case vt.TitleCleared:
				metadata.Title = ""
			}
			if pwdChanged && t.managed == nil {
				// A report is the shell's own word; it replaces the kernel fallback and wins over
				// a fallback read still in flight.
				t.cwdGeneration++
				t.fallbackCWD = ""
				metadata.CWD = t.emu.PWDReport()
			}
		}
		firstTitleReport := !t.titleReported && (metadata.Title != "" || titleChange == vt.TitleCleared)
		t.titleReported = t.titleReported || firstTitleReport
		metadataChanged := firstTitleReport || metadata != t.metadata
		t.metadata = metadata
		s.followProgramLocked(t, statusEvents)
		t.sendOutput(b)
		t.mu.Unlock()
		if foregroundMayHaveChanged {
			t.probe.edge()
		}
		if metadataChanged {
			s.publishTerminalMetadata(t)
		}
		if s.host != nil && len(statusEvents) > 0 {
			s.recordProgramStatus(t, statusEvents)
		}
	})
	t.cmd.Wait()
	t.probe.close()
	t.forgetTmux()
	if t.tools != nil {
		t.tools.Close()
	}
	code := t.cmd.ProcessState.ExitCode()
	if status, ok := t.cmd.ProcessState.Sys().(syscall.WaitStatus); ok && status.Signaled() {
		code = -int(status.Signal())
	}
	// The hangup that closed a finished program's shell is not the program failing.
	t.mu.Lock()
	if t.closedByProgram {
		code = 0
	}
	t.mu.Unlock()
	s.mu.Lock()
	s.dropActiveStatusLocked(t.id)
	s.recordExit(t.id, code)
	t.mu.Lock()
	t.master.Close()
	t.exitCode = &code
	t.exited = true
	t.endProgramLocked()
	for v := range t.viewers {
		v.send(t.event("exited", nil))
	}
	t.release()
	t.mu.Unlock()
	delete(s.children, t)
	// A pane the app closed exits through SIGHUP; that is not a failure.
	intentional := s.cancelledIDs[t.id]
	if t.managed != nil && !intentional {
		if c := s.sshConnections[t.managed.ConnectionID]; c != nil && c.snapshot.Resource.Generation == t.managed.Generation {
			intentional = c.snapshot.State == sshDisconnecting || c.snapshot.Closed
		}
	}
	s.recordTerminalOwnerEvent(t.id, "exited", &code, intentional, t.activityContext)
	s.sshTerminalExitedLocked(t, code)
	exitedPane := s.policyExitLocked(t, code, intentional)
	s.mu.Unlock()
	// The policy write takes sessionMu, which comes before s.mu.
	if exitedPane != "" {
		s.host.applyTerminalExit(context.Background(), exitedPane)
	}
}

// close forgets the ledger entry and fences late attaches for this epoch.
// Requires s.mu; the caller terminates the process and releases it.
func (s *server) close(id string) *terminal {
	t := s.terminals[id]
	delete(s.terminals, id)
	delete(s.pendingPrograms, id)
	if s.cancelledIDs == nil {
		s.cancelledIDs = make(map[string]bool)
	}
	s.cancelledIDs[id] = true
	s.forget(id)
	return t
}

func (s *server) terminateUnattachedTerminal(id string) event {
	s.mu.Lock()
	var target *terminal
	// Fence an in-flight first attachment under the same lock as creation.
	if hostapi.ValidTerminalID(id) && !s.isManagedTerminalLocked(id) {
		target = s.close(id)
	}
	s.mu.Unlock()
	if target == nil {
		return event{Type: "missing", TerminalID: id}
	}
	target.mu.Lock()
	defer target.mu.Unlock()
	target.terminateClosedLocked()
	return target.event("terminated", nil)
}

// Requires s.mu.
func (s *server) isManagedTerminalLocked(id string) bool {
	t := s.terminals[id]
	return s.managedLedger[id] != nil || (t != nil && t.managed != nil)
}

// Requires t.mu.
func (t *terminal) terminateClosedLocked() {
	if !t.closed {
		t.closed = true
		t.terminate()
		t.release()
	}
}

const (
	maxCols = 4096
	maxRows = 2048
)

// A missing size gets the default grid. An oversized one is clamped, so the
// PTY stays as close as possible to the pane the app drew.
func dimensions(cols, rows int) (int, int) {
	if cols < 2 {
		cols = 100
	}
	if rows < 2 {
		rows = 30
	}
	return min(cols, maxCols), min(rows, maxRows)
}

// maxCellSize bounds a cell's width and height in pixels.
const maxCellSize = 1024

func cellSize(r request) (int, int) {
	return min(max(r.CellWidth, 0), maxCellSize), min(max(r.CellHeight, 0), maxCellSize)
}

// The PTY size carries the grid's size in pixels too: programs read it before asking the terminal.
func winsize(r request, cols, rows int) *pty.Winsize {
	cellWidth, cellHeight := cellSize(r)
	return &pty.Winsize{
		Cols: uint16(cols), Rows: uint16(rows),
		X: uint16(min(cols*cellWidth, math.MaxUint16)), Y: uint16(min(rows*cellHeight, math.MaxUint16)),
	}
}

// resize applies the request's grid and reports whether to announce a new grid.
// Requires t.mu.
func (t *terminal) resize(r request, cols, rows int) bool {
	changed := t.cols != cols || t.rows != rows
	t.cols, t.rows = cols, rows
	if t.emu == nil {
		return false
	}
	cellWidth, cellHeight := cellSize(r)
	t.emu.Resize(cols, rows, cellWidth, cellHeight)
	if raw, err := t.master.SyscallConn(); err == nil {
		size := winsize(r, cols, rows)
		raw.Control(func(fd uintptr) {
			syscall.Syscall(syscall.SYS_IOCTL, fd, syscall.TIOCSWINSZ, uintptr(unsafe.Pointer(size)))
		})
	}
	return changed
}

// A var so ordering tests can hold a resize pending without racing the timer.
var resizeQuietPeriod = 50 * time.Millisecond

type pendingResize struct {
	viewer               *viewer
	request              request
	timer                *time.Timer
	displacedOwnerResize *request
	// outputSequence is the earliest one reported by the burst's requests, nil when any lacked it.
	outputSequence *uint64
	// leftGrid means an earlier request of the burst asked for another grid than the final one,
	// so the viewer's parser went through a grid the server never applied.
	leftGrid bool
}

// racedBy reports whether output after the viewer's resize reached it before this one applied.
func (p *pendingResize) racedBy(sequence uint64) bool {
	return p.outputSequence == nil || sequence > *p.outputSequence
}

func earlierSequence(a, b *uint64) *uint64 {
	if a == nil || b == nil {
		return nil
	}
	return new(min(*a, *b))
}

// Requires t.mu. A stopped timer may already be waiting for the lock, so its
// callback also checks that it still owns the pending request.
func (t *terminal) cancelResize() {
	if pending := t.pendingResize; pending != nil {
		pending.timer.Stop()
		t.pendingResize = nil
	}
}

// Requires t.mu. Keep one resize per burst so a shell redraw for an
// intermediate grid cannot reach the parser after that grid was replaced.
func (t *terminal) requestResize(v *viewer, r request) {
	owner := t.sizeOwner
	if t.pendingResize != nil {
		owner = t.pendingResize.viewer
	}
	if t.exited || t.closed || (owner != v && !r.Claim) {
		v.send(t.status(v))
		return
	}

	pending := &pendingResize{
		viewer:         v,
		request:        request{Cols: r.Cols, Rows: r.Rows, CellWidth: r.CellWidth, CellHeight: r.CellHeight},
		outputSequence: r.OutputSequence,
	}
	if previous := t.pendingResize; previous != nil && previous.viewer == v {
		pending.outputSequence = earlierSequence(previous.outputSequence, r.OutputSequence)
		pending.leftGrid = previous.leftGrid || previous.request.Cols != r.Cols || previous.request.Rows != r.Rows
	}
	if previous := t.pendingResize; previous != nil && v != t.sizeOwner {
		// Keep the committed owner's request until a new owner takes over.
		pending.displacedOwnerResize = previous.displacedOwnerResize
		if previous.viewer == t.sizeOwner {
			resize := previous.request
			pending.displacedOwnerResize = &resize
		}
	}
	t.cancelResize()
	t.scheduleResize(pending)
}

// Requires t.mu and a fresh pending request, even when restoring a resize.
func (t *terminal) scheduleResize(pending *pendingResize) {
	v, r := pending.viewer, pending.request
	cols, rows := dimensions(r.Cols, r.Rows)
	t.pendingResize = pending
	pending.timer = time.AfterFunc(resizeQuietPeriod, func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		if t.pendingResize != pending {
			return
		}
		t.pendingResize = nil
		previousOwner := t.sizeOwner
		t.sizeOwner = v
		changed := t.resize(r, cols, rows)
		if previousOwner != v {
			t.ownerResizeRaced = false
			t.applyAppearance(v.appearance)
		}
		raced := (changed && pending.racedBy(t.sequence)) || (!changed && pending.leftGrid)
		t.ownerResizeRaced = t.ownerResizeRaced || raced
		for peer := range t.viewers {
			if peer == v || changed || peer == previousOwner {
				peer.send(t.status(peer))
			}
		}
	})
}

// A handler panic must not take every live shell down with the process.
// Tests keep panics fatal so they are not hidden.
var recoverHandlerPanics = !testing.Testing()

// logHandlerPanic takes a value recovered on a goroutine a handler started,
// which the handler's own guard cannot see.
func logHandlerPanic(what string, p any) {
	if !recoverHandlerPanics {
		panic(p)
	}
	log.Printf("%s panic: %v\n%s", what, p, debug.Stack())
}

const maxOutputFrameBytes = 64 << 10

// Drain only output already queued. Return the first event that cannot join
// this frame so the writer can send it before reading further or resyncing.
func coalesceOutput(e event, out <-chan *event) (event, *event) {
	if e.Type != "output" {
		return e, nil
	}
	var data []byte
	for len(e.Data) < maxOutputFrameBytes {
		select {
		case next, ok := <-out:
			if !ok {
				return e, nil
			}
			if next.Type != "output" || next.TerminalID != e.TerminalID ||
				len(e.Data)+len(next.Data) > maxOutputFrameBytes {
				return e, next
			}
			if data == nil {
				// Queued payloads can be shared with other viewers.
				data = slices.Clone(e.Data)
			}
			data = append(data, next.Data...)
			e = *next
			e.Data = data
		default:
			return e, nil
		}
	}
	return e, nil
}

func (v *viewer) writeEvents(done <-chan struct{}) {
	conn := v.conn
	closeConn := true
	defer func() {
		if closeConn {
			conn.Close()
		}
	}()
	// One buffer for the viewer's whole lifetime, instead of one per large snapshot.
	buffered := bufio.NewWriterSize(pacedWriter{conn, 5 * time.Second}, 32<<10)
	var pending *event
	for {
		var e event
		if pending != nil {
			e = *pending
		} else {
			select {
			case next, ok := <-v.out:
				if !ok {
					return
				}
				e = *next
			case <-done:
				// The handler stopped the writer and owns the connection from here.
				closeConn = false
				return
			}
		}
		behind := e.Type == "output" && time.Since(e.queued) > maxOutputDelay
		e, pending = coalesceOutput(e, v.out)
		if e.Type == "output" {
			v.mu.Lock()
			v.waiting -= len(e.Data)
			v.mu.Unlock()
		}
		var events []event
		var err error
		if behind {
			events = v.catchUp(e, pending)
		}
		if events != nil {
			pending = nil
		} else {
			events = []event{e}
			// The held event is still ahead of the snapshot even if the channel is empty.
			if pending == nil {
				var resynced []event
				resynced, err = v.resync()
				events = append(events, resynced...)
			}
		}
		if err != nil {
			log.Printf("viewer resync failed: %v", err)
			if errors.Is(err, vt.ErrSnapshotTooLarge) {
				conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
				_ = writeEvent(conn, snapshotError(err, ""))
			}
			return
		}
		for _, e := range events {
			if writeEvent(buffered, e) != nil || buffered.Flush() != nil {
				return
			}
			if e.Type == "snapshot" {
				v.history = len(e.Data)
				if e.snapshotCause == "attach" {
					log.Printf("viewer snapshot sent: terminal=%q sequence=%d cause=%s snapshot_bytes=%d",
						e.TerminalID, e.Sequence, e.snapshotCause, len(e.Data))
				} else if count := resyncCount.Add(1); shouldLogResync(time.Now()) {
					log.Printf("viewer resync sent: terminal=%q sequence=%d cause=%s snapshot_bytes=%d resync_count=%d",
						e.TerminalID, e.Sequence, e.snapshotCause, len(e.Data), count)
				}
			}
		}
	}
}

// serveStream hands a connection to the service, relay or session handler for r.Op.
// It reports false for any other op.
func (s *server) serveStream(conn net.Conn, scan *bufio.Scanner, r request) bool {
	switch r.Op {
	case "service":
		s.serveHost(conn, scan, r.Service, len(scan.Bytes()))
	case "relay":
		s.serveRelay(conn, r)
	case "session":
		s.serveSessionStream(conn, scan, r.Service, len(scan.Bytes()))
	default:
		return false
	}
	return true
}

func (s *server) handle(conn net.Conn) {
	defer func() {
		if p := recover(); p != nil {
			logHandlerPanic("connection handler", p)
		}
	}()
	s.mu.Lock()
	if s.connections == nil {
		s.connections = make(map[net.Conn]bool)
	}
	s.connections[conn] = true
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		delete(s.connections, conn)
		s.mu.Unlock()
	}()
	defer conn.Close()
	scan := bufio.NewScanner(conn)
	scan.Buffer(make([]byte, 4096), 4*1024*1024)
	// Service, relay and session connections write to conn directly, so they get no viewer.
	more := scan.Scan()
	if more {
		var first request
		if json.Unmarshal(scan.Bytes(), &first) == nil && s.serveStream(conn, scan, first) {
			return
		}
	}
	s.viewersCreated.Add(1)
	v := &viewer{conn: conn, out: make(chan *event, viewerQueueCapacity)}
	done := make(chan struct{})
	stopWriter := sync.OnceFunc(func() { close(done) })
	writerStopped := make(chan struct{})
	go func() {
		defer close(writerStopped)
		v.writeEvents(done)
	}()
	var t *terminal
	defer func() {
		if t != nil {
			t.mu.Lock()
			delete(t.viewers, v)
			if pending := t.pendingResize; pending != nil {
				if pending.viewer == v {
					t.cancelResize()
					if resize := pending.displacedOwnerResize; resize != nil {
						t.scheduleResize(&pendingResize{viewer: t.sizeOwner, request: *resize})
					}
				} else if t.sizeOwner == v {
					pending.displacedOwnerResize = nil
				}
			}
			if t.sizeOwner == v {
				t.sizeOwner = nil
			}
			// A lone viewer always owns, also when the owner left earlier.
			if t.sizeOwner == nil && len(t.viewers) == 1 {
				for remaining := range t.viewers {
					t.sizeOwner = remaining
					t.applyAppearance(remaining.appearance)
					remaining.send(t.status(remaining))
				}
			}
			t.mu.Unlock()
		}
		stopWriter()
	}()
	for ; more; more = scan.Scan() {
		var r request
		if err := json.Unmarshal(scan.Bytes(), &r); err != nil {
			v.send(event{Type: "error", Message: err.Error()})
			continue
		}
		if r.Op == "service" {
			v.send(event{Type: "error", Message: "service requires a fresh connection"})
			continue
		}
		if r.Op == "relay" {
			if t != nil {
				v.send(event{Type: "error", Message: "relay requires a fresh connection"})
				continue
			}
			// Nothing else may write once the stream turns raw. Replies still queued for a
			// client that did not wait for them are dropped.
			stopWriter()
			<-writerStopped
			s.serveStream(conn, scan, r)
			return
		}
		if r.Op == "session" {
			if t != nil {
				v.send(event{Type: "error", Message: "session requires an unattached connection"})
				continue
			}
			// The stream's own writer owns the connection from here.
			stopWriter()
			<-writerStopped
			s.serveStream(conn, scan, r)
			return
		}
		if r.Op == "list" {
			result := event{Type: "list", ServerPID: os.Getpid(), Terminals: []event{}}
			s.mu.Lock()
			for _, item := range s.terminals {
				item.mu.Lock()
				result.Terminals = append(result.Terminals, item.event("status", nil))
				item.mu.Unlock()
			}
			s.mu.Unlock()
			v.send(result)
			continue
		}
		if r.Op == "hello" {
			v.send(event{Type: "hello", ProtocolVersion: hostapi.TerminalProtocolVersion, MinimumProtocolVersion: hostapi.MinimumTerminalProtocolVersion, ServerPID: os.Getpid(), ServerID: s.id, Build: buildID, ServerVersion: hostapi.ServerVersion, ServerOwnedStorage: true, Replaced: s.executable.replaced()})
			continue
		}
		if r.Op == "terminate" && t == nil {
			v.send(s.terminateUnattachedTerminal(r.TerminalID))
			continue
		}
		// Observation without attachment: never creates, resizes, or claims the size.
		if r.Op == "context" && t == nil {
			v.send(s.observeContext(r))
			continue
		}
		if r.Op == "attach" {
			if t != nil {
				v.send(event{Type: "error", Message: "already attached"})
				continue
			}
			if r.HostDefaults && (r.Environment != nil || r.Command != nil || r.Managed != nil) {
				v.send(event{Type: "error", Message: "hostDefaults cannot be combined with environment, command, or managed attachment"})
				continue
			}
			if identity := r.PaneIdentity; identity != nil &&
				(!r.HostDefaults || identity.PaneID != r.TerminalID || !hostapi.ValidTerminalID(identity.WorkspaceID) ||
					!hostapi.ValidTerminalID(identity.WorkspaceTabID) || identity.PaneIndex < 0) {
				v.send(event{Type: "error", Message: "invalid paneIdentity"})
				continue
			}
			if r.EnvironmentOverrides != nil && (r.PaneIdentity == nil || r.Recreate) {
				v.send(event{Type: "error", Message: "environmentOverrides require a new workspace terminal launch"})
				continue
			}
			if r.Appearance != nil {
				if err := r.Appearance.Validate(); err != nil {
					v.send(event{Type: "error", Message: err.Error()})
					continue
				}
			}
			cols, rows := dimensions(r.Cols, r.Rows)
			target, err := s.get(r, cols, rows)
			if errors.Is(err, errLost) {
				v.send(event{Type: "lost", TerminalID: r.TerminalID})
				continue
			}
			var exited exitedError
			if errors.As(err, &exited) {
				v.send(event{Type: "exited", TerminalID: r.TerminalID, Exited: true, ExitCode: &exited.code})
				continue
			}
			if err != nil {
				v.send(event{Type: "error", Message: err.Error()})
				continue
			}
			target.mu.Lock()
			if target.exited {
				v.send(target.event("exited", nil))
				target.mu.Unlock()
				continue
			}
			firstViewer := len(target.viewers) == 0
			v.appearance = r.Appearance
			if firstViewer {
				target.resize(r, cols, rows)
				// The attach snapshot is fresh, so nothing is left to reconcile.
				target.ownerResizeRaced = false
				target.applyAppearance(v.appearance)
			}
			snapshot, err := target.snapshotEvent("attach", firstViewer, "")
			if err != nil {
				v.send(snapshotError(err, "attach_retry"))
				target.mu.Unlock()
				continue
			}

			t = target
			if firstViewer {
				t.sizeOwner = v
			}
			v.send(snapshot)
			v.mu.Lock()
			v.term, v.catchesUp = t, r.CatchUp
			v.mu.Unlock()
			t.viewers[v] = true
			v.send(t.status(v))
			t.watchBusy()
			t.mu.Unlock()
			continue
		}
		if t == nil {
			v.send(event{Type: "error", Message: "attach first"})
			continue
		}
		if r.TerminalID != "" && r.TerminalID != t.id {
			v.send(event{Type: "error", Message: "operation terminalID differs from attached terminal"})
			continue
		}
		// PTY writes may block until the child drains input. Keep the state lock
		// available so the output reader can keep draining the child's output.
		if r.Op == "input" {
			t.noteClientInput(r.Data)
			// Tagged input is acknowledged only after this entire write completes.
			// The scanner processes input serially, so earlier frames cannot be overtaken.
			if len(r.InputID) > 64 {
				v.send(event{Type: "error", Message: "invalid inputID"})
				continue
			}
			var err error
			if r.InputID != "" && (t.master == nil || len(r.Data) == 0) {
				err = io.ErrShortWrite
			} else if t.master != nil {
				err = s.writeSSHOrdinaryInput(t, r.Data)
			}
			if err != nil {
				v.send(event{Type: "error", InputID: r.InputID, Message: err.Error()})
			} else if r.InputID != "" {
				v.send(event{Type: "inputAck", InputID: r.InputID})
			}
			continue
		}
		if r.Op == "terminate" && t.managed != nil {
			v.send(event{Type: "error", Message: "managed_disconnect_required"})
			continue
		}
		if r.Op == "terminate" {
			s.mu.Lock()
			s.close(t.id)
			s.mu.Unlock()
		}
		t.mu.Lock()
		switch r.Op {
		case "terminate":
			if t.exited {
				v.send(t.event("exited", nil))
			}
			t.terminateClosedLocked()
		case "resize":
			t.requestResize(v, r)
		case "appearance":
			if r.Appearance == nil {
				v.send(event{Type: "error", Message: "appearance required"})
			} else if err := r.Appearance.Validate(); err != nil {
				v.send(event{Type: "error", Message: err.Error()})
			} else {
				v.appearance = r.Appearance
				if t.sizeOwner == v {
					t.applyAppearance(v.appearance)
				}
			}
		case "status":
			v.send(t.status(v))
			t.sendResizeSnapshot(v, r)
		case "context":
			v.send(t.contextEvent())
		case "snapshot":
			if t.emu != nil {
				snapshot, err := t.snapshotEvent("snapshot_request", t.sizeOwner == v, "")
				if err != nil {
					v.send(snapshotError(err, ""))
				} else {
					v.send(snapshot)
				}
			}
		case "detach":
			t.mu.Unlock()
			return
		default:
			v.send(event{Type: "error", Message: "unknown operation"})
		}
		t.mu.Unlock()
	}
}
func runServerEnsure(socket, dir, namespace string, restart, macStorage bool) {
	id, outdated, err := ensureServer(socket, dir, namespace, restart, macStorage)
	if errors.Is(err, errIncompatible) || errors.Is(err, errStorageUpgradeRequired) {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(3)
	}
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(id)
	if outdated {
		fmt.Println("outdated")
	}
}

const defaultStorageNamespace = "Ibudo"

func Main() {
	socket := flag.String("socket", "", "private Unix socket path")
	dir := flag.String("state-dir", "", "isolated state directory")
	ensure := flag.Bool("ensure", false, "start or reuse the detached local server")
	ensureAtLogin := flag.Bool("ensure-at-login", false, "start or reuse the detached server at login")
	macStorage := flag.Bool("mac-storage", false, "store the Mac namespace database beside the server state directory")
	namespace := flag.String("storage-namespace", "", "app storage namespace (required for --ensure-at-login)")
	restart := flag.Bool("restart", false, "like --ensure, but first stop a server other than this build")
	selfCheck := flag.Bool("self-check", false, "check server startup prerequisites without starting it")
	helperRoot := flag.String("helper-root", "", "owner helper artifact bundle (standalone server)")
	closeTerminals := flag.Bool("close-terminals", false, "close reset session IDs supplied as a JSON array on stdin")
	showVersion := flag.Bool("version", false, "print the server version")
	flag.Parse()
	if *showVersion {
		fmt.Println(hostapi.ServerVersion)
		return
	}
	if *ensureAtLogin {
		ensureServerAtLogin(*namespace)
		return
	}
	if *selfCheck {
		if err := checkServerState(*dir); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if *closeTerminals {
		var ids []string
		data, err := io.ReadAll(io.LimitReader(os.Stdin, 4*1024*1024+1))
		if err != nil || len(data) > 4*1024*1024 {
			log.Fatal("invalid reset input")
		}
		if err := json.Unmarshal(data, &ids); err != nil {
			log.Fatal(err)
		}
		if err := closeResetTerminals(*socket, ids); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *namespace == "" {
		*namespace = defaultStorageNamespace
	}
	if *ensure || *restart {
		runServerEnsure(*socket, *dir, *namespace, *restart, *macStorage)
		return
	}
	if *socket == "" || *dir == "" {
		log.Fatal("--socket and --state-dir required")
	}
	// The first signature read happens here, while the files are the ones the launcher verified.
	// A team-signed server checks its own bundle once more; the copy it runs from is user-writable.
	if executable, err := os.Executable(); err != nil {
		log.Fatal(err)
	} else if err := verifyOwnBundle(executable, selfSignature, verifyBundleSignature); err != nil {
		log.Fatal(err)
	}
	abs, err := filepath.Abs(*dir)
	if err != nil {
		log.Fatal(err)
	}
	*dir = abs
	if err := os.MkdirAll(*dir, 0700); err != nil {
		log.Fatal(err)
	}
	ownerLock, err := os.OpenFile(filepath.Join(*dir, "owner.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		log.Fatal(err)
	}
	defer ownerLock.Close()
	if err := syscall.Flock(int(ownerLock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			log.Print("state directory already has a running server owner")
			os.Exit(4)
		}
		log.Fatalf("local server owner lock: %v", err)
	}
	for _, p := range []string{filepath.Dir(*socket), filepath.Join(*dir, "shell-home"), filepath.Join(*dir, "scratch")} {
		if err := os.MkdirAll(p, 0700); err != nil {
			log.Fatal(err)
		}
	}
	id := make([]byte, 16)
	if _, err := rand.Read(id); err != nil {
		log.Fatal(err)
	}
	root := sshHelperRoot(*helperRoot)
	s := &server{id: hex.EncodeToString(id), executable: currentExecutable(), dir: *dir, namespace: *namespace, helperRoot: root, helperDigests: sshHelperDigests(root), terminals: make(map[string]*terminal)}
	s.host, err = newHostServices(*dir, s.id, *macStorage)
	if err != nil {
		log.Fatal(err)
	}
	s.host.owner = s
	s.host.uploads.sweepPasteAtStartup()
	if err := s.loadLedger(); err != nil {
		log.Fatal(err)
	}
	if s.host.storage.StartupFailure() == nil {
		if err := s.host.drainSessionResetAtStartup(context.Background()); err != nil {
			log.Printf("session reset startup cleanup: %v", err)
		}
		s.host.writeSSHRowsAtStartup(context.Background())
	}
	go s.host.runSSHRowWriter(context.Background())
	listener, err := net.Listen("unix", *socket)
	if err != nil {
		log.Fatal(err)
	}
	os.Chmod(*socket, 0600)
	protectedListener, err := s.listenSSHProtected(*socket + ".protected")
	if err != nil {
		log.Printf("protected input unavailable: %v", err)
	} else {
		defer protectedListener.Close()
	}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	// SIGUSR1 logs a stats line; it must not share the shutdown channel.
	statsSig := make(chan os.Signal, 1)
	signal.Notify(statsSig, syscall.SIGUSR1)
	go func() {
		for range statsSig {
			s.logStats()
		}
	}()
	s.host.startRemoteServers(*dir, *socket)
	defer s.host.remoteServers.Close()
	s.host.startNetwork(*dir, ":"+strconv.Itoa(network.Port))
	go func() {
		<-sig
		s.host.remoteServers.Close()
		if protectedListener != nil {
			protectedListener.Close()
		}
		s.host.network.Close()
		s.host.uploads.abandon()
		s.mu.Lock()
		defer s.mu.Unlock()
		// Titles and directories reported since the last flush must outlive the stop.
		s.drainLedger()
		// A server stop loses shells; it is not a pane's ordinary process exit.
		// Include clients whose first attach is still in flight, before killing any shell.
		for conn := range s.connections {
			conn.Close()
		}
		for t := range s.children {
			t.mu.Lock()
			if s.terminals[t.id] == t {
				t.terminate()
			} else {
				t.terminateClosedLocked()
			}
			t.mu.Unlock()
		}
		// Stop accepting clients, then outlive the hangup grace so nothing survives the server.
		// s.mu stays held: these exits are not recorded, so the next server reports the terminals lost.
		os.Remove(*socket)
		for deadline := time.Now().Add(s.effectiveHangupGrace() + time.Second); s.running() && time.Now().Before(deadline); {
			time.Sleep(20 * time.Millisecond)
		}
		files.CloseIndexes()
		files.CloseWatchPool()
		// Checkpoints the SQLite WAL so the next start finds a single file.
		s.host.storage.Close()
		os.Exit(0)
	}()
	log.Printf("listening on %s, server pid %d", *socket, os.Getpid())
	for {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		go s.handle(conn)
	}
}
