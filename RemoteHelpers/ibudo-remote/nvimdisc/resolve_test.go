package nvimdisc

import (
	"errors"
	"io/fs"
	"testing"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/procinfo"
)

const me = 501

// fakeKernel is a process table the resolver reads instead of the real one.
type fakeKernel struct {
	infos    map[int]procinfo.Info
	exes     map[int]string
	children map[int][]int
	sockets  map[int][]string
	argv     map[int][]string
	env      map[int][]string
	globs    map[string][]string
}

func (k *fakeKernel) system() system {
	return system{
		euid: me,
		read: func(pid int) (procinfo.Info, error) {
			if info, ok := k.infos[pid]; ok {
				return info, nil
			}
			return procinfo.Info{}, fs.ErrNotExist
		},
		exe: func(pid int) (string, error) {
			if exe, ok := k.exes[pid]; ok {
				return exe, nil
			}
			return "", fs.ErrNotExist
		},
		children: func(pid int) ([]int, error) { return k.children[pid], nil },
		sockets: func(pid int) ([]string, error) {
			if paths, ok := k.sockets[pid]; ok {
				return paths, nil
			}
			return nil, errors.New("unreadable")
		},
		args: func(pid, _ int) ([]string, []string, error) {
			if argv, ok := k.argv[pid]; ok {
				return argv, k.env[pid], nil
			}
			return nil, nil, errors.New("no args")
		},
		identify: func(fg procinfo.Info) (foreground.Identity, error) {
			id := foreground.Identity{TTY: fg.TTY, PGID: fg.PGID}
			for pid, info := range k.infos {
				if info.PGID == fg.PGID && info.TTY == fg.TTY {
					p := foreground.Process{PID: pid, Start: info.Start, Exe: k.exes[pid]}
					id.Members = append(id.Members, p)
					if pid == fg.PGID {
						id.Leader = p
					}
				}
			}
			return id, nil
		},
		glob:     func(pattern string) ([]string, error) { return k.globs[pattern], nil },
		username: func() string { return "me" },
	}
}

// identity is the foreground job of tty made of the given pids, led by pgid.
func (k *fakeKernel) identity(pgid int, pids ...int) foreground.Identity {
	id := foreground.Identity{TTY: 7, PGID: pgid}
	for _, pid := range pids {
		p := foreground.Process{PID: pid, Start: k.infos[pid].Start, Exe: k.exes[pid]}
		id.Members = append(id.Members, p)
		if pid == pgid {
			id.Leader = p
		}
	}
	return id
}

func (k *fakeKernel) add(pid, pgid int, exe string, euid int, tty uint64) {
	k.infos[pid] = procinfo.Info{PID: pid, PGID: pgid, EUID: euid, UID: euid, TTY: tty, Start: "s" + string(rune('a'+pid%20))}
	k.exes[pid] = exe
}

func newKernel() *fakeKernel {
	return &fakeKernel{infos: map[int]procinfo.Info{}, exes: map[int]string{}, children: map[int][]int{}, sockets: map[int][]string{},
		argv: map[int][]string{}, env: map[int][]string{}, globs: map[string][]string{}}
}

func TestLeaderRule(t *testing.T) {
	t.Parallel()
	k := newKernel()
	k.add(100, 100, "/usr/bin/nvim", me, 7) // nvim leads its group: typed into directly
	k.add(200, 200, "/usr/bin/git", me, 7)  // git commit: the editor runs inside git's group
	k.add(201, 200, "/usr/bin/nvim", me, 7)
	k.add(300, 300, "/usr/bin/nvim", me+1, 7) // another user's editor
	k.add(400, 400, "/usr/bin/vim", me, 7)
	k.add(500, 500, "/usr/bin/nvim", me, 7)
	sy := k.system()

	for _, test := range []struct {
		name string
		id   foreground.Identity
		want bool
	}{
		{"leader nvim", k.identity(100, 100), true},
		{"editor inside git's group", k.identity(200, 200, 201), false},
		{"foreign euid", k.identity(300, 300), false},
		{"other program", k.identity(400, 400), false},
		{"leader exited", k.identity(999, 201), false},
	} {
		if _, ok := sy.target(test.id, nil); ok != test.want {
			t.Errorf("%s: attached %v, want %v", test.name, ok, test.want)
		}
	}

	stale := k.identity(500, 500)
	stale.Leader.Start = "another incarnation"
	if _, ok := sy.target(stale, nil); ok {
		t.Error("an identity whose leader was replaced attached")
	}
	if _, ok := sy.target(foreground.Identity{}, nil); ok {
		t.Error("the zero identity attached")
	}
}

