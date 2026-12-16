package foreground

import (
	"errors"
	"strings"
	"testing"

	"ibudo-remote/procinfo"
)

func TestKernelCWD(t *testing.T) {
	t.Parallel()
	const (
		euid      = 501
		paneShell = 100
	)
	type process struct {
		info procinfo.Info
		exe  string
		cwd  string
		err  error
	}
	shell := func(pid int, exe, cwd string) process {
		return process{info: procinfo.Info{PID: pid, UID: euid, EUID: euid, Start: "s"}, exe: exe, cwd: cwd}
	}
	cases := []struct {
		name         string
		processes    []process
		leader       int
		reports      bool
		restartAfter int // pid whose Start changes after its cwd is read; 0 = none
		notDir       bool
		want         string
	}{
		{name: "non-reporting pane shell in front", processes: []process{shell(paneShell, "/bin/zsh", "/home/a")}, leader: paneShell, want: "/home/a"},
		{name: "login shell name", processes: []process{shell(paneShell, "-zsh", "/home/a")}, leader: paneShell, want: "/home/a"},
		{name: "reporting pane shell in front clears", processes: []process{shell(paneShell, "/bin/zsh", "/home/a")}, leader: paneShell, reports: true},
		{name: "subshell in front of a reporting shell", processes: []process{shell(paneShell, "/bin/zsh", "/home/a"), shell(200, "/bin/bash", "/srv/b")}, leader: 200, reports: true, want: "/srv/b"},
		{name: "subshell in front of a non-reporting shell", processes: []process{shell(paneShell, "/bin/sh", "/home/a"), shell(200, "/bin/dash", "/srv/b")}, leader: 200, want: "/srv/b"},
		{name: "non-shell leader falls back to the pane shell", processes: []process{shell(paneShell, "/bin/sh", "/home/a"), shell(200, "/usr/bin/vim", "/srv/b")}, leader: 200, want: "/home/a"},
		{name: "non-shell leader over a reporting shell clears", processes: []process{shell(paneShell, "/bin/zsh", "/home/a"), shell(200, "/usr/bin/vim", "/srv/b")}, leader: 200, reports: true},
		{name: "foreign uid shell is not trusted", processes: []process{shell(paneShell, "/bin/sh", "/home/a"), {info: procinfo.Info{PID: 200, UID: 0, EUID: 0, Start: "s"}, exe: "/bin/bash", cwd: "/root"}}, leader: 200, want: "/home/a"},
		{name: "setuid shell is not trusted", processes: []process{shell(paneShell, "/bin/sh", "/home/a"), {info: procinfo.Info{PID: 200, UID: euid, EUID: 0, Start: "s"}, exe: "/bin/bash", cwd: "/root"}}, leader: 200, want: "/home/a"},
		{name: "reused pid", processes: []process{shell(paneShell, "/bin/sh", "/home/a")}, leader: paneShell, restartAfter: paneShell},
		{name: "deleted directory", processes: []process{{info: procinfo.Info{PID: paneShell, UID: euid, EUID: euid, Start: "s"}, exe: "/bin/sh", err: procinfo.ErrCWDDeleted}}, leader: paneShell},
		{name: "directory gone", processes: []process{shell(paneShell, "/bin/sh", "/home/a")}, leader: paneShell, notDir: true},
		{name: "relative path", processes: []process{shell(paneShell, "/bin/sh", "a/b")}, leader: paneShell},
		{name: "control character", processes: []process{shell(paneShell, "/bin/sh", "/a\nb")}, leader: paneShell},
		{name: "invalid utf-8", processes: []process{shell(paneShell, "/bin/sh", "/a\xffb")}, leader: paneShell},
		{name: "too long", processes: []process{shell(paneShell, "/bin/sh", "/"+strings.Repeat("a", maximumCWDBytes))}, leader: paneShell},
		{name: "tmux in front", processes: []process{shell(paneShell, "/bin/sh", "/home/a"), shell(200, "/usr/bin/tmux", "/srv/b")}, leader: 200},
		{name: "nvim in front", processes: []process{shell(paneShell, "/bin/sh", "/home/a"), shell(200, "/usr/bin/nvim", "/srv/b")}, leader: 200, reports: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			byPID := map[int]process{}
			for _, p := range tc.processes {
				byPID[p.info.PID] = p
			}
			reads := map[int]int{}
			kernel := CWDKernel{
				EUID: euid,
				Read: func(pid int) (procinfo.Info, error) {
					p, ok := byPID[pid]
					if !ok {
						return procinfo.Info{}, errors.New("gone")
					}
					reads[pid]++
					if pid == tc.restartAfter && reads[pid] > 1 {
						p.info.Start = "reused"
					}
					return p.info, nil
				},
				Cwd:        func(pid int) (string, error) { return byPID[pid].cwd, byPID[pid].err },
				Executable: func(pid int) (string, error) { return byPID[pid].exe, nil },
				IsDir:      func(string) bool { return !tc.notDir },
			}
			got := kernel.KernelCWD(byPID[tc.leader].info, paneShell, tc.reports)
			if got != tc.want {
				t.Fatalf("KernelCWD = %q, want %q", got, tc.want)
			}
		})
	}
}
