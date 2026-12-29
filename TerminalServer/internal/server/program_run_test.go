package server

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// The prompt a shell with integration prints: its start, then the start of input.
const fakePrompt = `printf '\033]133;A\007$ \033]133;B\007'`

// fakeShell runs one typed line between the marks, then waits for another. Like Bash and fish, it
// marks a prompt start right before the output start.
const fakeShell = fakePrompt + `; IFS= read -r line; printf '\033]133;A;redraw=1\007\033]133;C\007'; eval "$line"; ` +
	`printf '\033]133;D;%s\007' $?; ` + fakePrompt + `; read -r hold`

// programPane creates a pane that opens a program, and returns its server and id.
func programPane(t *testing.T, command string, closeOnQuit bool) (*server, string) {
	t.Helper()
	s := exitServer(t, "", exitSnapshot())
	publishPolicy(t, s.host, map[string]any{"programs": []hostapi.Program{
		{ID: "p", Name: "P", Command: command, OpenIn: "pane", CloseOnQuit: closeOnQuit},
	}})
	reply, code := runCommand(s.host, "create", "pane.create",
		`{"workspaceTabID":"t2","sourcePaneID":"a","placement":"sameSlot","kind":"terminal","program":"p"}`)
	if code != "" {
		t.Fatal(code)
	}
	return s, reply.Created["paneID"]
}

func startProgramShell(t *testing.T, s *server, id, script string) *terminal {
	t.Helper()
	term, err := s.get(request{Backend: "ghostty", TerminalID: id,
		Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", script}}}, 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	return term
}

func programEnded(term *terminal) bool {
	term.mu.Lock()
	defer term.mu.Unlock()
	return term.program == nil
}

func waitForProgramEnd(t *testing.T, term *terminal) {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); !programEnded(term); time.Sleep(5 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the program's run did not end")
		}
	}
}

// requireClosedCleanly waits for the pane to go, with its terminal reported as exited with 0.
func requireClosedCleanly(t *testing.T, s *server, paneID string, term *terminal) {
	t.Helper()
	waitForSession(t, s.host, "the program's pane to close", func(snapshot sessionSnapshot) bool { return exitPane(snapshot, paneID) == nil })
	term.mu.Lock()
	defer term.mu.Unlock()
	if term.exitCode == nil || *term.exitCode != 0 {
		t.Fatalf("exit code = %v, want 0", term.exitCode)
	}
}

func requireStays(t *testing.T, s *server, paneID string, term *terminal) {
	t.Helper()
	term.mu.Lock()
	// The close itself lands later, so the decision to close counts too.
	closed := term.exited || term.closedByProgram
	term.mu.Unlock()
	if closed || exitPane(sessionRead(t, s.host).Snapshot, paneID) == nil {
		t.Fatal("the pane closed")
	}
}

// waitForLine waits for the line a script writes to path.
func waitForLine(t *testing.T, path string) string {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(5 * time.Millisecond) {
		if data, err := os.ReadFile(path); err == nil && strings.HasSuffix(string(data), "\n") {
			return strings.TrimSuffix(string(data), "\n")
		}
		if time.Now().After(deadline) {
			t.Fatal("the script wrote no line")
		}
	}
}

func TestProgramThatExitsZeroClosesItsPane(t *testing.T) {
	t.Parallel()
	s, id := programPane(t, "true", true)
	requireClosedCleanly(t, s, id, startProgramShell(t, s, id, fakeShell))
}

func TestProgramKeepsItsShell(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, command, script string
		closeOnQuit           bool
	}{
		{"non-zero exit", "false", fakeShell, true},
		{"no exit code", "true", strings.Replace(fakeShell, `D;%s\007' $?`, `D\007'`, 1), true},
		{"close on quit off", "true", fakeShell, false},
		// A parse error or a comment ends without ever starting output.
		{"ended without running", "#", fakePrompt + `; read -r line; printf '\033]133;D;0\007'; read -r hold`, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s, id := programPane(t, tc.command, tc.closeOnQuit)
			term := startProgramShell(t, s, id, tc.script)
			waitForProgramEnd(t, term)
			requireStays(t, s, id, term)
		})
	}
}

// The server can read the end mark only after a prompt hook has taken the terminal.
func TestProgramWhoseEndIsReadDuringAPromptHook(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, code string
		closes     bool
	}{
		{"success", "0", true},
		{"failure", "1", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s, id := programPane(t, "true", true)
			// Job control gives the inner shell the terminal, as a hook has it, until it reads a line.
			term := startProgramShell(t, s, id, `set -m; `+fakePrompt+`; IFS= read -r line; printf '\033]133;C\007'; `+
				`sh -c 'printf "\033]133;D;`+tc.code+`\007"; echo HELD; read -r gate'; `+fakePrompt+`; read -r hold`)
			c := connectTest(t, s)
			c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id})
			c.output(t, "HELD")
			requireStays(t, s, id, term)
			c.send(t, request{Op: "input", Data: []byte("\r")})
			drain(c)
			if tc.closes {
				requireClosedCleanly(t, s, id, term)
				return
			}
			waitForProgramEnd(t, term)
			requireStays(t, s, id, term)
		})
	}
}

