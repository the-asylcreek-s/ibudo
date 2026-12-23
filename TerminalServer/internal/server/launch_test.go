package server

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-remote/fishshell"
)

func TestCommandEnvironmentAndReconnect(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
	s := testServer(t)
	s.id = "server-1"
	cmd, err := s.prepareTerminalLaunch(&request{Environment: map[string]string{serverIDEnvironmentKey: "app-launch", "PATH": "/bin"}})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(cmd.Env, serverIDEnvironmentKey+"=server-1") {
		t.Fatalf("env: %v", cmd.Env)
	}
	// Panes without local control have no ID to replace.
	cmd, err = s.prepareTerminalLaunch(&request{Environment: map[string]string{"PATH": "/bin"}})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(cmd.Env, []string{"IBUDO_NAMESPACE=Ibudo", "PATH=/bin"}) {
		t.Fatalf("env: %v", cmd.Env)
	}
}

func TestLaunchDefaultsAndFailures(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	env := map[string]string{"SHELL": "/bin/bash", "HOME": s.dir, "PATH": "/bin"}
	cmd, err := s.prepareTerminalLaunch(&request{Environment: env})
	if err != nil {
		t.Fatal(err)
	}
	if cmd.Path != "/bin/bash" || len(cmd.Args) != 1 || cmd.Args[0] != "-bash" || cmd.Dir != s.dir {
		t.Fatalf("default launch: %+v", cmd)
	}
	empty, err := s.prepareTerminalLaunch(&request{Environment: map[string]string{}})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(empty.Env, []string{"IBUDO_NAMESPACE=Ibudo"}) {
		t.Fatalf("empty requested environment must only include the server namespace: %v", empty.Env)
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
	t.Parallel()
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
	t.Parallel()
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

func TestHostDefaultsUsesServerScrollbackLimits(t *testing.T) {
	zero := uint64(0)
	unlimited := ^uint64(0)
	for _, tc := range []struct {
		name, policy string
		clientLimit  *uint64
		clientLines  *uint64
		keepsHistory bool
	}{
		{name: "no policy", clientLimit: &zero, keepsHistory: true},
		{name: "owner byte limit", policy: `{"version":1,"scrollbackLimit":0}`, clientLimit: &unlimited},
		{name: "owner line limit", policy: `{"version":1,"scrollbackLimitLines":100}`},
		{name: "legacy client line limit", clientLines: &zero, keepsHistory: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := testServer(t)
			policyPath := filepath.Join(s.dir, "terminal-policy.json")
			s.host = &hostServices{terminalPolicyPath: policyPath}
			if tc.policy != "" {
				if err := os.WriteFile(policyPath, []byte(tc.policy), 0600); err != nil {
					t.Fatal(err)
				}
			}
			t.Setenv("HOME", s.dir)
			t.Setenv("SHELL", "/bin/sh")
			c := connectTest(t, s)
			c.send(t, request{
				Op: "attach", Backend: "ghostty", TerminalID: "forwarded", Cols: 80, Rows: 24,
				HostDefaults: true, ScrollbackLimit: tc.clientLimit, ScrollbackLimitLines: tc.clientLines,
			})
			c.kind(t, "snapshot")
			// Ghostty trims whole pages. Generate enough lines to fill several.
			c.send(t, request{Op: "input", Data: []byte("/usr/bin/seq -f L%05g 1 1000; printf 'SCROLLBACK_%s\\n' COMPLETE\r")})
			c.output(t, "SCROLLBACK_COMPLETE")
			c.send(t, request{Op: "snapshot"})
			data := string(c.kind(t, "snapshot").Data)
			if !strings.Contains(data, "L01000") || strings.Contains(data, "L00001") != tc.keepsHistory {
				t.Fatalf("unexpected history: first line present=%t, last line present=%t, want first line present=%t",
					strings.Contains(data, "L00001"), strings.Contains(data, "L01000"), tc.keepsHistory)
			}
		})
	}
}

func TestScrollbackLineLimitTrimsHistory(t *testing.T) {
	t.Parallel()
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

func TestHostDefaultsLaunchSetsUTF8Locale(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("SHELL", "/bin/sh")
	for _, key := range []string{"LANG", "LC_ALL", "LC_CTYPE"} {
		t.Setenv(key, "")
		if err := os.Unsetenv(key); err != nil {
			t.Fatal(err)
		}
	}
	s := &server{}
	cmd, err := s.prepareTerminalLaunch(&request{HostDefaults: true})
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range cmd.Env {
		if strings.HasPrefix(entry, "LANG=") && strings.HasSuffix(entry, ".UTF-8") {
			return
		}
	}
	t.Fatal("host-default shell did not receive a UTF-8 LANG")
}

func TestHostDefaultsLaunchPassesFishItsInitCommand(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	for _, tc := range []struct {
		name   string
		policy terminalPolicy
		want   []string
	}{
		{"fish", terminalPolicy{Shell: "/usr/local/bin/fish", Arguments: []string{"-P"}}, []string{"-fish", "-C", fishshell.Init, "-P"}},
		{"published by the app", terminalPolicy{
			Shell: "/usr/local/bin/fish", Command: &launchCommand{Kind: "shell", Value: "/usr/local/bin/fish"}, ShellIntegration: new(true),
		}, []string{"-fish", "-C", fishshell.Init}},
		{"configured command", terminalPolicy{
			Shell: "/usr/local/bin/fish", Command: &launchCommand{Kind: "direct", Arguments: []string{"/usr/bin/top"}}, ShellIntegration: new(true),
		}, []string{"/usr/bin/top"}},
		{"integration off", terminalPolicy{Shell: "/usr/local/bin/fish", ShellIntegration: new(false)}, []string{"-fish"}},
		{"zsh", terminalPolicy{Shell: "/bin/zsh"}, []string{"-zsh"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cmd, err := (&server{}).launch(request{HostDefaults: true}, tc.policy)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(cmd.Args, tc.want) {
				t.Fatalf("got %q, want %q", cmd.Args, tc.want)
			}
		})
	}
}

func TestHostDefaultsLaunchPreservesLocale(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("SHELL", "/bin/sh")
	keys := []string{"LANG", "LC_ALL", "LC_CTYPE"}
	for _, key := range keys {
		t.Setenv(key, "")
	}
	s := &server{}
	for _, key := range keys {
		t.Run(key, func(t *testing.T) {
			t.Setenv(key, "C")
			cmd, err := s.prepareTerminalLaunch(&request{HostDefaults: true})
			if err != nil {
				t.Fatal(err)
			}
			for _, name := range keys {
				want := name + "="
				if name == key {
					want += "C"
				}
				if !slices.Contains(cmd.Env, want) {
					t.Errorf("host-default shell environment is missing %q", want)
				}
			}
		})
	}
}

func TestHostDefaultsLaunch(t *testing.T) {
	s := testServer(t)
	s.resourcesRoot = t.TempDir()
	s.lost = map[string]bool{"recreate-lost": true}
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	remoteDirectory, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	t.Setenv("ZDOTDIR", home)
	t.Setenv("SHELL", "")
	t.Setenv("HOST_DEFAULTS_MARKER", "from-server")
	t.Setenv("TERM", "viewer-independent")
	t.Setenv("IBUDO_APP_BOOT_ID", "inherited-boot")
	t.Setenv("IBUDO_SOCKET_PATH", "/inherited.sock")
	profile := `printf '\nDEFAULTS:%s|%s|%s|%s\n' "$HOST_DEFAULTS_MARKER" "$TERM" "$COLORTERM" "$TERM_PROGRAM"
printf '\nCONTROL:%s|%s|\n' "$IBUDO_APP_BOOT_ID" "$IBUDO_SOCKET_PATH"
printf '\nDIRECTORIES:%s|%s\n' "$HOME" "$PWD"
`
	if err := os.WriteFile(filepath.Join(home, ".zprofile"), []byte(profile), 0600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, cwd, want string
		recreate        bool
	}{
		{"omitted", "", home, false},
		{"remote-directory", remoteDirectory, remoteDirectory, false},
		{"missing", filepath.Join(home, "missing"), home, false},
		{"relative", ".", home, false},
		{"file", filepath.Join(home, ".zprofile"), home, false},
		{"recreate-lost", remoteDirectory, remoteDirectory, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := connectTest(t, s)
			c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: tc.name, HostDefaults: true, CWD: tc.cwd, Recreate: tc.recreate})
			var output string
			want := "DIRECTORIES:" + home + "|" + tc.want
			c.until(t, func(e event) bool {
				output += string(e.Data)
				return strings.Contains(output, want)
			})
			if !strings.Contains(output, "DEFAULTS:from-server|xterm-256color|truecolor|ghostty") {
				t.Fatalf("unexpected login environment: %q", output)
			}
			if !strings.Contains(output, "CONTROL:||") {
				t.Fatalf("inherited control environment reached the shell: %q", output)
			}
		})
	}
}

