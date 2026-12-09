package server

import (
	"bytes"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func testServer(t *testing.T) *server {
	t.Helper()
	return testServerInDir(t, t.TempDir())
}

func testServerInDir(t *testing.T, dir string) *server {
	t.Helper()
	for _, name := range []string{"scratch", "shell-home"} {
		if err := os.Mkdir(filepath.Join(dir, name), 0700); err != nil {
			t.Fatal(err)
		}
	}
	s := &server{dir: dir, namespace: defaultStorageNamespace, terminals: make(map[string]*terminal), hangupGrace: 50 * time.Millisecond}
	t.Cleanup(func() {
		s.mu.Lock()
		// Suppress ledger writes during teardown. Wait for every shell to exit
		// before TempDir removes the directory: a hung-up shell can still write
		// its history file into HOME, and exit activity can still use the DB.
		s.dir = ""
		for child := range s.children {
			child.mu.Lock()
			if s.terminals[child.id] == child {
				child.terminate()
			} else {
				child.terminateClosedLocked()
			}
			child.mu.Unlock()
		}
		s.mu.Unlock()
		deadline := time.Now().Add(s.effectiveHangupGrace() + 3*time.Second)
		for time.Now().Before(deadline) {
			s.mu.Lock()
			remaining := len(s.children)
			s.mu.Unlock()
			if remaining == 0 {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Error("terminal activity did not finish before teardown")
	})
	return s
}

type wireClient struct {
	conn    net.Conn
	encoder *json.Encoder
	decoder *json.Decoder
}

func connectTest(t *testing.T, s *server) *wireClient {
	t.Helper()
	serverConn, clientConn := net.Pipe()
	go s.handle(serverConn)
	t.Cleanup(func() { clientConn.Close() })
	return &wireClient{clientConn, json.NewEncoder(clientConn), json.NewDecoder(clientConn)}
}
func (c *wireClient) send(t *testing.T, r request) {
	t.Helper()
	c.conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	if err := c.encoder.Encode(r); err != nil {
		t.Fatal(err)
	}
}
func (c *wireClient) until(t *testing.T, match func(event) bool) event {
	t.Helper()
	c.conn.SetReadDeadline(time.Now().Add(15 * time.Second))
	for {
		var e event
		if err := c.decoder.Decode(&e); err != nil {
			t.Fatal(err)
		}
		if e.Type == "error" {
			t.Fatal(e.Message)
		}
		if match(e) {
			return e
		}
	}
}

// output waits for text in the accumulated output; a PTY read can split it across events.
func (c *wireClient) output(t *testing.T, text string) event {
	t.Helper()
	var seen []byte
	return c.until(t, func(e event) bool {
		seen = append(seen, e.Data...)
		return bytes.Contains(seen, []byte(text))
	})
}
func (c *wireClient) kind(t *testing.T, kind string) event {
	return c.until(t, func(e event) bool { return e.Type == kind })
}

var jobPattern = regexp.MustCompile(`JOB:(\d+):`)

func TestIndependentPTYReconnectAndTermination(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.hangupGrace = hangupGrace
	first, second := connectTest(t, s), connectTest(t, s)
	oneDir, _ := filepath.EvalSymlinks(t.TempDir())
	twoDir, _ := filepath.EvalSymlinks(t.TempDir())
	env := map[string]string{"HOME": filepath.Join(s.dir, "shell-home"), "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "ready> "}
	first.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "pane-one", Cols: 80, Rows: 24, CWD: oneDir, Environment: env})
	a := first.kind(t, "snapshot")
	second.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "pane-two", Cols: 100, Rows: 30, CWD: twoDir, Environment: env})
	b := second.kind(t, "snapshot")
	if a.PID == b.PID || a.TerminalID != "pane-one" || b.TerminalID != "pane-two" {
		t.Fatalf("incorrect identities: %+v %+v", a, b)
	}
	first.send(t, request{Op: "input", Data: []byte("printf '\\nONE:%s\\n' \"$PWD\"\r")})
	first.output(t, "ONE:"+oneDir)
	second.send(t, request{Op: "input", Data: []byte("printf '\\nTWO:%s\\n' \"$PWD\"\r")})
	second.output(t, "TWO:"+twoDir)
	first.send(t, request{Op: "resize", Cols: 91, Rows: 31})
	first.until(t, func(e event) bool { return e.Type == "status" && e.Cols == 91 })
	first.conn.Close()
	replacement := connectTest(t, s)
	replacement.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "pane-one", Cols: 91, Rows: 31, CWD: twoDir, Environment: env})
	restored := replacement.kind(t, "snapshot")
	if restored.PID != a.PID || !strings.Contains(string(restored.Data), "ONE:"+oneDir) {
		t.Fatalf("reattach lost process/history: %+v", restored)
	}
	replacement.send(t, request{Op: "input", Data: []byte("sleep 61 & printf '\\nJOB:%s:\\n' $!\r")})
	var seen []byte
	replacement.until(t, func(e event) bool {
		seen = append(seen, e.Data...)
		return jobPattern.Match(seen)
	})
	background, _ := strconv.Atoi(string(jobPattern.FindSubmatch(seen)[1]))
	replacement.send(t, request{Op: "input", Data: []byte("sleep 60\r")})
	// Read status until job control has moved the foreground group off the shell.
	deadline := time.Now().Add(3 * time.Second)
	for {
		replacement.send(t, request{Op: "status"})
		status := replacement.kind(t, "status")
		if status.Busy {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("foreground job never reported busy")
		}
		time.Sleep(10 * time.Millisecond)
	}
	replacement.send(t, request{Op: "terminate"})
	exited := replacement.kind(t, "exited")
	if !exited.Exited || exited.ExitCode == nil || *exited.ExitCode != -int(syscall.SIGHUP) {
		t.Fatalf("missing exit evidence: %+v", exited)
	}
	// The hangup reaches the shell, which hangs up its background job; a kill would orphan it.
	for deadline := time.Now().Add(time.Second); !errors.Is(syscall.Kill(background, 0), syscall.ESRCH); {
		if time.Now().After(deadline) {
			syscall.Kill(background, syscall.SIGKILL)
			t.Fatalf("background job %d survived its terminal", background)
		}
		time.Sleep(10 * time.Millisecond)
	}
	second.send(t, request{Op: "input", Data: []byte("printf '\\nSIBLING_ALIVE\\n'\r")})
	alive := second.output(t, "\r\nSIBLING_ALIVE\r\n")
	if alive.PID != b.PID || alive.Cols != 100 || alive.Rows != 30 {
		t.Fatalf("sibling changed: %+v", alive)
	}
	// A closed pane's terminal is gone, and a late attach must not resurrect it.
	reexit := connectTest(t, s)
	reexit.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "pane-one", Cols: 80, Rows: 24})
	var late event
	if err := reexit.decoder.Decode(&late); err != nil || late.Type != "error" {
		t.Fatalf("late attach: %+v err=%v", late, err)
	}
	inventory := connectTest(t, s)
	inventory.send(t, request{Op: "list"})
	if e := inventory.kind(t, "list"); len(e.Terminals) != 1 || e.Terminals[0].TerminalID != "pane-two" {
		t.Fatalf("inventory: %+v", e)
	}
}

