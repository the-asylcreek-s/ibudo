package server

import (
	"encoding/json"
	"path/filepath"
	"testing"

	"ibudo-remote/hosttools"
)

func TestToolCWD(t *testing.T) {
	t.Parallel()
	session, other := hosttools.Address{}, hosttools.Address{}
	session.RemoteCapabilitySessionID, other.RemoteCapabilitySessionID = "session", "other"
	ptr := func(s string) *string { return &s }
	registration := func(kind string, from hosttools.Address, current bool, cwd *string) hosttools.Registration {
		address := hosttools.Address{ToolKind: kind}
		address.SessionAddress = from.SessionAddress
		return hosttools.Registration{IsCurrent: current, CWD: cwd, Address: address}
	}
	for _, tc := range []struct {
		name          string
		registrations []hosttools.Registration
		want          string
	}{
		{"none", nil, ""},
		{"tmux", []hosttools.Registration{registration("tmux", session, true, ptr("/t"))}, "/t"},
		{"nvim beats tmux", []hosttools.Registration{
			registration("tmux", session, true, ptr("/t")), registration("nvim", session, true, ptr("/n"))}, "/n"},
		{"not current", []hosttools.Registration{registration("nvim", session, false, ptr("/n"))}, ""},
		{"another session", []hosttools.Registration{registration("nvim", other, true, ptr("/n"))}, ""},
		{"relative cwd", []hosttools.Registration{registration("nvim", session, true, ptr("n"))}, ""},
		{"nil cwd", []hosttools.Registration{registration("nvim", session, true, nil)}, ""},
		{"trailing slash is cleaned", []hosttools.Registration{registration("tmux", session, true, ptr("/t/"))}, "/t"},
		{"an unusable nvim falls through to tmux", []hosttools.Registration{
			registration("nvim", session, true, ptr("n")), registration("tmux", session, true, ptr("/t"))}, "/t"},
		{"two current nvim fall through to tmux", []hosttools.Registration{
			registration("nvim", session, true, ptr("/n1")), registration("nvim", session, true, ptr("/n2")),
			registration("tmux", session, true, ptr("/t"))}, "/t"},
		{"two current of every kind", []hosttools.Registration{
			registration("nvim", session, true, ptr("/n1")), registration("nvim", session, true, ptr("/n2")),
			registration("tmux", session, true, ptr("/t1")), registration("tmux", session, true, ptr("/t2"))}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			snapshot := hosttools.Snapshot{Address: session.SessionAddress, Registrations: tc.registrations}
			if got := toolCWD(snapshot); got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}

func TestSessionLinkOpenUsesTheToolFolder(t *testing.T) {
	f := newLinkFixture(t)
	register := func(t *testing.T, tools *hosttools.Session, pid int, kind, instance, cwd string) hosttools.Registration {
		t.Helper()
		request := hosttools.Request{Address: hosttools.Address{SessionAddress: tools.Snapshot().Address, ToolKind: kind, ToolInstanceID: instance, ToolGeneration: 1}, CWD: &cwd}
		if kind == "tmux" {
			request.SocketPath, request.ClientID = "/tmux-fixture.sock", "/dev/ttys-fixture"
			if err := json.Unmarshal([]byte(`{"tmux":{"serverID":"server","sessionID":"$1","windowID":"@1","paneID":"%1","targets":[]}}`), &request); err != nil {
				t.Fatal(err)
			}
		} else {
			request.RPCPath, request.ProcessID = "/nvim-fixture.sock", pid
		}
		registered, err := tools.Service().RegisterOwned(request, nil)
		if err != nil {
			t.Fatal(err)
		}
		return registered
	}
	open := func(t *testing.T, setup func(t *testing.T, tools *hosttools.Session, pid int), text, cwd string) (path, root string) {
		t.Helper()
		s, _ := hostToolFixture(t)
		h := s.host
		seedSession(t, h, paneCreateSnapshot())
		sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '/work/p1', ?) WHERE id = 'p1'`, f.root)
		t.Setenv("TMUX", "")
		c := connectTest(t, s)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "p1", HostDefaults: true})
		attached := c.kind(t, "snapshot")
		s.mu.Lock()
		tools := s.terminals["p1"].tools
		s.mu.Unlock()
		if tools == nil {
			t.Fatal("missing owner tool bridge")
		}
		setReportedCWD(h, "p1", f.root)
		if setup != nil {
			setup(t, tools, attached.PID)
		}
		pinSessionIDs(t, h, "N1")
		reply, code := runCommand(h, "c1", "link.open", linkArguments("t1", "p1", text, cwd))
		if code != "" {
			t.Fatal(code)
		}
		return previewLocationOf(t, h, reply.Created["paneID"])
	}
	sub := filepath.Join(f.root, "sub")

	t.Run("the tmux folder, with no folder sent", func(t *testing.T) {
		path, root := open(t, func(t *testing.T, tools *hosttools.Session, pid int) {
			register(t, tools, pid, "tmux", "tmux", sub)
		}, "b.txt", "")
		if path != filepath.Join(sub, "b.txt") || root != sub {
			t.Fatal(path, root)
		}
	})
	t.Run("nvim beats tmux", func(t *testing.T) {
		path, root := open(t, func(t *testing.T, tools *hosttools.Session, pid int) {
			register(t, tools, pid, "tmux", "tmux", f.outside)
			register(t, tools, pid, "nvim", "nvim", sub)
		}, "b.txt", "")
		if path != filepath.Join(sub, "b.txt") || root != sub {
			t.Fatal(path, root)
		}
	})
	t.Run("a folder the app sends is ignored", func(t *testing.T) {
		path, root := open(t, func(t *testing.T, tools *hosttools.Session, pid int) {
			register(t, tools, pid, "tmux", "tmux", sub)
		}, "b.txt", f.outside)
		if path != filepath.Join(sub, "b.txt") || root != sub {
			t.Fatal(path, root)
		}
	})
	t.Run("after the tool goes, the shell folder", func(t *testing.T) {
		path, root := open(t, func(t *testing.T, tools *hosttools.Session, pid int) {
			registered := register(t, tools, pid, "tmux", "tmux", f.outside)
			tools.Service().Unregister(registered.RegistrationID)
		}, "sub/b.txt", "")
		if path != filepath.Join(sub, "b.txt") || root != f.root {
			t.Fatal(path, root)
		}
	})
}