// The hook can outlive the whole prompt, so no mark comes once the shell has the terminal back.
func TestProgramWhosePromptIsReadDuringAPromptHook(t *testing.T) {
	t.Parallel()
	s, id := programPane(t, "true", true)
	term := startProgramShell(t, s, id, `set -m; `+fakePrompt+`; IFS= read -r line; printf '\033]133;C\007'; `+
		`sh -c 'printf "\033]133;D;0\007\033]133;A\007$ \033]133;B\007"; echo HELD; read -r gate'; read -r hold`)
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id})
	c.output(t, "HELD")
	requireStays(t, s, id, term)
	c.send(t, request{Op: "input", Data: []byte("\r")})
	drain(c)
	requireClosedCleanly(t, s, id, term)
}

func TestProgramIsTypedWithoutAnInputMark(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, prompt string
		wait         time.Duration
	}{
		// A wait far past the test's patience shows that the prompt mark typed it.
		{"after a prompt start", `printf '\033]133;A\007'; `, time.Minute},
		{"at the deadline", "", 20 * time.Millisecond},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s, id := programPane(t, "run me", true)
			s.programWait = tc.wait
			out := filepath.Join(t.TempDir(), "line")
			startProgramShell(t, s, id, tc.prompt+fmt.Sprintf(`IFS= read -r line; echo "$line" > '%s'; read -r hold`, out))
			if got := waitForLine(t, out); got != "run me" {
				t.Fatalf("typed %q", got)
			}
		})
	}
}

func TestProgramSurvivesAFailedStart(t *testing.T) {
	t.Parallel()
	s, id := programPane(t, "true", true)
	if _, err := s.get(request{Backend: "ghostty", TerminalID: id,
		Command: &launchCommand{Kind: "direct", Arguments: []string{filepath.Join(t.TempDir(), "gone")}}}, 80, 24); err == nil {
		t.Fatal("started a missing shell")
	}
	requireClosedCleanly(t, s, id, startProgramShell(t, s, id, fakeShell))
}

// What the client sends before the first prompt decides whether the program is still typed.
func TestProgramAndEarlyInput(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ name, early, shown, want string }{
		{"typing drops it", "x\r", "$ ", "x,END"},
		// The viewer answers focus reporting by itself, so that is not the user typing.
		// The command's echo shows it was typed before the test types again.
		{"a focus report does not", "\x1b[I", "true", "\x1b[Itrue,END"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s, id := programPane(t, "true", true)
			dir := t.TempDir()
			gate, out := filepath.Join(dir, "gate"), filepath.Join(dir, "line")
			startProgramShell(t, s, id, fmt.Sprintf(`until [ -e '%s' ]; do sleep 0.01; done; `, gate)+fakePrompt+
				fmt.Sprintf(`; IFS= read -r line; IFS= read -r next; printf '%%s,%%s\n' "$line" "$next" > '%s'; read -r hold`, out))
			c := connectTest(t, s)
			c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id})
			c.kind(t, "snapshot")
			c.send(t, request{Op: "input", InputID: "early", Data: []byte(tc.early)})
			c.kind(t, "inputAck")
			if err := os.WriteFile(gate, nil, 0600); err != nil {
				t.Fatal(err)
			}
			c.output(t, tc.shown)
			c.send(t, request{Op: "input", Data: []byte("END\r")})
			drain(c)
			if got := waitForLine(t, out); got != tc.want {
				t.Fatalf("the shell read %q, want %q", got, tc.want)
			}
		})
	}
}