func TestHostDefaultsLaunchReportsWorkingDirectory(t *testing.T) {
	s := testServer(t)
	s.resourcesRoot = t.TempDir()
	integration := filepath.Join("shell-integration", "zsh")
	if err := os.CopyFS(filepath.Join(s.resourcesRoot, integration), os.DirFS(filepath.Join("..", "..", "..", "Ibudo", integration))); err != nil {
		t.Fatal(err)
	}
	zdotdir := t.TempDir()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("ZDOTDIR", zdotdir)
	t.Setenv("SHELL", "/bin/zsh")
	t.Setenv("LOGIN_STARTUP", "")
	const prompt = "ibudo-test-prompt> "
	if err := os.WriteFile(filepath.Join(zdotdir, ".zprofile"), []byte("export LOGIN_STARTUP=loaded\n"), 0600); err != nil {
		t.Fatal(err)
	}
	cwd, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "osc7", HostDefaults: true, CWD: cwd})
	c.kind(t, "snapshot")
	// A new prompt delivers the report as live output even if attach raced the first prompt.
	c.send(t, request{Op: "input", Data: []byte("PS1='" + prompt + "'; printf '\\nSTARTUP:%s\\n' \"$LOGIN_STARTUP\"\r")})
	var output strings.Builder
	c.until(t, func(e event) bool {
		output.Write(e.Data)
		_, after, ok := strings.Cut(output.String(), "\nSTARTUP:")
		return ok && strings.Contains(after, prompt)
	})
	if !strings.Contains(output.String(), "\nSTARTUP:loaded\r\n") {
		t.Fatalf("login startup did not run: %q", output.String())
	}
	report := regexp.MustCompile("\\x1b\\]7;kitty-shell-cwd://[^/]+" + regexp.QuoteMeta(cwd) + "\\x07")
	if !report.MatchString(output.String()) {
		t.Fatalf("missing OSC 7 report for %s in %q", cwd, output.String())
	}
}

func TestHostDefaultsRejectsClientLaunchOptionsBeforeCreation(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	for name, r := range map[string]request{
		"environment": {Environment: map[string]string{}},
		"command":     {Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh"}}},
		"managed":     {Managed: &managedTerminalReference{ConnectionID: "connection", Generation: "generation"}},
	} {
		t.Run(name, func(t *testing.T) {
			r.Op, r.Backend, r.TerminalID, r.HostDefaults = "attach", "ghostty", name, true
			c := connectTest(t, s)
			c.send(t, r)
			c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
			var reply event
			if err := c.decoder.Decode(&reply); err != nil {
				t.Fatal(err)
			}
			if reply.Type != "error" || !strings.Contains(reply.Message, "hostDefaults") {
				t.Fatalf("unexpected reply: %+v", reply)
			}
			c.send(t, request{Op: "list"})
			if reply := c.kind(t, "list"); len(reply.Terminals) != 0 {
				t.Fatalf("rejected attach created a terminal: %+v", reply.Terminals)
			}
			s.mu.Lock()
			_, recorded := s.ledger[name]
			s.mu.Unlock()
			if recorded {
				t.Fatal("rejected attach recorded the ID")
			}
		})
	}
}
