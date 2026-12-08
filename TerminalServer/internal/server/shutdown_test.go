package server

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
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

// Run the real signal handler in a child: it intentionally exits the process.
func TestShutdownServerProcess(t *testing.T) {
	socket := os.Getenv("IBUDO_SHUTDOWN_TEST_SOCKET")
	if socket == "" {
		return
	}
	flag.CommandLine = flag.NewFlagSet("terminal-server", flag.ExitOnError)
	os.Args = []string{"terminal-server", "--socket", socket, "--state-dir", filepath.Dir(socket)}
	if namespace := os.Getenv("IBUDO_TEST_STORAGE_NAMESPACE"); namespace != "" {
		os.Args = append(os.Args, "--storage-namespace", namespace)
	}
	if grace := os.Getenv("IBUDO_TEST_HANGUP_GRACE"); grace != "" {
		if d, err := time.ParseDuration(grace); err == nil && d > 0 {
			defaultHangupGrace = d
		}
	}
	Main()
}

func TestSelfCheckServerProcess(t *testing.T) {
	for i, arg := range os.Args {
		if arg == "--" {
			flag.CommandLine = flag.NewFlagSet("terminal-server", flag.ExitOnError)
			os.Args = append([]string{"terminal-server"}, os.Args[i+1:]...)
			if grace := os.Getenv("IBUDO_TEST_HANGUP_GRACE"); grace != "" {
				if d, err := time.ParseDuration(grace); err == nil && d > 0 {
					defaultHangupGrace = d
				}
			}
			Main()
			return
		}
	}
}

func shutdownServerCommand(ctx context.Context, socket string, extraEnv ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestShutdownServerProcess$")
	env := append(os.Environ(), "IBUDO_SHUTDOWN_TEST_SOCKET="+socket)
	hasGrace := os.Getenv("IBUDO_TEST_HANGUP_GRACE") != ""
	for _, entry := range extraEnv {
		if len(entry) >= len("IBUDO_TEST_HANGUP_GRACE=") && entry[:len("IBUDO_TEST_HANGUP_GRACE=")] == "IBUDO_TEST_HANGUP_GRACE=" {
			hasGrace = true
		}
	}
	if !hasGrace {
		env = append(env, "IBUDO_TEST_HANGUP_GRACE=50ms")
	}
	env = append(env, extraEnv...)
	cmd.Env = env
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

func TestServerLaunchUsesExplicitNamespaceDespiteStateDirectory(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(serverProcessTestDir(t), "Ibudo", "server")
	socket := filepath.Join(dir, "s")
	startShutdownServerWithEnv(t, socket, "IBUDO_TEST_STORAGE_NAMESPACE=IbudoDebug")
	client := shutdownClient(t, socket)
	client.send(t, request{
		Op: "attach", Backend: "ghostty", TerminalID: "namespace",
		Command: &launchCommand{Kind: "direct", Arguments: []string{
			"/bin/sh", "-c", "read line; /usr/bin/printenv IBUDO_NAMESPACE",
		}},
	})
	client.kind(t, "snapshot")
	client.send(t, request{Op: "input", Data: []byte("ready\r")})
	client.output(t, "IbudoDebug")
}

func TestSecondServerOwnerLeavesLedgerAndSocketUntouched(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	installation, err := hostapi.LoadIdentity(dir)
	if err != nil {
		t.Fatal(err)
	}
	valid := sshConnectionSnapshot{
		Resource: sshConnectionResource{
			Owner:           hostapi.Identity{ServerID: installation, Epoch: "previous"},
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
	if reply.Error == nil || reply.Error.Code != "missing_connection" {
		t.Fatalf("unreferenced connection was not pruned: %s, %v", reply.Result, err)
	}
	data, err = os.ReadFile(ledger)
	if err != nil {
		t.Fatal(err)
	}
	var rewritten []ledgerEntry
	if err := json.Unmarshal(data, &rewritten); err != nil {
		t.Fatal(err)
	}
	if len(rewritten) != 1 {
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
	return startShutdownServerWithExecutable(t, socket, os.Args[0])
}

func startShutdownServerWithEnv(t *testing.T, socket string, extraEnv ...string) *exec.Cmd {
	t.Helper()
	return startShutdownServerWithExecutable(t, socket, os.Args[0], extraEnv...)
}

func startShutdownServerWithExecutable(t *testing.T, socket, executable string, extraEnv ...string) *exec.Cmd {
	t.Helper()
	cmd := shutdownServerCommand(context.Background(), socket, extraEnv...)
	cmd.Path = executable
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

func TestServerShutdownReapsClosedTerminal(t *testing.T) {
	t.Parallel()
	dir := serverProcessTestDir(t)
	socket := filepath.Join(dir, "s")
	ready := filepath.Join(dir, "ready")
	server := startShutdownServerWithEnv(t, socket, "IBUDO_TEST_HANGUP_GRACE=500ms")
	pane, control := shutdownClient(t, socket), shutdownClient(t, socket)
	pane.send(t, request{
		Op: "attach", Backend: "ghostty", TerminalID: "closing",
		Command: &launchCommand{Kind: "direct", Arguments: []string{
			"/bin/bash", "-c", `trap '' HUP && : > "$1" && exec -a ibd156-hangup-test /bin/sleep 20`, "bash", ready,
		}},
	})
	pid := pane.kind(t, "snapshot").PID
	if pid <= 0 {
		t.Fatalf("invalid terminal PID %d", pid)
	}
	reaped := false
	t.Cleanup(func() {
		if !reaped {
			syscall.Kill(pid, syscall.SIGKILL)
		}
	})
	for deadline := time.Now().Add(5 * time.Second); ; {
		if _, err := os.Stat(ready); err == nil {
			break
		} else if !errors.Is(err, os.ErrNotExist) || time.Now().After(deadline) {
			t.Fatalf("waiting for the HUP trap: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}

	control.send(t, request{Op: "terminate", TerminalID: "closing"})
	control.kind(t, "terminated")
	if err := syscall.Kill(pid, 0); err != nil {
		t.Fatalf("terminal died during hangup grace: %v", err)
	}
	if err := stopServer(server.Process.Pid, time.Now().Add(5*time.Second)); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Kill(pid, 0); !errors.Is(err, syscall.ESRCH) {
		t.Fatalf("closed terminal %d survived server shutdown: kill(0) = %v", pid, err)
	}
	reaped = true
}

func TestServerShutdownPreservesAttachedPanes(t *testing.T) {
	t.Parallel()
	for _, signal := range []syscall.Signal{syscall.SIGTERM, syscall.SIGINT} {
		t.Run(signal.String(), func(t *testing.T) {
			t.Parallel()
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