func TestServerChildren(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name  string
		setup func(k *fakeKernel)
		want  int // 0: no server
	}{
		{"no child: the TUI is the server", func(k *fakeKernel) { k.sockets[100] = []string{"/s/100"} }, 100},
		{"one child is the server", func(k *fakeKernel) {
			k.add(101, 100, "/usr/bin/nvim", me, 0)
			k.children[100] = []int{101}
			k.sockets[101] = []string{"/s/101"}
		}, 101},
		{"two servers: skip", func(k *fakeKernel) {
			k.add(101, 101, "/usr/bin/nvim", me, 0)
			k.add(102, 102, "/usr/bin/nvim", me, 0)
			k.children[100] = []int{101, 102}
			k.sockets[101] = []string{"/s/101"}
			k.sockets[102] = []string{"/s/102"}
		}, 0},
		{"children that are not servers do not count", func(k *fakeKernel) {
			k.add(101, 101, "/usr/bin/nvim", me, 7)   // has a terminal: not a server
			k.add(102, 102, "/usr/bin/nvim", me+1, 0) // foreign euid
			k.add(103, 103, "/bin/sh", me, 0)         // not nvim
			k.children[100] = []int{101, 102, 103}
			k.sockets[100] = []string{"/s/100"}
		}, 100},
		{"two sockets: ambiguous", func(k *fakeKernel) { k.sockets[100] = []string{"/s/a", "/s/b"} }, 0},
		{"no socket anywhere", func(k *fakeKernel) { k.sockets[100] = nil; k.argv[100] = []string{"nvim"} }, 0},
	} {
		k := newKernel()
		k.add(100, 100, "/usr/bin/nvim", me, 7)
		test.setup(k)
		pid, socket, err := k.system().server(100)
		if (err == nil) != (test.want != 0) || (err == nil && pid != test.want) {
			t.Errorf("%s: pid %d, socket %q, err %v; want pid %d", test.name, pid, socket, err, test.want)
		}
	}
}

func TestSocketFallbacks(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name  string
		setup func(k *fakeKernel)
		want  string
	}{
		{"--listen argument", func(k *fakeKernel) { k.argv[100] = []string{"nvim", "--listen", "/run/n.sock"} }, "/run/n.sock"},
		{"--listen=path", func(k *fakeKernel) { k.argv[100] = []string{"nvim", "--listen=/run/n.sock"} }, "/run/n.sock"},
		{"relative --listen is no path we can vouch for", func(k *fakeKernel) { k.argv[100] = []string{"nvim", "--listen", "n.sock"} }, ""},
		{"default location under TMPDIR", func(k *fakeKernel) {
			k.argv[100] = []string{"nvim"}
			k.env[100] = []string{"TMPDIR=/var/t"}
			k.globs["/var/t/nvim.me/*/nvim.100.0"] = []string{"/var/t/nvim.me/x/nvim.100.0"}
		}, "/var/t/nvim.me/x/nvim.100.0"},
		{"default location under /tmp", func(k *fakeKernel) {
			k.argv[100] = []string{"nvim"}
			k.globs["/tmp/nvim.me/*/nvim.100.0"] = []string{"/tmp/nvim.me/x/nvim.100.0"}
		}, "/tmp/nvim.me/x/nvim.100.0"},
		{"two matches: ambiguous", func(k *fakeKernel) {
			k.argv[100] = []string{"nvim"}
			k.globs["/tmp/nvim.me/*/nvim.100.0"] = []string{"/a", "/b"}
		}, ""},
		{"the kernel's table wins over --listen", func(k *fakeKernel) {
			k.sockets[100] = []string{"/s/kernel"}
			k.argv[100] = []string{"nvim", "--listen", "/run/n.sock"}
		}, "/s/kernel"},
	} {
		k := newKernel()
		test.setup(k)
		got, err := k.system().socket(100)
		if got != test.want || (err == nil) != (test.want != "") {
			t.Errorf("%s: got %q, %v; want %q", test.name, got, err, test.want)
		}
	}
}

