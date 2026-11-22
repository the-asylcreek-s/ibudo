package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// Run the real signal handler in a child: it intentionally exits the process.
func TestShutdownServerProcess(t *testing.T) {
	socket := os.Getenv("IBUDO_SHUTDOWN_TEST_SOCKET")
	if socket == "" {
		return
	}
	flag.CommandLine = flag.NewFlagSet("terminal-server", flag.ExitOnError)
	os.Args = []string{"terminal-server", "--socket", socket, "--state-dir", filepath.Dir(socket)}
	main()
}

func TestSelfCheckServerProcess(t *testing.T) {
	for i, arg := range os.Args {
		if arg == "--" {
			flag.CommandLine = flag.NewFlagSet("terminal-server", flag.ExitOnError)
			os.Args = append([]string{"terminal-server"}, os.Args[i+1:]...)
			main()
			return
		}
	}
}

func TestRestartChecksReplacementBeforeStoppingOwner(t *testing.T) {
	for _, name := range []string{"ledger read failure", "corrupt ledger recovery"} {
		t.Run(name, func(t *testing.T) {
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
			t.Setenv("IBUDO_SELF_CHECK_TEST_EXECUTABLE", testExecutable)
			script := "#!/bin/sh\nexec \"$IBUDO_SELF_CHECK_TEST_EXECUTABLE\" -test.run=^TestSelfCheckServerProcess$ -- \"$@\"\n"
			if err := os.WriteFile(candidate, []byte(script), 0700); err != nil {
				t.Fatal(err)
			}
			savedBuild := buildID
			buildID = "replacement"
			t.Cleanup(func() { buildID = savedBuild })
			id, outdated, err := ensureServerWith(socket, dir, true, func(dir string, deadline time.Time) error {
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

func shutdownServerCommand(ctx context.Context, socket string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestShutdownServerProcess$")
	cmd.Env = append(os.Environ(), "IBUDO_SHUTDOWN_TEST_SOCKET="+socket)
	return cmd
}

func serverProcessTestDir(t *testing.T) string {
	t.Helper()
	// Keep the Unix socket below Darwin's path limit.
	dir, err := os.MkdirTemp("", "ib-stop-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}

func TestSecondServerOwnerLeavesLedgerAndSocketUntouched(t *testing.T) {
	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	owner := startShutdownServer(t, socket)
	ledger := filepath.Join(dir, "terminals.json")
	data := []byte(`[{"id":"previous-pane"}]`)
	if err := os.WriteFile(ledger, data, 0600); err != nil {
		t.Fatal(err)
	}

	otherSocket := filepath.Join(dir, "other")
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	output, err := shutdownServerCommand(ctx, otherSocket).CombinedOutput()
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 4 || !bytes.Contains(output, []byte("state directory already has a running server owner")) {
		t.Fatalf("second owner exit = %v, output = %s", err, output)
	}
	if got, err := os.ReadFile(ledger); err != nil || !bytes.Equal(got, data) {
		t.Fatalf("ledger changed: %q, %v", got, err)
	}
	if _, err := os.Lstat(otherSocket); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("second owner's socket path: %v", err)
	}
	if err := stopServer(owner.Process.Pid, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	startShutdownServer(t, socket)
}

func TestInvalidManagedLedgerRecordDoesNotBlockStartup(t *testing.T) {
	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	installation, err := loadHostIdentity(dir)
	if err != nil {
		t.Fatal(err)
	}
	valid := sshConnectionSnapshot{
		Resource: sshConnectionResource{
			Owner:           hostIdentity{ServerID: installation, Epoch: "previous"},
			ConnectionID:    "aaaaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaaa",
			Generation:      "bbbbbbbb-bbbb-4bbb-bbbb-bbbbbbbbbbbb",
			TerminalID:      "ssh-valid",
			ProfileID:       "cccccccc-cccc-4ccc-cccc-cccccccccccc",
			ProfileRevision: 1,
		},
		State: sshConnected,
	}
	invalid := valid
	invalid.Resource.TerminalID = "ssh-invalid"
	invalid.State = "invalid"
	exitCode := 7
	data, err := json.Marshal([]ledgerEntry{
		{ID: "ssh-invalid", ExitCode: &exitCode, Managed: &invalid},
		{ID: "ssh-valid", Managed: &valid},
	})
	if err != nil {
		t.Fatal(err)
	}
	ledger := filepath.Join(dir, "terminals.json")
	if err := os.WriteFile(ledger, data, 0600); err != nil {
		t.Fatal(err)
	}
	owner := startShutdownServer(t, socket)
	hello, err := resetHostCall(socket, nil, "server.info", struct{}{})
	if err != nil {
		t.Fatal(err)
	}
	ref := managedTerminalReference{ConnectionID: valid.Resource.ConnectionID, Generation: valid.Resource.Generation}
	reply, err := resetHostCall(socket, &hello.Identity, "ssh.connections.read", ref)
	var got sshConnectionSnapshot
	if err != nil || json.Unmarshal(reply.Result, &got) != nil || got.Resource != valid.Resource || got.State != sshLost {
		t.Fatalf("valid connection did not restore: %s, %v", reply.Result, err)
	}
	data, err = os.ReadFile(ledger)
	if err != nil {
		t.Fatal(err)
	}
	var rewritten []ledgerEntry
	if err := json.Unmarshal(data, &rewritten); err != nil {
		t.Fatal(err)
	}
	if len(rewritten) != 2 {
		t.Fatalf("rewritten ledger: %s", data)
	}
	if e := rewritten[0]; e.ID != "ssh-invalid" || !e.Lost || !e.InvalidManaged || e.Managed != nil || e.ExitCode != nil {
		t.Fatalf("invalid record not reduced to a tombstone: %s", data)
	}

	assertLost := func() {
		t.Helper()
		client := shutdownClient(t, socket)
		for _, recreate := range []bool{false, true} {
			client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "ssh-invalid", Managed: &ref, Recreate: recreate})
			if e := client.until(t, func(event) bool { return true }); e.Type != "lost" || e.TerminalID != "ssh-invalid" || e.PID != 0 {
				t.Fatalf("invalid managed attach: %+v", e)
			}
		}
	}
	assertLost()
	if err := stopServer(owner.Process.Pid, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	startShutdownServer(t, socket)
	assertLost()
}

func startShutdownServer(t *testing.T, socket string) *exec.Cmd {
	t.Helper()
	cmd := shutdownServerCommand(context.Background(), socket)
	var output bytes.Buffer
	cmd.Stdout, cmd.Stderr = &output, &output
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	t.Cleanup(func() {
		cmd.Process.Signal(syscall.SIGTERM)
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			cmd.Process.Kill()
			<-done
		}
	})
	for deadline := time.Now().Add(5 * time.Second); ; {
		if hello, err := greet(socket); err == nil && hello.ServerPID == cmd.Process.Pid {
			return cmd
		}
		select {
		case err := <-done:
			done <- err
			t.Fatalf("server exited: %v\n%s", err, output.String())
		default:
		}
		if time.Now().After(deadline) {
			t.Fatal("server did not start")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func shutdownClient(t *testing.T, socket string) *wireClient {
	t.Helper()
	conn, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return &wireClient{conn, json.NewEncoder(conn), json.NewDecoder(conn)}
}

func TestServerShutdownPreservesAttachedPanes(t *testing.T) {
	for _, signal := range []syscall.Signal{syscall.SIGTERM, syscall.SIGINT} {
		t.Run(signal.String(), func(t *testing.T) {
			dir := serverProcessTestDir(t)
			socket := filepath.Join(dir, "s")
			process := startShutdownServer(t, socket)
			idle, busy, control := shutdownClient(t, socket), shutdownClient(t, socket), shutdownClient(t, socket)
			control.send(t, request{Op: "hello"})
			control.kind(t, "hello")
			for id, client := range map[string]*wireClient{"idle": idle, "busy": busy} {
				client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, CWD: dir})
				client.kind(t, "snapshot")
			}
			busy.send(t, request{Op: "input", Data: []byte("sleep 60\r")})
			for deadline := time.Now().Add(3 * time.Second); ; {
				busy.send(t, request{Op: "status"})
				if busy.kind(t, "status").Busy {
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("job did not become busy")
				}
				time.Sleep(10 * time.Millisecond)
			}
			if err := process.Process.Signal(signal); err != nil {
				t.Fatal(err)
			}
			for _, client := range []*wireClient{idle, busy, control} {
				client.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
				for {
					var e event
					err := client.decoder.Decode(&e)
					if errors.Is(err, io.EOF) {
						break
					}
					if err != nil {
						t.Fatal(err)
					}
					if e.Type == "exited" {
						t.Fatalf("server shutdown reported a pane exit: %+v", e)
					}
				}
			}
			for deadline := time.Now().Add(5 * time.Second); ; {
				if errors.Is(syscall.Kill(process.Process.Pid, 0), syscall.ESRCH) {
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("server did not exit")
				}
				time.Sleep(10 * time.Millisecond)
			}
			if _, err := os.Stat(socket); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("shutdown socket path: %v", err)
			}
			startShutdownServer(t, socket)
			for _, id := range []string{"idle", "busy"} {
				client := shutdownClient(t, socket)
				client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id})
				client.kind(t, "lost")
				client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, CWD: dir, Recreate: true})
				if e := client.kind(t, "snapshot"); e.PID <= 0 {
					t.Fatalf("replacement shell missing: %+v", e)
				}
			}
		})
	}
}
