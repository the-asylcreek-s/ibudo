package server

import (
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func TestProbeServerRejectsIncompatibleEndpoint(t *testing.T) {
	t.Parallel()
	for _, version := range []int{0, hostapi.TerminalProtocolVersion, hostapi.TerminalProtocolVersion + 1} {
		t.Run(string(rune('0'+version)), func(t *testing.T) {
			dir, err := os.MkdirTemp("", "ib-svc-")
			if err != nil {
				t.Fatal(err)
			}
			defer os.RemoveAll(dir)
			path := filepath.Join(dir, "s")
			listener, err := net.Listen("unix", path)
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			go func() {
				conn, err := listener.Accept()
				if err != nil {
					return
				}
				defer conn.Close()
				var r request
				json.NewDecoder(conn).Decode(&r)
				json.NewEncoder(conn).Encode(event{Type: "hello", ProtocolVersion: version, ServerPID: 42, ServerID: "server-1"})
			}()
			hello, err := probeServer(path)
			if version == hostapi.TerminalProtocolVersion {
				if err != nil || hello.ServerPID != 42 || hello.ServerID != "server-1" {
					t.Fatalf("hello=%+v err=%v", hello, err)
				}
			} else if err == nil {
				t.Fatal("accepted incompatible server")
			}
		})
	}
}

func TestRestartReusesHelloFromCurrentServer(t *testing.T) {
	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		// A valid reply is available only on the first connection.
		listener.Close()
		var r request
		if json.NewDecoder(conn).Decode(&r) == nil {
			_ = json.NewEncoder(conn).Encode(event{
				Type: "hello", ProtocolVersion: hostapi.TerminalProtocolVersion, ServerPID: os.Getpid(),
				ServerID: "current", Build: buildID,
			})
		}
	}()

	id, outdated, err := ensureServerWith(socket, dir, "", true, func(string, time.Time) error {
		t.Fatal("ran replacement preflight for the current server")
		return nil
	}, func(string, string, time.Time) (string, bool, error) {
		t.Fatal("tried to launch after receiving a current server's hello")
		return "", false, nil
	})
	if id != "current" || outdated || err != nil {
		t.Fatalf("restart returned id=%q, outdated=%v, err=%v", id, outdated, err)
	}
}

func TestEnsureServerFromAnotherBundle(t *testing.T) {
	t.Parallel()
	for _, restart := range []bool{false, true} {
		name := "plain start"
		if restart {
			name = "explicit restart"
		}
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			dir := serverProcessTestDir(t)
			socket := filepath.Join(dir, "s")
			ownerExecutable := filepath.Join(dir, "A.app/Contents/Helpers/IbudoServer.app/Contents/MacOS/IbudoServer")
			replacementExecutable := filepath.Join(dir, "B.app/Contents/Helpers/IbudoServer.app/Contents/MacOS/IbudoServer")
			executable, err := os.Executable()
			if err != nil {
				t.Fatal(err)
			}
			data, err := os.ReadFile(executable)
			if err != nil {
				t.Fatal(err)
			}
			for _, path := range []string{ownerExecutable, replacementExecutable} {
				if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(path, data, 0700); err != nil {
					t.Fatal(err)
				}
			}
			owner := startShutdownServerWithExecutable(t, socket, ownerExecutable)
			before, err := greet(socket)
			if err != nil || before.Build != buildID || before.Replaced {
				t.Fatalf("expected a running server of the same build: %+v, %v", before, err)
			}

			wantPID := owner.Process.Pid
			checked, launched := false, false
			id, outdated, err := ensureServerWith(socket, dir, replacementExecutable, restart, func(string, time.Time) error {
				checked = true
				return nil
			}, func(socket, _ string, _ time.Time) (string, bool, error) {
				launched = true
				if err := syscall.Kill(owner.Process.Pid, 0); !errors.Is(err, syscall.ESRCH) {
					t.Fatalf("old owner did not exit: %v", err)
				}
				replacement := startShutdownServerWithExecutable(t, socket, replacementExecutable)
				wantPID = replacement.Process.Pid
				hello, err := greet(socket)
				return hello.ServerID, false, err
			})
			if err != nil || outdated || id == "" {
				t.Fatalf("startup returned id=%q, outdated=%v, err=%v", id, outdated, err)
			}
			if checked != restart || launched != restart {
				t.Fatalf("restart=%v, replacement checked=%v, replacement launched=%v", restart, checked, launched)
			}
			after, err := greet(socket)
			if err != nil || after.ServerPID != wantPID || after.ServerID != id {
				t.Fatalf("expected server PID %d and ID %q: %+v, %v", wantPID, id, after, err)
			}
		})
	}
}