// zshProgramPane is programPane for a real zsh with Ibudo's integration and an empty home.
func zshProgramPane(t *testing.T, command string) (*server, *wireClient, *terminal) {
	t.Helper()
	s, id := programPane(t, command, true)
	home := t.TempDir()
	// An empty .zshrc keeps zsh's new user questions away.
	if err := os.WriteFile(filepath.Join(home, ".zshrc"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	s.hostHome, s.resourcesRoot = home, bundledShellIntegration(t)
	s.hostEnv = map[string]string{"ZDOTDIR": home, "SHELL": "/bin/zsh", "ENV": ""}
	// Past the test's patience, so only the prompt mark can type the command.
	s.programWait = time.Minute
	term, err := s.get(request{Backend: "ghostty", TerminalID: id, HostDefaults: true}, 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	c := connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id})
	return s, c, term
}

func drain(c *wireClient) {
	go func() {
		for {
			var e event
			if c.decoder.Decode(&e) != nil {
				return
			}
		}
	}()
}

func TestProgramInZsh(t *testing.T) {
	t.Parallel()
	s, c, term := zshProgramPane(t, "true")
	drain(c)
	requireClosedCleanly(t, s, term.id, term)
}

// A shell the command starts, here or on another host, marks its own commands.
func TestProgramIgnoresANestedShellsCommandEnd(t *testing.T) {
	t.Parallel()
	// The quotes keep the typed line's echo from looking like the output.
	s, c, term := zshProgramPane(t, `sh -c 'printf "\033]133;D;0\007"; echo NES""TED; read x'`)
	c.output(t, "NESTED")
	if programEnded(term) {
		t.Fatal("a nested command end ended the program's run")
	}
	requireStays(t, s, term.id, term)
	c.send(t, request{Op: "input", Data: []byte("\r")})
	drain(c)
	requireClosedCleanly(t, s, term.id, term)
}

// sshProgramShell runs script as the program pane's managed SSH terminal, still signing in. The
// script starts once a client is attached, so the client reads all of its output. signIn connects
// it the way the owner script reports it.
func sshProgramShell(t *testing.T, s *server, paneID, script string) (term *terminal, c *wireClient, signIn func()) {
	t.Helper()
	snapshot := testSSHConnectionSnapshot()
	snapshot.PaneID = paneID
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	// Without a cwd channel no SSH helper starts after sign-in.
	connection := &sshConnection{snapshot: snapshot, cancel: cancel}
	s.mu.Lock()
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	s.sshConnections = map[string]*sshConnection{ref.ConnectionID: connection}
	attached := filepath.Join(t.TempDir(), "attached")
	command := exec.Command("/bin/sh", "-c", fmt.Sprintf(`until [ -e '%s' ]; do sleep 0.01; done; `, attached)+script)
	term, err := s.startTerminalLocked(request{TerminalID: snapshot.Resource.TerminalID}, 80, 24, command, &ref, nil)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	c = connectTest(t, s)
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: term.id, Managed: &ref})
	c.kind(t, "snapshot")
	if err := os.WriteFile(attached, nil, 0600); err != nil {
		t.Fatal(err)
	}
	return term, c, func() {
		t.Helper()
		directory := t.TempDir()
		if err := os.WriteFile(filepath.Join(directory, "authenticated"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		go s.observeSSHAuthentication(ctx, connection, directory)
		waitSSHState(t, s.host, ref, sshConnected)
	}
}

// Over SSH only a mark types the command, and what the user types to sign in keeps it.
func TestProgramOverSSHWaitsForAMarkThroughSignIn(t *testing.T) {
	t.Parallel()
	for name, shell := range map[string]string{
		"input mark":   fakeShell,
		"prompt start": strings.ReplaceAll(fakeShell, `\033]133;B\007`, ""),
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s, id := programPane(t, "true", true)
			// A local shell without a mark gets the command after this long.
			s.programWait = 20 * time.Millisecond
			out := filepath.Join(t.TempDir(), "answer")
			term, c, _ := sshProgramShell(t, s, id, fmt.Sprintf(`echo ASKED; IFS= read -r answer; echo "$answer" > '%s'; `, out)+shell)
			c.output(t, "ASKED")
			time.Sleep(5 * s.programWait)
			c.send(t, request{Op: "input", Data: []byte("secret\r")})
			drain(c)
			if got := waitForLine(t, out); got != "secret" {
				t.Fatalf("the sign-in question read %q", got)
			}
			requireClosedCleanly(t, s, id, term)
		})
	}
}

func TestProgramOverSSHIsDroppedByInputAfterSignIn(t *testing.T) {
	t.Parallel()
	s, id := programPane(t, "true", true)
	dir := t.TempDir()
	gate, out := filepath.Join(dir, "gate"), filepath.Join(dir, "line")
	_, c, signIn := sshProgramShell(t, s, id, fmt.Sprintf(`until [ -e '%s' ]; do sleep 0.01; done; `, gate)+fakePrompt+
		fmt.Sprintf(`; IFS= read -r line; IFS= read -r next; printf '%%s,%%s\n' "$line" "$next" > '%s'; read -r hold`, out))
	signIn()
	c.send(t, request{Op: "input", InputID: "early", Data: []byte("x\r")})
	c.kind(t, "inputAck")
	if err := os.WriteFile(gate, nil, 0600); err != nil {
		t.Fatal(err)
	}
	c.output(t, "$ ")
	c.send(t, request{Op: "input", Data: []byte("END\r")})
	drain(c)
	if got := waitForLine(t, out); got != "x,END" {
		t.Fatalf("the shell read %q, want \"x,END\"", got)
	}
}

// The foreground check cannot tell a shell on the host from the pane's own, so its prompt ends the run.
func TestProgramOverSSHKeepsItsPaneAfterANestedPrompt(t *testing.T) {
	t.Parallel()
	s, id := programPane(t, "true", true)
	term, c, _ := sshProgramShell(t, s, id, fakePrompt+`; IFS= read -r line; printf '\033]133;C\007'; `+fakePrompt+
		`; printf '\033]133;D;0\007'; echo AFTER; read -r hold`)
	c.output(t, "AFTER")
	drain(c)
	requireStays(t, s, id, term)
	if !programEnded(term) {
		t.Fatal("the program's run did not end")
	}
}

func TestProgramEndsWithItsTerminal(t *testing.T) {
	t.Parallel()
	s, id := programPane(t, "true", true)
	term, c, _ := sshProgramShell(t, s, id, "exit 1")
	drain(c)
	waitForProgramEnd(t, term)
}