func TestAttachRequiresExplicitIDAndGhosttyBackend(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	for _, r := range []request{
		{Backend: "ghostty"},
		{Backend: "tmux", TerminalID: "tmux"},
		{Backend: "invalid", TerminalID: "pane"},
	} {
		client := connectTest(t, s)
		r.Op = "attach"
		client.send(t, r)
		var response event
		if err := client.decoder.Decode(&response); err != nil || response.Type != "error" {
			t.Fatalf("request=%+v response=%+v err=%v", r, response, err)
		}
	}
	s.mu.Lock()
	created, recorded := len(s.terminals), len(s.ledger)
	s.mu.Unlock()
	if created != 0 || recorded != 0 {
		t.Fatal("invalid attachment created a terminal or ledger entry")
	}
	a, err := s.get(request{Backend: "ghostty", TerminalID: "pane"}, 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	b, err := s.get(request{Backend: "ghostty", TerminalID: "pane"}, 80, 24)
	if err != nil || a != b {
		t.Fatal("reattach replaced the terminal")
	}
	if _, err := s.get(request{Backend: "tmux", TerminalID: "pane"}, 80, 24); err == nil {
		t.Fatal("unsupported backend attached to an existing terminal")
	}
}

func TestNaturalExitPreservesCodeAndTombstone(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	client := connectTest(t, s)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "exit-pane", Cols: 80, Rows: 24})
	before := client.kind(t, "snapshot")
	client.send(t, request{Op: "input", Data: []byte("printf 'exit:%s' tail; exit 7\r")})
	var output []byte
	exited := client.until(t, func(e event) bool {
		if e.Type == "output" {
			output = append(output, e.Data...)
		}
		return e.Type == "exited"
	})
	if !bytes.Contains(output, []byte("exit:tail")) {
		t.Fatalf("missing tail output before exit: %q", output)
	}
	if exited.ExitCode == nil || *exited.ExitCode != 7 || !exited.Exited {
		t.Fatalf("wrong exit: %+v", exited)
	}
	again := connectTest(t, s)
	again.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "exit-pane", Cols: 80, Rows: 24})
	after := again.kind(t, "exited")
	if after.PID != before.PID || after.ExitCode == nil || *after.ExitCode != 7 {
		t.Fatalf("exit tombstone changed: %+v", after)
	}
}