func TestDirectForegroundWinsOverTmuxPane(t *testing.T) {
	t.Parallel()
	k := newKernel()
	k.add(100, 100, "/usr/bin/nvim", me, 7) // in the pane's own foreground
	k.add(10, 10, "/bin/zsh", me, 9)        // the tmux pane's shell...
	k.infos[10] = procinfo.Info{PID: 10, PGID: 10, EUID: me, TTY: 9, TPGID: 20, Start: "pane"}
	k.add(20, 20, "/usr/bin/nvim", me, 9) // ...and the editor in its foreground
	k.infos[20] = procinfo.Info{PID: 20, PGID: 20, EUID: me, TTY: 9, TPGID: 20, Start: "ed"}
	sy := k.system()
	pane := &remotetool.TmuxPane{ClientTTY: "/dev/ttys1", PaneID: "%3", PID: 10}

	if got, ok := sy.target(k.identity(100, 100), pane); !ok || got.tui.PID != 100 || got.paneID != "" {
		t.Errorf("direct nvim with a tmux pane: %+v, %v; want the direct editor", got, ok)
	}
	// An editor that fails the rule is refused; the tmux pane does not stand in for it.
	k.add(300, 300, "/usr/bin/git", me, 7)
	k.add(301, 300, "/usr/bin/nvim", me, 7)
	if _, ok := sy.target(k.identity(300, 300, 301), nil); ok {
		t.Error("git's editor attached")
	}
	if got, ok := sy.target(k.identity(300, 300, 301), pane); ok {
		t.Errorf("a refused direct nvim fell back to the tmux pane: %+v", got)
	}
	// No nvim in the direct foreground: the tmux pane's foreground is the candidate.
	if got, ok := sy.target(k.identity(300, 300), pane); !ok || got.tui.PID != 20 || got.paneID != "%3" {
		t.Errorf("tmux pane: %+v, %v; want the pane's editor with its pane id", got, ok)
	}
	if _, ok := sy.target(foreground.Identity{}, nil); ok {
		t.Error("no inputs attached")
	}
	// The pane's foreground is its shell: nothing.
	k.infos[10] = procinfo.Info{PID: 10, PGID: 10, EUID: me, TTY: 9, TPGID: 10, Start: "pane"}
	if got, ok := sy.target(foreground.Identity{}, pane); ok {
		t.Errorf("a pane at its shell attached %+v", got)
	}
	// The pane's foreground editor is not its group's leader (a tool owns the group).
	k.add(30, 30, "/usr/bin/git", me, 9)
	k.infos[30] = procinfo.Info{PID: 30, PGID: 30, EUID: me, TTY: 9, TPGID: 30, Start: "git"}
	k.add(31, 30, "/usr/bin/nvim", me, 9)
	k.infos[10] = procinfo.Info{PID: 10, PGID: 10, EUID: me, TTY: 9, TPGID: 30, Start: "pane"}
	if got, ok := sy.target(foreground.Identity{}, pane); ok {
		t.Errorf("an editor inside git's group in a pane attached %+v", got)
	}
}

func TestContextRequestKeepsPathsOnly(t *testing.T) {
	t.Parallel()
	var bufs []any
	for i := 0; i < 20; i++ {
		bufs = append(bufs, "/work/f"+string(rune('a'+i)))
	}
	bufs = append(bufs, "relative", "/", "/work/../x", 7)
	request, err := contextRequest(map[string]any{"cwd": "/work", "cur": "/work/fa", "bufs": bufs}, 42)
	if err != nil {
		t.Fatal(err)
	}
	if *request.CWD != "/work" || *request.CurrentFile != "/work/fa" || request.ForegroundProcessID != 42 {
		t.Errorf("request %+v", request)
	}
	if len(request.Buffers) != 16 {
		t.Errorf("%d buffers, want the first 16", len(request.Buffers))
	}
	request, err = contextRequest(map[string]any{"cwd": "relative", "cur": "", "bufs": []any{"/a", "name with\nnewline"}}, 1)
	if err != nil || request.CWD != nil || request.CurrentFile != nil || len(request.Buffers) != 1 {
		t.Errorf("request %+v, %v: invalid paths must be dropped", request, err)
	}
	if _, err := contextRequest("nope", 1); err == nil {
		t.Error("malformed context accepted")
	}
}
