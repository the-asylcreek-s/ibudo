package main

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestCommandEnvironmentAndReconnect(t *testing.T) {
	for _, kind := range []string{"direct", "shell"} {
		t.Run(kind, func(t *testing.T) {
			s := testServer(t)
			cwd, _ := filepath.EvalSymlinks(t.TempDir())
			bin := t.TempDir()
			script := "#!/bin/sh\nprintf '\\nRESULT:%s|%s|%s|%s\\n' \"$PWD\" \"$CUSTOM\" \"$1\" \"$2\"\nread answer\nprintf '\\nAFTER:%s:%s\\n' \"$CUSTOM\" \"$answer\"\nread answer\n"
			if err := os.WriteFile(filepath.Join(bin, "test-command"), []byte(script), 0700); err != nil {
				t.Fatal(err)
			}
			command := &launchCommand{Kind: "direct", Arguments: []string{"test-command", "two words", "$literal;*"}}
			if kind == "shell" {
				command = &launchCommand{Kind: "shell", Value: "test-command 'two words' '$literal;*'"}
			}
			r := request{Op: "attach", Backend: "ghostty", TerminalID: "custom", CWD: cwd, Cols: 100, Rows: 24, Command: command, Environment: map[string]string{"HOME": cwd, "PATH": bin, "CUSTOM": "original", "TERM": "custom-term"}}
			first := connectTest(t, s)
			first.send(t, r)
			snap := first.kind(t, "snapshot")
			want := "RESULT:" + cwd + "|original|two words|$literal;*"
			output := string(snap.Data)
			if !strings.Contains(output, want) {
				first.until(t, func(e event) bool { output += string(e.Data); return strings.Contains(output, want) })
			}
			first.conn.Close()
			next := connectTest(t, s)
			r.Command = &launchCommand{Kind: "direct", Arguments: []string{"/does/not/exist"}}
			r.Environment = map[string]string{"CUSTOM": "changed"}
			r.CWD = "/does/not/exist"
			next.send(t, r)
			restored := next.kind(t, "snapshot")
			if restored.PID != snap.PID || !strings.Contains(string(restored.Data), "original") {
				t.Fatalf("reattach changed process: %+v", restored)
			}
			next.send(t, request{Op: "input", Data: []byte("continued\r")})
			next.output(t, "AFTER:original:continued")
		})
	}
}

func TestLaunchReplacesAppBootIDWithServerID(t *testing.T) {
	s := testServer(t)
	s.id = "server-1"
	cmd, err := s.launch(request{Environment: map[string]string{serverIDEnvironmentKey: "app-launch", "PATH": "/bin"}})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(cmd.Env, serverIDEnvironmentKey+"=server-1") {
		t.Fatalf("env: %v", cmd.Env)
	}
	// Panes without local control have no ID to replace.
	cmd, err = s.launch(request{Environment: map[string]string{"PATH": "/bin"}})
	if err != nil {
		t.Fatal(err)
	}
	if len(cmd.Env) != 1 {
		t.Fatalf("env: %v", cmd.Env)
	}
}