func TestUnattachedTerminateNeverCreatesAndSurvivesViewerDetach(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	viewer := connectTest(t, s)
	viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "detached", Cols: 80, Rows: 24})
	before := viewer.kind(t, "snapshot")
	viewer.conn.Close()
	sibling := connectTest(t, s)
	sibling.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "survivor", Cols: 80, Rows: 24})
	siblingPID := sibling.kind(t, "snapshot").PID
	control := connectTest(t, s)
	control.send(t, request{Op: "terminate", TerminalID: "missing"})
	control.kind(t, "missing")
	control.send(t, request{Op: "terminate", TerminalID: "detached"})
	if e := control.kind(t, "terminated"); e.PID != before.PID {
		t.Fatal("wrong terminated process")
	}
	control.send(t, request{Op: "list"})
	e := control.kind(t, "list")
	if len(e.Terminals) != 1 || e.Terminals[0].TerminalID != "survivor" || e.Terminals[0].Exited || e.Terminals[0].PID != siblingPID {
		t.Fatalf("control terminate affected inventory: %+v", e)
	}
	deadline := time.Now().Add(3 * time.Second)
	for syscall.Kill(before.PID, 0) == nil {
		if time.Now().After(deadline) {
			t.Fatal("detached process did not exit")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestTerminateBeforeFirstAttachCancelsDelayedCreation(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	control := connectTest(t, s)
	control.send(t, request{Op: "terminate", TerminalID: "late-pane"})
	control.kind(t, "missing")
	if _, err := s.get(request{Backend: "ghostty", TerminalID: "late-pane"}, 80, 24); err == nil {
		t.Fatal("delayed attach created closed pane")
	}
	if len(s.terminals) != 0 {
		t.Fatal("cancellation spawned a process")
	}
}

func TestReconnectPreservesProgramCursorAndModes(t *testing.T) {
	t.Parallel()
	s := appearanceServer(t)
	initial, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	if response := publishPolicy(s, true, policyPayload(t, initial)); response.Error != nil {
		t.Fatal(response.Error)
	}
	viewer := connectTest(t, s)
	viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "appearance-pane", Cols: 80, Rows: 24})
	before := viewer.kind(t, "snapshot")
	viewer.conn.Close()
	// Model output from an app while its viewer is disconnected.
	term := s.terminals["appearance-pane"]
	term.mu.Lock()
	term.emu.Write([]byte("\x1b[2 q\x1b[?1h\x1b]4;1;#010203\a"))
	term.mu.Unlock()
	current, err := loadAppearance(appearanceFixture)
	if err != nil {
		t.Fatal(err)
	}
	current.Colors["foreground"] = "#123456"
	current.Palette["2"] = "#654321" // Not program-set, so it must stay out of the snapshot.
	current.CursorStyle = "underline"
	current.CursorBlink = true
	if response := publishPolicy(s, true, policyPayload(t, current)); response.Error != nil {
		t.Fatal(response.Error)
	}
	replacement := connectTest(t, s)
	replacement.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "appearance-pane", Cols: 80, Rows: 24})
	after := replacement.kind(t, "snapshot")
	if after.PID != before.PID {
		t.Fatal("reattach restarted shell")
	}
	text := string(after.Data)
	// The snapshot carries the program's palette entry, never the server's appearance.
	if !strings.Contains(text, "\x1b]4;1;rgb:01/02/03") || strings.Contains(text, "rgb:65/43/21") || !strings.Contains(text, "\x1b[2 q") || !strings.Contains(text, "\x1b[?1h") {
		t.Fatalf("program palette/cursor/mode not restored")
	}
	term.mu.Lock()
	term.emu.Write([]byte("\x1b[0 q"))
	reset, err := term.emu.Snapshot()
	term.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	// Back at the default, the viewer keeps its own configured cursor.
	if !strings.HasSuffix(string(reset), "\x1b[?2026l") || strings.Contains(string(reset), " q") {
		t.Fatal("default cursor replayed a shape")
	}
}