func TestRestartChecksReplacementBeforeStoppingOwner(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"ledger read failure", "corrupt ledger recovery"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			dir := serverProcessTestDir(t)
			socket := filepath.Join(dir, "s")
			owner := startShutdownServer(t, socket)
			before, err := greet(socket)
			if err != nil {
				t.Fatal(err)
			}

			ledger := filepath.Join(dir, "terminals.json")
			const corrupt = "{"
			failing := name == "ledger read failure"
			if failing {
				err = os.Mkdir(ledger, 0700)
			} else {
				err = os.WriteFile(ledger, []byte(corrupt), 0600)
			}
			if err != nil {
				t.Fatal(err)
			}

			// The wrapper lets the test binary dispatch the candidate's real CLI.
			candidate := filepath.Join(dir, "candidate")
			testExecutable, err := os.Executable()
			if err != nil {
				t.Fatal(err)
			}
			script := "#!/bin/sh\nexec '" + strings.ReplaceAll(testExecutable, "'", "'\\''") + "' -test.run=^TestSelfCheckServerProcess$ -- \"$@\"\n"
			if err := os.WriteFile(candidate, []byte(script), 0700); err != nil {
				t.Fatal(err)
			}
			id, outdated, err := ensureServerForBuild(socket, dir, candidate, "replacement", true, func(dir string, deadline time.Time) error {
				return runServerSelfCheck(candidate, dir, deadline)
			}, func(socket, _ string, _ time.Time) (string, bool, error) {
				if failing {
					t.Fatal("launched a replacement after the failed check")
				}
				if err := syscall.Kill(owner.Process.Pid, 0); !errors.Is(err, syscall.ESRCH) {
					t.Fatalf("old owner did not exit: %v", err)
				}
				if data, err := os.ReadFile(ledger); err != nil || string(data) != corrupt {
					t.Fatalf("preflight changed the ledger: %q, %v", data, err)
				}
				replacement := startShutdownServer(t, socket)
				hello, err := greet(socket)
				if err != nil || hello.ServerPID != replacement.Process.Pid {
					t.Fatalf("replacement did not answer: %+v, %v", hello, err)
				}
				return hello.ServerID, false, nil
			})
			if failing {
				if err == nil || !strings.Contains(err.Error(), "read terminal ledger") {
					t.Fatalf("restart error = %v", err)
				}
				after, err := greet(socket)
				if err != nil || after.ServerPID != before.ServerPID || after.ServerID != before.ServerID {
					t.Fatalf("old owner stopped answering: %+v, %v", after, err)
				}
			} else if err != nil || outdated || id == "" || id == before.ServerID {
				t.Fatalf("restart returned id=%q, outdated=%v, err=%v", id, outdated, err)
			}
		})
	}
}

func TestRestartRefusesSpoofedPID(t *testing.T) {
	t.Parallel()
	ownerDir := serverProcessTestDir(t)
	ownerSocket := filepath.Join(ownerDir, "s")
	owner := startShutdownServer(t, ownerSocket)

	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				var r request
				_ = json.NewDecoder(conn).Decode(&r)
				_ = json.NewEncoder(conn).Encode(event{
					Type: "hello", ProtocolVersion: hostapi.TerminalProtocolVersion - 1,
					ServerPID: owner.Process.Pid, ServerID: "forwarded-server",
				})
				// Stay connected so the peer check reads a live socket, not a closed one.
				_, _ = io.Copy(io.Discard, conn)
			}()
		}
	}()

	checked := false
	_, _, err = ensureServerWith(socket, dir, "", true, func(string, time.Time) error {
		checked = true
		return nil
	}, func(string, string, time.Time) (string, bool, error) {
		t.Fatal("launched a replacement for a spoofed PID")
		return "", false, nil
	})
	if !checked || err == nil || !strings.Contains(err.Error(), "does not match the local socket peer") {
		t.Fatalf("restart preflight=%v, error=%v", checked, err)
	}
	if hello, err := greet(ownerSocket); err != nil || hello.ServerPID != owner.Process.Pid {
		t.Fatalf("process named by the spoofed PID stopped answering: %+v, %v", hello, err)
	}
}

