package remotetool

import (
	"context"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/tmuxtest"
	"ibudo-remote/procinfo"
)

func eventually(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(3 * time.Millisecond)
	}
}

func TestTmuxSocketCandidates(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name string
		argv []string
		env  []string
		want []string
	}{
		{"absolute -S", []string{"tmux", "-S", "/run/t.sock", "attach"}, nil, []string{"/run/t.sock"}},
		{"-S glued to the flag", []string{"tmux", "-S/run/t.sock"}, nil, []string{"/run/t.sock"}},
		{"-S is cleaned", []string{"tmux", "-S", "/run/x/../t.sock"}, nil, []string{"/run/t.sock"}},
		{"relative -S is dropped", []string{"tmux", "-S", "rel.sock", "attach"}, []string{"TMUX=/tmp/tmux-501/default,1,0"}, nil},
		{"-S wins over -L and $TMUX", []string{"tmux", "-L", "x", "-S", "/s"}, []string{"TMUX=/tmp/other,1,0"}, []string{"/s"}},
		{"-L label", []string{"tmux", "-L", "work", "attach"}, nil, []string{"/tmp/tmux-501/work"}},
		{"-L wins over $TMUX", []string{"tmux", "-L", "work"}, []string{"TMUX=/tmp/other,1,0"}, []string{"/tmp/tmux-501/work"}},
		{"TMUX_TMPDIR", []string{"tmux", "-L", "work"}, []string{"TMUX_TMPDIR=/var/t"}, []string{"/var/t/tmux-501/work"}},
		{"flags before the command", []string{"tmux", "-2u", "-f", "/dev/null", "-L", "a", "new"}, nil, []string{"/tmp/tmux-501/a"}},
		{"flags after the command belong to it", []string{"tmux", "attach", "-L", "a"}, nil, []string{"/tmp/tmux-501/default"}},
		{"$TMUX then the default label", []string{"tmux", "attach"}, []string{"TMUX=/tmp/tmux-501/main,123,0"}, []string{"/tmp/tmux-501/main", "/tmp/tmux-501/default"}},
		{"default label", []string{"tmux"}, nil, []string{"/tmp/tmux-501/default"}},
		{"relative $TMUX is dropped", []string{"tmux"}, []string{"TMUX=rel,1,0"}, []string{"/tmp/tmux-501/default"}},
	} {
		if got := tmuxSocketCandidates(test.argv, test.env, 501); !slices.Equal(got, test.want) {
			t.Errorf("%s: got %q, want %q", test.name, got, test.want)
		}
	}
}