func TestLaunchDefaultsAndFailures(t *testing.T) {
	s := testServer(t)
	env := map[string]string{"SHELL": "/bin/bash", "HOME": s.dir, "PATH": "/bin"}
	cmd, err := s.launch(request{Environment: env})
	if err != nil {
		t.Fatal(err)
	}
	if cmd.Path != "/bin/bash" || len(cmd.Args) != 1 || cmd.Args[0] != "-bash" || cmd.Dir != s.dir {
		t.Fatalf("default launch: %+v", cmd)
	}
	empty, err := s.launch(request{Environment: map[string]string{}})
	if err != nil || empty.Env == nil || len(empty.Env) != 0 {
		t.Fatalf("empty requested environment must not inherit server environment: %v", err)
	}
	for _, r := range []request{
		{Command: &launchCommand{Kind: "direct"}},
		{Command: &launchCommand{Kind: "shell", Value: " "}},
		{Command: &launchCommand{Kind: "unknown"}},
		{Command: &launchCommand{Kind: "direct", Arguments: []string{"sh"}}, Environment: map[string]string{"PATH": "/nonexistent"}},
		{Command: &launchCommand{Kind: "direct", Arguments: []string{"/does/not/exist"}}},
		{Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh"}}, CWD: "/does/not/exist"},
	} {
		r.Backend = "ghostty"
		r.TerminalID = "failure"
		if _, err := s.get(r, 80, 24); err == nil {
			t.Fatalf("accepted invalid launch: %+v", r)
		}
		if len(s.terminals) != 0 {
			t.Fatal("failed startup retained terminal")
		}
	}
}

func TestShellCommandLoadsLoginStartup(t *testing.T) {
	s := testServer(t)
	home := t.TempDir()
	if err := os.WriteFile(filepath.Join(home, ".zprofile"), []byte("export LOGIN_STARTUP=loaded\n"), 0600); err != nil {
		t.Fatal(err)
	}
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "login", Command: &launchCommand{Kind: "shell", Value: "/bin/zsh"}, Environment: map[string]string{"HOME": home, "ZDOTDIR": home, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color"}})
	c.kind(t, "snapshot")
	c.send(t, request{Op: "input", Data: []byte("printf '\\nSTARTUP:%s\\n' \"$LOGIN_STARTUP\"\r")})
	c.output(t, "STARTUP:loaded")
}

func TestScrollbackLimitAppliesOnCreation(t *testing.T) {
	s := testServer(t)
	command := &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", "seq -f L%05g 1 200; printf DONE; read answer"}}
	snapshot := func(id string, limit *uint64) string {
		c := connectTest(t, s)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24, Command: command, Environment: map[string]string{"PATH": "/usr/bin:/bin"}, ScrollbackLimit: limit})
		data := string(c.kind(t, "snapshot").Data)
		if !strings.Contains(data, "DONE") {
			c.output(t, "DONE")
			c.send(t, request{Op: "snapshot"})
			data = string(c.kind(t, "snapshot").Data)
		}
		c.conn.Close()
		return data
	}
	none := uint64(0)
	if limited := snapshot("limited", &none); strings.Contains(limited, "L00001") || !strings.Contains(limited, "L00200") {
		t.Fatalf("scrollbackLimit 0 kept history: %q", limited)
	}
	snapshot("default", nil)
	// An existing terminal keeps the limit it was created with.
	if kept := snapshot("default", &none); !strings.Contains(kept, "L00001") {
		t.Fatalf("default limit lost history: %q", kept)
	}
}

func TestScrollbackLineLimitTrimsHistory(t *testing.T) {
	s := testServer(t)
	// Ghostty trims whole pages, so the history must span several of them.
	command := &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", "seq -f L%05g 1 20000; printf DONE; read answer"}}
	// No byte limit, so only the line limit can trim.
	noBytes := ^uint64(0)
	snapshot := func(id string, lines *uint64) string {
		c := connectTest(t, s)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24, Command: command, Environment: map[string]string{"PATH": "/usr/bin:/bin"}, ScrollbackLimit: &noBytes, ScrollbackLimitLines: lines})
		data := string(c.kind(t, "snapshot").Data)
		if !strings.Contains(data, "DONE") {
			c.output(t, "DONE")
			c.send(t, request{Op: "snapshot"})
			data = string(c.kind(t, "snapshot").Data)
		}
		c.conn.Close()
		return data
	}
	limit := uint64(100)
	if limited := snapshot("lines", &limit); strings.Contains(limited, "L00001") || !strings.Contains(limited, "L20000") {
		t.Fatalf("scrollbackLimitLines 100 kept the oldest line")
	}
	if unlimited := snapshot("unlimited", nil); !strings.Contains(unlimited, "L00001") {
		t.Fatalf("no line limit lost history")
	}
}