func TestReplacementServerReportsLostTerminals(t *testing.T) {
	t.Parallel()
	first := testServer(t)
	for _, id := range []string{"kept", "closed"} {
		c := connectTest(t, first)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24})
		c.until(t, func(e event) bool { return e.Type == "snapshot" })
	}
	control := connectTest(t, first)
	control.send(t, request{Op: "terminate", TerminalID: "closed"})
	control.until(t, func(e event) bool { return e.Type == "terminated" })

	replacement := testServer(t)
	replacement.dir = first.dir
	if err := replacement.loadLedger(); err != nil {
		t.Fatal(err)
	}
	client := connectTest(t, replacement)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "kept", Cols: 80, Rows: 24})
	if e := client.until(t, func(event) bool { return true }); e.Type != "lost" || e.TerminalID != "kept" {
		t.Fatalf("unexpected response: %+v", e)
	}
	replacement.mu.Lock()
	created := len(replacement.terminals)
	replacement.mu.Unlock()
	if created != 0 {
		t.Fatal("lost terminal silently created a shell")
	}
	// A pane closed before the restart is unknown, not lost.
	if replacement.lost["closed"] {
		t.Fatal("closed terminal was reported lost")
	}

	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "kept", Cols: 80, Rows: 24, Recreate: true})
	if e := client.until(t, func(e event) bool { return e.Type == "snapshot" || e.Type == "error" }); e.Type != "snapshot" || e.PID <= 0 {
		t.Fatalf("recreate failed: %+v", e)
	}
}

func TestTerminatingLostTerminalForgetsIt(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	if err := os.WriteFile(filepath.Join(s.dir, "terminals.json"), []byte(`["gone"]`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}
	client := connectTest(t, s)
	client.send(t, request{Op: "terminate", TerminalID: "gone"})
	client.until(t, func(e event) bool { return e.Type == "missing" })
	data, err := os.ReadFile(filepath.Join(s.dir, "terminals.json"))
	if err != nil || string(data) != "[]" {
		t.Fatalf("ledger=%q err=%v", data, err)
	}
}

func TestUnreadableLedgerIsMovedAsideAndServerStarts(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	if err := os.WriteFile(filepath.Join(s.dir, "terminals.json"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.loadLedger(); err != nil {
		t.Fatal(err)
	}
	if aside, _ := filepath.Glob(filepath.Join(s.dir, "terminals.json.corrupt-*")); len(aside) != 1 {
		t.Fatal(aside)
	}
	if _, err := os.Stat(filepath.Join(s.dir, "terminals.json")); !os.IsNotExist(err) {
		t.Fatal(err)
	}
}

func TestUnrecordableTerminalIsNotCreated(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	// A directory at the temp path makes every ledger write fail.
	if err := os.Mkdir(filepath.Join(s.dir, "terminals.json.tmp"), 0700); err != nil {
		t.Fatal(err)
	}
	client := connectTest(t, s)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "unrecorded", Cols: 80, Rows: 24})
	var response event
	if err := client.decoder.Decode(&response); err != nil || response.Type != "error" {
		t.Fatalf("response=%+v err=%v", response, err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, recorded := s.ledger["unrecorded"]; len(s.terminals) != 0 || recorded {
		t.Fatal("created a shell the ledger does not record")
	}
}

func TestExitedTerminalReportsExitAfterRestart(t *testing.T) {
	t.Parallel()
	first := testServer(t)
	client := connectTest(t, first)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "done", Cols: 80, Rows: 24})
	client.kind(t, "snapshot")
	client.send(t, request{Op: "input", Data: []byte("exit 7\r")})
	client.kind(t, "exited")
	// The exit is recorded after viewers are notified.
	deadline := time.Now().Add(3 * time.Second)
	for {
		data, _ := os.ReadFile(filepath.Join(first.dir, "terminals.json"))
		if string(data) == `[{"id":"done","exitCode":7}]` {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("ledger=%q", data)
		}
		time.Sleep(10 * time.Millisecond)
	}

	replacement := testServer(t)
	replacement.dir = first.dir
	if err := replacement.loadLedger(); err != nil {
		t.Fatal(err)
	}
	if replacement.lost["done"] {
		t.Fatal("exited terminal was reported lost")
	}
	viewer := connectTest(t, replacement)
	viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "done", Cols: 80, Rows: 24, Recreate: true})
	if e := viewer.kind(t, "exited"); e.ExitCode == nil || *e.ExitCode != 7 {
		t.Fatalf("unexpected response: %+v", e)
	}
	// The app acknowledges the exit once its policy has handled the pane.
	viewer.send(t, request{Op: "terminate", TerminalID: "done"})
	viewer.kind(t, "missing")
	replacement.mu.Lock()
	created := len(replacement.terminals)
	replacement.mu.Unlock()
	if created != 0 {
		t.Fatal("exited terminal spawned a shell")
	}
	if data, err := os.ReadFile(filepath.Join(first.dir, "terminals.json")); err != nil || string(data) != "[]" {
		t.Fatalf("ledger=%q err=%v", data, err)
	}
}

