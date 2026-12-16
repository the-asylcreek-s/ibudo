package nvimdisc

import (
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/internal/tmuxtest"
	"ibudo-remote/nvimrpc"
	"ibudo-remote/procinfo"
)

var nvimBinary = sync.OnceValue(func() string {
	path, _ := exec.LookPath("nvim")
	return path
})

var gitBinary = sync.OnceValue(func() string {
	if out, err := exec.Command("xcrun", "--find", "git").Output(); err == nil {
		return string(out[:len(out)-1])
	}
	path, _ := exec.LookPath("git")
	return path
})

func eventually(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(3 * time.Millisecond)
	}
}

// lab is a private home for the editors of one test. Nothing of the user's is read or touched.
type lab struct {
	root string // short, because unix socket paths are
	work string // the editors' working directory, with symlinks resolved
	env  []string
}

func newLab(t *testing.T) *lab {
	t.Helper()
	if nvimBinary() == "" {
		t.Skip("nvim unavailable")
	}
	root, err := os.MkdirTemp("/tmp", "ibt-nv-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	l := &lab{root: root, work: filepath.Join(root, "work")}
	for _, dir := range []string{"home", "config", "state", "data", "tmp", "work"} {
		if err := os.Mkdir(filepath.Join(root, dir), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if l.work, err = filepath.EvalSymlinks(l.work); err != nil {
		t.Fatal(err)
	}
	l.env = []string{
		"PATH=" + os.Getenv("PATH"), "TERM=xterm-256color",
		"HOME=" + filepath.Join(root, "home"), "XDG_CONFIG_HOME=" + filepath.Join(root, "config"),
		"XDG_STATE_HOME=" + filepath.Join(root, "state"), "XDG_DATA_HOME=" + filepath.Join(root, "data"),
		"TMPDIR=" + filepath.Join(root, "tmp"),
		"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
	}
	for _, name := range []string{"a.txt", "b.txt", "c.txt", "d.txt", "e.txt"} {
		if err := os.WriteFile(filepath.Join(l.work, name), []byte(name+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return l
}

func (l *lab) file(name string) string { return filepath.Join(l.work, name) }

// job is a program started on a pseudo-terminal; leader is the process that leads its group.
type job struct {
	leader int
	tty    string
	stdin  io.WriteCloser
}

func (j *job) type_(t *testing.T, keys string) {
	t.Helper()
	if _, err := io.WriteString(j.stdin, keys); err != nil {
		t.Fatal(err)
	}
}

// start runs name on a pty in dir and returns once its group leader exists. Everything it started
// is killed when the test ends; only processes this test started are signalled.
func (l *lab) start(t *testing.T, dir, name string, args ...string) *job {
	t.Helper()
	cmd := tmuxtest.PtyCommand(t, l.env, name, args...)
	cmd.Dir = dir
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	j := &job{stdin: stdin}
	t.Cleanup(func() {
		stdin.Close()
		if j.leader > 0 {
			_ = syscall.Kill(-j.leader, syscall.SIGKILL)
		}
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})
	eventually(t, name+" to start", func() bool {
		kids, _ := procinfo.Children(cmd.Process.Pid)
		if len(kids) != 1 {
			return false
		}
		info, err := procinfo.Read(kids[0])
		if err != nil || info.TTY == 0 {
			return false
		}
		j.leader = kids[0]
		j.tty = ttyPath(t, info.TTY)
		return true
	})
	return j
}

// ttyPath names the terminal device with the given device number.
func ttyPath(t *testing.T, device uint64) string {
	t.Helper()
	candidates, _ := filepath.Glob("/dev/ttys[0-9]*")
	more, _ := filepath.Glob("/dev/pts/*")
	for _, path := range append(candidates, more...) {
		if stat, err := os.Stat(path); err == nil {
			if st, ok := stat.Sys().(*syscall.Stat_t); ok && uint64(uint32(st.Rdev)) == device {
				return path
			}
		}
	}
	t.Fatalf("no terminal device %d", device)
	return ""
}

// editor is a running Neovim as the kernel shows it.
type editor_ struct {
	*job
	server int
	socket string
}

// startNvim runs nvim --clean on a pty and waits until its RPC server listens.
func (l *lab) startNvim(t *testing.T, args ...string) *editor_ {
	t.Helper()
	j := l.start(t, l.work, nvimBinary(), append([]string{"--clean"}, args...)...)
	e := &editor_{job: j}
	eventually(t, "nvim to listen", func() bool {
		e.server = j.leader // 0.9: one process
		if kids, _ := procinfo.Children(j.leader); len(kids) == 1 {
			e.server = kids[0]
		}
		paths, err := procinfo.SocketPaths(e.server)
		if err != nil || len(paths) != 1 {
			return false
		}
		e.socket = paths[0]
		return true
	})
	t.Cleanup(func() { _ = syscall.Kill(e.server, syscall.SIGKILL) })
	return e
}

func identityOf(t *testing.T, pid int) foreground.Identity {
	t.Helper()
	info, err := procinfo.Read(pid)
	if err != nil {
		t.Fatal(err)
	}
	id, err := foreground.Identify(info)
	if err != nil {
		t.Fatal(err)
	}
	return id
}

func newService(t *testing.T) *remotetool.Service {
	t.Helper()
	s := remotetool.New(func(remotetool.Snapshot) bool { return true })
	t.Cleanup(s.Close)
	channel := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	address := remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "connection"}
	if err := s.Configure(remotetool.Configuration{Address: address, Channel: channel}); err != nil {
		t.Fatal(err)
	}
	return s
}

// attached starts a discoverer on a fresh service, as the tracker would drive it.
func attached(t *testing.T) (*remotetool.Service, *Discoverer) {
	t.Helper()
	s := newService(t)
	d := newDiscoverer(s, realSystem())
	go d.run()
	return s, d
}

func nvimRegistrations(s *remotetool.Service) []remotetool.Registration {
	var out []remotetool.Registration
	for _, r := range s.Current().Registrations {
		if r.Address.ToolKind == "nvim" {
			out = append(out, r)
		}
	}
	return out
}

func waitRegistration(t *testing.T, s *remotetool.Service, what string, ok func(remotetool.Registration) bool) remotetool.Registration {
	t.Helper()
	var found remotetool.Registration
	eventually(t, what, func() bool {
		regs := nvimRegistrations(s)
		if len(regs) != 1 || !ok(regs[0]) {
			return false
		}
		found = regs[0]
		return true
	})
	return found
}

func hasBuffers(names ...string) func(remotetool.Registration) bool {
	return func(r remotetool.Registration) bool {
		for _, name := range names {
			if !slices.Contains(r.Buffers, name) {
				return false
			}
		}
		return true
	}
}

func lua(t *testing.T, e *editor_, code string) any {
	t.Helper()
	client, err := nvimrpc.Dial(e.socket, e.server, 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	result, err := client.Call(ctx, "nvim_exec_lua", code, []any{})
	if err != nil {
		t.Fatal(err)
	}
	return result
}

func TestAttachRegistersOnceWithContextAndFollowsBuffers(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	s, d := attached(t)
	d.Foreground(identityOf(t, e.leader))

	reg := waitRegistration(t, s, "the registration", hasBuffers(l.file("a.txt")))
	if reg.CWD == nil || *reg.CWD != l.work || reg.CurrentFile == nil || *reg.CurrentFile != l.file("a.txt") {
		t.Fatalf("context %+v", reg)
	}
	if reg.Address.ToolKind != "nvim" || reg.TmuxPaneID != "" || len(reg.Capabilities) != 1 {
		t.Fatalf("registration %+v", reg)
	}
	if got := lua(t, e, "return vim.g.ibudo_channel ~= nil and vim.fn.exists('#ibudo_discovery_' .. vim.g.ibudo_channel) == 1"); got != true {
		t.Fatalf("channel and autocommands not installed: %v", got)
	}

	// The same foreground again, and unrelated changes, leave one registration.
	d.Foreground(identityOf(t, e.leader))
	e.type_(t, ":edit b.txt\r")
	reg = waitRegistration(t, s, "b.txt among the buffers", hasBuffers(l.file("a.txt"), l.file("b.txt")))
	if *reg.CurrentFile != l.file("b.txt") {
		t.Fatalf("current file %v", *reg.CurrentFile)
	}
	e.type_(t, ":cd /tmp\r")
	waitRegistration(t, s, "the new working directory", func(r remotetool.Registration) bool {
		want, _ := filepath.EvalSymlinks("/tmp")
		return r.CWD != nil && *r.CWD == want
	})

	// The registration has the editor's own ids.
	d.mu.Lock()
	cur := d.cur
	d.mu.Unlock()
	if cur == nil || cur.tui != e.leader {
		t.Fatalf("attached editor %+v", cur)
	}
}

func TestOpenActionsInAllModesAndHostOwnership(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	other := l.start(t, l.work, "sleep", "300") // another pane's terminal
	s, d := attached(t)
	d.Foreground(identityOf(t, e.leader))
	reg := waitRegistration(t, s, "the registration", hasBuffers(l.file("a.txt")))

	open := func(path, mode string) remotetool.Request {
		return remotetool.Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID,
			RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, AbsoluteRemotePath: path, OpenMode: mode}
	}
	windows := func() int64 {
		n, _ := lua(t, e, "return #vim.api.nvim_list_wins()").(int64)
		return n
	}

	// A foreign terminal is refused; nothing opens.
	if err := s.HostAction(open(l.file("e.txt"), "current_window"), remotetool.HostPTY{TTY: other.tty}); err == nil {
		t.Fatal("an action from another terminal was accepted")
	}
	if got := nvimRegistrations(s)[0].Buffers; slices.Contains(got, l.file("e.txt")) {
		t.Fatalf("refused action opened a file: %v", got)
	}

	if err := s.HostAction(open(l.file("b.txt"), "current_window"), remotetool.HostPTY{TTY: e.tty}); err != nil {
		t.Fatalf("host action on the editor's own terminal: %v", err)
	}
	waitRegistration(t, s, "b.txt open", hasBuffers(l.file("b.txt")))

	// The ssh path has no terminal to compare; the registration and the live editor are the proof.
	if err := s.Action(open(l.file("c.txt"), "vertical_split")); err != nil {
		t.Fatalf("action: %v", err)
	}
	waitRegistration(t, s, "c.txt open", hasBuffers(l.file("c.txt")))
	if err := s.HostAction(open(l.file("d.txt"), "horizontal_split"), remotetool.HostPTY{TTY: e.tty}); err != nil {
		t.Fatalf("host action: %v", err)
	}
	waitRegistration(t, s, "d.txt open", hasBuffers(l.file("d.txt")))
	if n := windows(); n != 3 {
		t.Fatalf("%d windows after a vertical and a horizontal split, want 3", n)
	}
	// An owned entry never expires, so the action works long after the heartbeat interval would have.
	if err := s.Action(open(l.file("e.txt"), "")); err != nil {
		t.Fatalf("default mode: %v", err)
	}
	waitRegistration(t, s, "e.txt open", hasBuffers(l.file("e.txt")))
}

func TestKillingNvimUnregisters(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	s, d := attached(t)
	d.Foreground(identityOf(t, e.leader))
	waitRegistration(t, s, "the registration", hasBuffers(l.file("a.txt")))

	if err := syscall.Kill(e.server, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	eventually(t, "the registration to go", func() bool { return len(nvimRegistrations(s)) == 0 })
}

func TestForegroundLeavingDetaches(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	s, d := attached(t)
	d.Foreground(identityOf(t, e.leader))
	waitRegistration(t, s, "the registration", hasBuffers(l.file("a.txt")))
	var cur *editor
	eventually(t, "the editor recorded", func() bool { // attach registers before reconcile records it
		d.mu.Lock()
		defer d.mu.Unlock()
		cur = d.cur
		return cur != nil
	})

	d.Foreground(foreground.Identity{}) // the shell is back in front
	eventually(t, "the registration to go", func() bool { return len(nvimRegistrations(s)) == 0 })
	select {
	case <-cur.client.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("the connection to the editor stayed open")
	}

	// A second attach reuses the discoverer's instance, so editors coming and going never fill
	// the service's generation table.
	first := cur.target
	d.Foreground(identityOf(t, e.leader))
	again := waitRegistration(t, s, "the second registration", hasBuffers(l.file("a.txt")))
	var second *editor
	eventually(t, "the second editor recorded", func() bool {
		d.mu.Lock()
		defer d.mu.Unlock()
		second = d.cur
		return second != nil && second != cur
	})
	if second.target != first || again.Address.ToolInstanceID != d.instance {
		t.Fatalf("second attach used instance %q, want %q", again.Address.ToolInstanceID, d.instance)
	}
}

func TestAutocommandsRemoveThemselvesOnceWeAreGone(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	s, d := attached(t)
	d.Foreground(identityOf(t, e.leader))
	waitRegistration(t, s, "the registration", hasBuffers(l.file("a.txt")))
	channel := lua(t, e, "return vim.g.ibudo_channel")

	d.Foreground(foreground.Identity{})
	eventually(t, "the registration to go", func() bool { return len(nvimRegistrations(s)) == 0 })
	e.type_(t, ":edit b.txt\r")
	eventually(t, "the autocommands to remove themselves", func() bool {
		return lua(t, e, fmt.Sprintf("return vim.fn.exists('#ibudo_discovery_%v')", channel)) == int64(0)
	})
	if got := lua(t, e, "return vim.g.ibudo_channel"); got != nil {
		t.Fatalf("vim.g.ibudo_channel still names the closed channel %v", got)
	}
	if got := lua(t, e, "return vim.v.errmsg"); got != "" {
		t.Fatalf("the user saw an error: %v", got)
	}
}

func TestEditorsThatAreNotTheGroupLeaderRegisterNothing(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	nvim := nvimBinary()
	cases := map[string]func(t *testing.T) *job{
		"a shell job": func(t *testing.T) *job {
			return l.start(t, l.work, "/bin/sh", "-c", nvim+" --clean a.txt; true")
		},
	}
	if git := gitBinary(); git != "" {
		cases["git commit"] = func(t *testing.T) *job {
			repo := filepath.Join(l.root, "repo")
			if err := os.Mkdir(repo, 0o700); err != nil {
				t.Fatal(err)
			}
			for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
				if err := os.WriteFile(filepath.Join(repo, "f.txt"), []byte("x\n"), 0o600); err != nil {
					t.Fatal(err)
				}
				cmd := exec.Command(git, args...)
				cmd.Dir, cmd.Env = repo, l.env
				if out, err := cmd.CombinedOutput(); err != nil {
					t.Fatalf("git %v: %s %v", args, out, err)
				}
			}
			return l.start(t, repo, git, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.editor="+nvim+" --clean", "commit")
		}
	}
	for name, run := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			job := run(t)
			var id foreground.Identity
			eventually(t, "nvim in the foreground job", func() bool {
				id = identityOf(t, job.leader)
				return hasNvim(id)
			})
			if id.Leader.PID == 0 || isNvim(id.Leader.Exe) {
				t.Fatalf("test setup: the leader is %+v, want the shell or git", id.Leader)
			}
			s := newService(t)
			d := newDiscoverer(s, realSystem())
			d.Foreground(id)
			d.reconcile()
			if regs := nvimRegistrations(s); len(regs) != 0 {
				t.Fatalf("registered %+v", regs)
			}
		})
	}
}

func TestNvimInATmuxPaneRegistersWithItsPane(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	lab := tmuxtest.New(t)
	client := lab.Attach("main")
	paneID := lab.Tmux("display-message", "-p", "-t", "main", "#{pane_id}")

	s := newService(t)
	s.Foreground().Add(remotetool.NewTmuxDiscoverer(s, remotetool.NewTmuxHub()))
	d := newDiscoverer(s, realSystem())
	go d.run()
	s.Foreground().Add(d)
	s.Foreground().Update(identityOf(t, client.PID))
	eventually(t, "the tmux entry", func() bool { return len(s.Current().Registrations) == 1 })
	if got := nvimRegistrations(s); len(got) != 0 {
		t.Fatalf("an editor registered before one ran: %+v", got)
	}

	// Start nvim in the pane. Nothing about the pane's foreground reaches the tracker.
	script := filepath.Join(l.root, "run.sh")
	body := "#!/bin/sh\nset -m\ncd " + l.work + "\n" + "env -i"
	for _, entry := range l.env {
		body += " '" + entry + "'"
	}
	body += " " + nvimBinary() + " --clean a.txt\nexec sleep 300\n"
	if err := os.WriteFile(script, []byte(body), 0o700); err != nil {
		t.Fatal(err)
	}
	lab.Tmux("respawn-pane", "-k", "-t", "main", script)
	reg := waitRegistration(t, s, "the editor in the pane", hasBuffers(l.file("a.txt")))
	if reg.TmuxPaneID != paneID {
		t.Fatalf("tmux pane %q, want %q", reg.TmuxPaneID, paneID)
	}
	if got := len(s.Current().Registrations); got != 2 {
		t.Fatalf("%d registrations, want the tmux client and the editor", got)
	}

	// The action is accepted for the client's terminal and refused for another one.
	open := remotetool.Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID,
		RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, AbsoluteRemotePath: l.file("b.txt"), OpenMode: "vertical_split"}
	if err := s.HostAction(open, remotetool.HostPTY{TTY: "/dev/null"}); err == nil {
		t.Fatal("an action from another terminal was accepted")
	}
	if err := s.HostAction(open, remotetool.HostPTY{TTY: client.TTY}); err != nil {
		t.Fatalf("host action from the client's terminal: %v", err)
	}
	waitRegistration(t, s, "b.txt open", hasBuffers(l.file("b.txt")))
	if err := s.Action(remotetool.Request{Method: "tool.nvim.open", Address: reg.Address, RegistrationID: reg.RegistrationID,
		RegistrationGeneration: reg.RegistrationGeneration, CapabilityID: reg.CapabilityID, AbsoluteRemotePath: l.file("c.txt")}); err != nil {
		t.Fatalf("action: %v", err)
	}
	waitRegistration(t, s, "c.txt open", hasBuffers(l.file("c.txt")))

	// Quit the editor: the pane stays, the registration goes.
	lab.Tmux("send-keys", "-t", "main", ":qa!", "Enter")
	eventually(t, "the registration to go", func() bool { return len(nvimRegistrations(s)) == 0 })
	if got := len(s.Current().Registrations); got != 1 {
		t.Fatalf("%d registrations, want only the tmux client", got)
	}
}

// A freshly started Neovim takes the screen before its server listens, so the first attempt can
// find no socket; the discoverer tries again shortly instead of waiting for the next edge.
func TestAttachRetriesWhileTheServerIsNotListeningYet(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	s := newService(t)
	sys := realSystem()
	var misses atomic.Int32
	sockets := sys.sockets
	sys.sockets = func(pid int) ([]string, error) {
		if misses.Add(1) <= 2 {
			return nil, nil // not listening yet
		}
		return sockets(pid)
	}
	sys.glob = func(string) ([]string, error) { return nil, nil }
	d := newDiscoverer(s, sys)
	d.retryDelays = []time.Duration{5 * time.Millisecond, 5 * time.Millisecond, 5 * time.Millisecond}
	go d.run()
	d.Foreground(identityOf(t, e.leader))
	waitRegistration(t, s, "the registration after retries", hasBuffers(l.file("a.txt")))
}

// Two Ibudo panes can follow one editor, for example two tmux clients on one session. Each keeps
// its own change notifications, and one leaving does not silence the other.
func TestTwoDiscoverersOnOneEditorEachStayCurrent(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	sA, dA := attached(t)
	sB, dB := attached(t)
	dA.Foreground(identityOf(t, e.leader))
	waitRegistration(t, sA, "A's registration", hasBuffers(l.file("a.txt")))
	dB.Foreground(identityOf(t, e.leader))
	waitRegistration(t, sB, "B's registration", hasBuffers(l.file("a.txt")))

	e.type_(t, ":edit b.txt\r")
	waitRegistration(t, sA, "A follows the edit", hasBuffers(l.file("a.txt"), l.file("b.txt")))
	waitRegistration(t, sB, "B follows the edit", hasBuffers(l.file("a.txt"), l.file("b.txt")))

	dB.Foreground(foreground.Identity{})
	eventually(t, "B's registration to go", func() bool { return len(nvimRegistrations(sB)) == 0 })
	e.type_(t, ":edit c.txt\r")
	waitRegistration(t, sA, "A still follows edits", hasBuffers(l.file("a.txt"), l.file("b.txt"), l.file("c.txt")))
	// B attached last and set the channel; once B is gone it is A's again.
	if got := lua(t, e, "local c = vim.g.ibudo_channel; return c ~= nil and vim.api.nvim_get_chan_info(c).id ~= nil and vim.tbl_count(_G.__ibudo_channels) == 1"); got != true {
		t.Fatalf("vim.g.ibudo_channel after B let go: %v", lua(t, e, "return { vim.g.ibudo_channel, vim.tbl_keys(_G.__ibudo_channels) }"))
	}
}

func TestEditorRequestsReachTheForwarderWithTheEntrysIdentity(t *testing.T) {
	t.Parallel()
	l := newLab(t)
	e := l.startNvim(t, "a.txt")
	s, d := attached(t)
	forwarded := make(chan remotetool.Request, 2)
	forward := func(r remotetool.Request) (any, error) { forwarded <- r; return nil, nil }
	s.SetCommentForwarder(forward)
	s.SetOpenForwarder(forward)
	d.Foreground(identityOf(t, e.leader))
	reg := waitRegistration(t, s, "the registration", hasBuffers(l.file("a.txt")))

	call := func(method, arg string) []any {
		result, _ := lua(t, e, "return { pcall(vim.rpcrequest, vim.g.ibudo_channel, '"+method+"', "+arg+") }").([]any)
		return result
	}
	comment := "{ comment_id = 'c1', path = '" + l.file("a.txt") + "', start_line = 1, end_line = 2, selected_text = 'a', comment_text = 'note' }"
	if got := call("ibudo.comment", comment); len(got) != 2 || got[0] != true {
		t.Fatalf("comment reply %v", got)
	}
	r := <-forwarded
	if r.Method != remotetool.CommentMethod || r.RegistrationID != reg.RegistrationID || r.Address != reg.Address || r.CapabilityID != reg.CapabilityID || r.Sequence != 1 ||
		r.Comment == nil || r.Comment.CommentID != "c1" || r.Comment.StartLine != 1 || r.Comment.EndLine != 2 || r.Comment.CommentText != "note" {
		t.Fatalf("forwarded %+v %+v", r, r.Comment)
	}
	if got := call("ibudo.open_in_ibudo", "'"+l.file("a.txt")+"'"); len(got) != 2 || got[0] != true {
		t.Fatalf("open reply %v", got)
	}
	if r := <-forwarded; r.Method != remotetool.OpenInIbudoMethod || r.Sequence != 2 || r.AbsoluteRemotePath != l.file("a.txt") {
		t.Fatalf("forwarded %+v", r)
	}
	// A path that is not one of the editor's buffers is refused with its code.
	got := call("ibudo.open_in_ibudo", "'"+l.file("b.txt")+"'")
	if len(got) != 2 || got[0] != false || !strings.Contains(got[1].(string), "stale_tool_context") {
		t.Fatalf("unbuffered path reply %v", got)
	}
	if len(forwarded) != 0 {
		t.Fatal("refused request was forwarded")
	}
}

func TestEditorRequestsBeforeRegistrationAreNotAttached(t *testing.T) {
	t.Parallel()
	e := &editor{}
	for _, method := range []string{commentMethod, openMethod} {
		if _, err := e.onRequest(method, []any{"/x"}); err == nil || err.Error() != "not_attached" {
			t.Fatalf("%s: %v, want not_attached", method, err)
		}
	}
}

func TestCommentArgumentsAreCheckedStrictly(t *testing.T) {
	t.Parallel()
	good := map[string]any{"comment_id": "c", "path": "/p", "start_line": int64(1), "end_line": int64(3), "selected_text": "s", "comment_text": "t"}
	if c, ok := commentFrom([]any{good}); !ok || c.StartLine != 1 || c.EndLine != 3 || c.Path != "/p" {
		t.Fatalf("good comment: %+v %v", c, ok)
	}
	for name, mutate := range map[string]func(map[string]any){
		"missing key":   func(m map[string]any) { delete(m, "comment_text") },
		"string number": func(m map[string]any) { m["start_line"] = "1" },
		"float number":  func(m map[string]any) { m["end_line"] = 3.0 },
		"negative":      func(m map[string]any) { m["start_line"] = int64(-1) },
		"huge":          func(m map[string]any) { m["end_line"] = int64(1) << 40 },
		"number text":   func(m map[string]any) { m["comment_text"] = int64(5) },
	} {
		m := map[string]any{}
		for k, v := range good {
			m[k] = v
		}
		mutate(m)
		if _, ok := commentFrom([]any{m}); ok {
			t.Errorf("%s accepted", name)
		}
	}
	if _, ok := commentFrom([]any{good, good}); ok {
		t.Error("two arguments accepted")
	}
	if _, ok := commentFrom([]any{"text"}); ok {
		t.Error("non-map accepted")
	}
}