func TestCheckTmuxSocketDirectoryChain(t *testing.T) {
	t.Parallel()
	root, err := os.MkdirTemp("/tmp", "ibt-chain-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	listen := func(directory string) string {
		t.Helper()
		path := filepath.Join(directory, "s")
		listener, err := net.Listen("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { listener.Close() })
		return path
	}
	directory := func(name string, mode os.FileMode) string {
		t.Helper()
		path := filepath.Join(root, name)
		if err := os.Mkdir(path, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(path, mode); err != nil {
			t.Fatal(err)
		}
		return path
	}
	private := listen(directory("private", 0o700))
	if err := checkTmuxSocket(private); err != nil {
		t.Errorf("private directory rejected: %v", err)
	}
	if err := checkTmuxSocket(listen(directory("sticky", os.ModeSticky|0o777))); err != nil {
		t.Errorf("sticky world-writable directory rejected: %v", err)
	}
	if err := checkTmuxSocket(listen(directory("shared", 0o777))); err == nil {
		t.Error("world-writable directory without the sticky bit accepted")
	}
	groupWritable := directory("group", 0o775)
	if err := checkTmuxSocket(listen(groupWritable)); err == nil {
		t.Error("group-writable directory accepted")
	}
	// The whole chain counts, not only the parent.
	inner := filepath.Join(groupWritable, "inner")
	if err := os.Mkdir(inner, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := checkTmuxSocket(listen(inner)); err == nil {
		t.Error("directory below a group-writable one accepted")
	}
	if err := checkTmuxSocket(filepath.Join(root, "private", "missing")); err == nil {
		t.Error("missing socket accepted")
	}
	plain := filepath.Join(root, "private", "plain")
	if err := os.WriteFile(plain, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := checkTmuxSocket(plain); err == nil {
		t.Error("regular file accepted as a socket")
	}
}

// member describes the tmux client process the way a foreground Identity does.
func member(t *testing.T, pid int) foreground.Process {
	t.Helper()
	info, err := procinfo.Read(pid)
	if err != nil {
		t.Fatal(err)
	}
	exe, err := procinfo.Executable(pid)
	if err != nil {
		t.Fatal(err)
	}
	return foreground.Process{PID: pid, Start: info.Start, Exe: exe}
}

func TestResolveTmuxClient(t *testing.T) {
	t.Parallel()
	lab := tmuxtest.New(t)
	serverPID := lab.ServerPID()
	check := func(client *tmuxtest.Client, session string) {
		t.Helper()
		got, err := resolveTmuxClient(context.Background(), member(t, client.PID))
		if err != nil {
			t.Fatal(err)
		}
		if got.tty != client.TTY || got.session != lab.SessionID(session) || got.serverPID != serverPID || got.socket != lab.Socket {
			t.Fatalf("resolved %+v for client %+v of %s", got, client, session)
		}
	}
	first := lab.Attach("main")
	check(first, "main")

	first.Detach() // reattach: a new client process
	reattached := lab.Attach("main")
	if reattached.PID == first.PID {
		t.Fatal("test needs a new client process")
	}
	check(reattached, "main")

	// Several clients on one server, in one session and in another.
	lab.Tmux("new-session", "-d", "-s", "other", "sleep 300")
	sameSession, otherSession := lab.Attach("main"), lab.Attach("other")
	check(reattached, "main")
	check(sameSession, "main")
	check(otherSession, "other")
}

// A plain tmux, or one given only -L, names no socket path: the discoverer must find it in tmux's
// default directory, which on macOS is reachable as both /tmp and /private/tmp.
func TestResolveTmuxClientByLabel(t *testing.T) {
	t.Parallel()
	lab := tmuxtest.NewLabelled(t)
	client := lab.Attach("main")
	got, err := resolveTmuxClient(context.Background(), member(t, client.PID))
	if err != nil {
		t.Fatal(err)
	}
	if got.tty != client.TTY || got.serverPID != lab.ServerPID() {
		t.Fatalf("resolved %+v for client %+v", got, client)
	}
}

const impostorEnvironment = "IBUDO_TEST_IMPOSTOR"

// impostor is a process whose argv names socket as a tmux client's would, but which is no client.
func impostor(t *testing.T, socket string) *exec.Cmd {
	t.Helper()
	// The test binary stands in: it sleeps before parsing its arguments, so any argv will do.
	cmd := &exec.Cmd{Path: os.Args[0], Args: []string{"tmux", "-S", socket, "30"}, Env: append(os.Environ(), impostorEnvironment+"=1")}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cmd.Process.Kill(); cmd.Wait() })
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(3 * time.Millisecond) {
		argv, _, err := procinfo.Args(cmd.Process.Pid, 1<<20)
		if err == nil && len(argv) == 4 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("impostor arguments %q: %v", argv, err)
		}
	}
	return cmd
}

func TestResolveTmuxClientFailsClosed(t *testing.T) {
	t.Parallel()
	lab, other := tmuxtest.New(t), tmuxtest.New(t)
	lab.Attach("main")
	other.Attach("main")
	for name, socket := range map[string]string{"another server": other.Socket, "a missing socket": filepath.Join(lab.Dir, "none")} {
		cmd := impostor(t, socket)
		m := member(t, cmd.Process.Pid)
		m.Exe = lab.Bin
		if got, err := resolveTmuxClient(context.Background(), m); err == nil {
			t.Errorf("%s: resolved %+v for a process that is no client", name, got)
		}
	}
}

func tmuxIdentity(t *testing.T, client *tmuxtest.Client) foreground.Identity {
	t.Helper()
	m := member(t, client.PID)
	return foreground.Identity{TTY: 1, PGID: client.PID, Leader: m, Members: []foreground.Process{m}}
}

func discoveryFixture(t *testing.T) (*Service, *tmuxtest.Lab) {
	t.Helper()
	lab := tmuxtest.New(t)
	s, _ := fixture(t)
	s.Foreground().Add(NewTmuxDiscoverer(s, NewTmuxHub()))
	return s, lab
}

func tmuxRegistrations(s *Service) []Registration {
	var out []Registration
	for _, r := range s.Observation().Registrations {
		if r.Address.ToolKind == "tmux" {
			out = append(out, r)
		}
	}
	return out
}

func waitRegistration(t *testing.T, s *Service, ok func(Registration) bool) Registration {
	t.Helper()
	var found Registration
	eventually(t, "owned tmux registration", func() bool {
		for _, r := range tmuxRegistrations(s) {
			if ok(r) {
				found = r
				return true
			}
		}
		return false
	})
	return found
}

func hasTarget(r Registration, kind, name string) bool {
	return slices.ContainsFunc(r.Tmux.Targets, func(target Target) bool { return target.Kind == kind && target.Name == name })
}

func TestForegroundTmuxClientRegistersAndClears(t *testing.T) {
	t.Parallel()
	for _, clear := range []struct {
		name     string
		identity func() foreground.Identity
	}{
		{"zero identity", func() foreground.Identity { return foreground.Identity{} }},
		{"job without tmux", func() foreground.Identity {
			return foreground.Identity{TTY: 1, PGID: 4242, Members: []foreground.Process{{PID: 4242, Start: "s", Exe: "/bin/zsh"}}}
		}},
	} {
		t.Run(clear.name, func(t *testing.T) {
			t.Parallel()
			s, lab := discoveryFixture(t)
			client := lab.Attach("main")
			s.Foreground().Update(tmuxIdentity(t, client))
			reg := waitRegistration(t, s, func(r Registration) bool { return len(r.Tmux.Targets) > 0 })
			if reg.Tmux.ServerID != strconv.Itoa(lab.ServerPID()) || reg.Tmux.SessionID != lab.SessionID("main") {
				t.Fatalf("registration %+v", reg.Tmux)
			}
			if !hasTarget(reg, "session", "main") || len(reg.Tmux.Targets) != 3 {
				t.Fatalf("targets %+v", reg.Tmux.Targets)
			}
			if pid, tty, ok := s.TmuxAnchor(client.TTY); !ok || pid <= 0 || !strings.HasPrefix(tty, "/dev/") {
				t.Fatalf("anchor %d %q %v", pid, tty, ok)
			}
			if len(lab.ControlClients()) != 1 {
				t.Fatalf("control clients %v", lab.ControlClients())
			}

			lab.Tmux("rename-session", "-t", "main", "renamed")
			waitRegistration(t, s, func(r Registration) bool { return hasTarget(r, "session", "renamed") })

			controls := lab.ControlClients()
			s.Foreground().Update(clear.identity())
			eventually(t, "registration removed", func() bool { return len(tmuxRegistrations(s)) == 0 })
			if _, _, ok := s.TmuxAnchor(client.TTY); ok {
				t.Fatal("anchor outlived the registration")
			}
			eventually(t, "watch released", func() bool { return len(lab.ControlClients()) == 0 && gone(controls[0]) })
		})
	}
}

func gone(pid int) bool {
	info, err := procinfo.Read(pid)
	return err != nil || info.Inactive
}

func TestForegroundReattachSwitchesRegistration(t *testing.T) {
	t.Parallel()
	s, lab := discoveryFixture(t)
	first := lab.Attach("main")
	s.Foreground().Update(tmuxIdentity(t, first))
	old := waitRegistration(t, s, func(Registration) bool { return true })
	first.Detach()
	second := lab.Attach("main")
	s.Foreground().Update(tmuxIdentity(t, second))
	waitRegistration(t, s, func(r Registration) bool { return r.RegistrationID != old.RegistrationID })
	eventually(t, "the old registration is gone", func() bool { return len(tmuxRegistrations(s)) == 1 })
	// One instance per discoverer, with a rising generation, keeps the generation table small.
	if r := tmuxRegistrations(s)[0]; r.Address.ToolInstanceID != old.Address.ToolInstanceID || r.Address.ToolGeneration <= old.Address.ToolGeneration {
		t.Fatalf("registration %+v after %+v", r, old)
	}
	if _, _, ok := s.TmuxAnchor(second.TTY); !ok {
		t.Fatal("no anchor for the new client")
	}
}

func TestCloseUnregistersAndReleasesTheWatch(t *testing.T) {
	t.Parallel()
	s, lab := discoveryFixture(t)
	client := lab.Attach("main")
	s.Foreground().Update(tmuxIdentity(t, client))
	waitRegistration(t, s, func(Registration) bool { return true })
	controls := lab.ControlClients()
	s.Close()
	eventually(t, "watch released", func() bool { return len(controls) == 1 && gone(controls[0]) })
	s.mu.Lock()
	entries := len(s.entries)
	s.mu.Unlock()
	if entries != 0 {
		t.Fatal("entries survived Close")
	}
	s.Foreground().Update(tmuxIdentity(t, client)) // a closed service ignores the tracker
	time.Sleep(50 * time.Millisecond)
	if got := lab.ControlClients(); len(got) != 0 {
		t.Fatalf("a closed service started a watch: %v", got)
	}
}

func TestForegroundTmuxAmbiguousIdentityRegistersNothing(t *testing.T) {
	t.Parallel()
	s, lab := discoveryFixture(t)
	lab.Attach("main")
	// A tmux process that is not a client of the socket it names.
	cmd := impostor(t, lab.Socket)
	m := member(t, cmd.Process.Pid)
	m.Exe = lab.Bin
	s.Foreground().Update(foreground.Identity{TTY: 1, PGID: m.PID, Leader: m, Members: []foreground.Process{m}})
	time.Sleep(200 * time.Millisecond)
	if len(tmuxRegistrations(s)) != 0 || len(lab.ControlClients()) != 0 {
		t.Fatal("registered a client that could not be identified")
	}
}

func TestSwitchClientMovesTheWatchToTheNewSession(t *testing.T) {
	t.Parallel()
	s, lab := discoveryFixture(t)
	lab.Tmux("new-session", "-d", "-s", "other", "sleep 300")
	main, other := lab.SessionID("main"), lab.SessionID("other")
	client := lab.Attach("main")
	s.Foreground().Update(tmuxIdentity(t, client))
	waitRegistration(t, s, func(r Registration) bool { return r.Tmux != nil && r.Tmux.SessionID == main })

	lab.Tmux("switch-client", "-c", client.TTY, "-t", "other")
	waitRegistration(t, s, func(r Registration) bool { return r.Tmux != nil && r.Tmux.SessionID == other })
	eventually(t, "the control client follows to the new session", func() bool {
		rows := strings.Split(lab.Tmux("list-clients", "-F", "#{client_control_mode} #{session_id}"), "\n")
		return slices.Contains(rows, "1 "+other) && !slices.Contains(rows, "1 "+main)
	})
}

func TestKickedControlClientIsReplacedWhileTheClientStaysInFront(t *testing.T) {
	t.Parallel()
	s, lab := discoveryFixture(t)
	client := lab.Attach("main")
	s.Foreground().Update(tmuxIdentity(t, client))
	first := waitRegistration(t, s, func(Registration) bool { return true })
	eventually(t, "a control client", func() bool { return len(lab.ControlClients()) == 1 })
	kicked := lab.ControlClients()[0]

	// Another client detaches everyone else, our control client included; the human client and
	// so the foreground job stay the same, and no foreground edge comes.
	lab.Tmux("detach-client", "-a", "-t", client.TTY)
	eventually(t, "a new control client", func() bool {
		controls := lab.ControlClients()
		return len(controls) == 1 && controls[0] != kicked
	})
	again := waitRegistration(t, s, func(r Registration) bool { return r.RegistrationID != first.RegistrationID })
	if again.Tmux == nil || again.Tmux.SessionID != first.Tmux.SessionID {
		t.Fatalf("registration after the kick: %+v", again)
	}
}