func TestClosingExitedTerminalReleasesIt(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	client := connectTest(t, s)
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "closing", Cols: 80, Rows: 24})
	client.kind(t, "snapshot")
	client.send(t, request{Op: "input", Data: []byte("exit 3\r")})
	client.kind(t, "exited")
	term := s.terminals["closing"]
	client.send(t, request{Op: "terminate"})
	client.kind(t, "exited")
	s.mu.Lock()
	_, recorded := s.ledger["closing"]
	remaining := len(s.terminals)
	s.mu.Unlock()
	term.mu.Lock()
	released := term.emu == nil
	term.mu.Unlock()
	if remaining != 0 || recorded || !released {
		t.Fatalf("terminals=%d recorded=%v released=%v", remaining, recorded, released)
	}
	if _, err := s.get(request{Backend: "ghostty", TerminalID: "closing"}, 80, 24); err == nil {
		t.Fatal("late attach resurrected a closed pane")
	}
}

func TestOversizedGridIsClamped(t *testing.T) {
	t.Parallel()
	if cols, rows := dimensions(maxCols+20, 60); cols != maxCols || rows != 60 {
		t.Fatalf("got %dx%d", cols, rows)
	}
	if cols, rows := dimensions(0, maxRows+1); cols != 100 || rows != maxRows {
		t.Fatalf("got %dx%d", cols, rows)
	}
}

func TestServerWithReplacedExecutableIsOutdated(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "IbudoServer")
	if err := os.WriteFile(path, []byte("build"), 0700); err != nil {
		t.Fatal(err)
	}
	running := launchedExecutable{path, fileIdentity(path)}
	if running.replaced() {
		t.Fatal("an untouched executable reads as replaced")
	}
	replacement := path + ".new"
	if err := os.WriteFile(replacement, []byte("build"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(replacement, path); err != nil {
		t.Fatal(err)
	}
	if !running.replaced() {
		t.Fatal("an identical replacement must still read as replaced")
	}
	for _, c := range []struct {
		name     string
		hello    event
		build    string
		outdated bool
	}{
		{"current", event{Build: "a"}, "a", false},
		{"other sources", event{Build: "b"}, "a", true},
		{"replaced executable", event{Build: "a", Replaced: true}, "a", true},
		{"development helper", event{Build: "a", Replaced: true}, "", false},
	} {
		if got := serverOutdated(c.hello, c.build); got != c.outdated {
			t.Errorf("%s: outdated = %v", c.name, got)
		}
	}
}

func TestServerCompatibleUsesRangeOverlap(t *testing.T) {
	t.Parallel()
	top := hostapi.TerminalProtocolVersion
	for _, c := range []struct {
		name             string
		minimum, current int
		serverID         string
		want             bool
	}{
		{"same version", 0, top, "id", true},
		{"newer server, we are in its range", top, top + 1, "id", true},
		{"older minimum", 1, top, "id", true},
		{"all newer", top + 1, top + 2, "id", false},
		{"all older", 1, top - 1, "id", false},
		{"minimum above current", top + 1, top, "id", false},
		{"negative minimum", -1, top, "id", false},
		{"no version", 0, 0, "id", false},
		{"no server ID", 0, top, "", false},
	} {
		if got := serverCompatible(event{ProtocolVersion: c.current, MinimumProtocolVersion: c.minimum, ServerID: c.serverID}); got != c.want {
			t.Errorf("%s: compatible = %v, want %v", c.name, got, c.want)
		}
	}
}

func TestEnsureServerReusesOverlappingServer(t *testing.T) {
	t.Parallel()
	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		listener.Close()
		var r request
		if json.NewDecoder(conn).Decode(&r) == nil {
			_ = json.NewEncoder(conn).Encode(event{
				Type: "hello", ProtocolVersion: hostapi.TerminalProtocolVersion + 1,
				MinimumProtocolVersion: hostapi.TerminalProtocolVersion, ServerPID: os.Getpid(),
				ServerID: "newer", Build: buildID,
			})
		}
	}()
	id, outdated, err := ensureServerWith(socket, dir, "", true, func(string, time.Time) error {
		t.Fatal("replaced an overlapping server")
		return nil
	}, func(string, string, time.Time) (string, bool, error) {
		t.Fatal("launched over an overlapping server")
		return "", false, nil
	})
	if id != "newer" || outdated || err != nil {
		t.Fatalf("ensure returned id=%q, outdated=%v, err=%v", id, outdated, err)
	}
}

func TestProbeServerRefusalReturnsNoEndpoint(t *testing.T) {
	t.Parallel()
	dir, err := os.MkdirTemp("", "ib-svc-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		var r request
		json.NewDecoder(conn).Decode(&r)
		json.NewEncoder(conn).Encode(event{Type: "hello", ProtocolVersion: hostapi.TerminalProtocolVersion + 2,
			MinimumProtocolVersion: hostapi.TerminalProtocolVersion + 1, ServerPID: 42, ServerID: "server-1"})
	}()
	hello, err := probeServer(path)
	if !errors.Is(err, errIncompatible) || hello.ServerID != "" || hello.ServerPID != 0 {
		t.Fatalf("hello=%+v err=%v", hello, err)
	}
}
