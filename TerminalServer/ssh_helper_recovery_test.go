package main

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"testing"
	"time"

	"ibudo-remote/sshclient"
)

func TestSSHHelperRecovery(t *testing.T) {
	oldDelays := sshHelperRetryDelays
	sshHelperRetryDelays = [3]time.Duration{10 * time.Millisecond, 20 * time.Millisecond, 40 * time.Millisecond}
	t.Cleanup(func() { sshHelperRetryDelays = oldDelays })

	for _, mode := range []string{"primary", "filesystem", "exhausted", "incompatible", "master_exit", "hung"} {
		t.Run(mode, func(t *testing.T) {
			root, err := filepath.Abs("../Ibudo/remote-helpers")
			if err != nil {
				t.Fatal(err)
			}
			catalog, err := sshclient.LoadCatalog(root)
			if err != nil {
				t.Fatal(err)
			}
			artifact, err := catalog.Select(runtime.GOOS + "-" + runtime.GOARCH)
			if err != nil {
				t.Skip(err)
			}
			s := testServer(t)
			s.host = &hostServices{owner: s, changed: make(chan struct{}), trace: newHostTrace(t.TempDir(), hostIdentity{})}
			snapshot := testSSHConnectionSnapshot()
			snapshot.State = sshConnected
			ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
			channel, err := sshclient.NewCWDChannel()
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			c := &sshConnection{snapshot: snapshot, cwdChannel: channel, cancel: cancel}
			s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
			s.sshConnections = map[string]*sshConnection{ref.ConnectionID: c}

			if mode == "primary" {
				s.mu.Lock()
				_, err := s.startTerminalLocked(request{TerminalID: snapshot.Resource.TerminalID}, 80, 24, exec.Command("/bin/sh", "-c", `while IFS= read -r line; do printf "REPLY:%s\n" "$line"; done`), &ref, nil)
				s.mu.Unlock()
				if err != nil {
					t.Fatal(err)
				}
			}

			kernel, machine := "Darwin", "arm64"
			if runtime.GOOS == "linux" {
				kernel, machine = "Linux", runtime.GOARCH
			}
			probe := strings.Join([]string{kernel, machine, "/fake-home", string(artifact.SelfCheck()) + "\n", "1", ""}, "\x00")
			run := func(_ context.Context, command string, _ []byte) ([]byte, error) {
				if strings.HasPrefix(command, sshclient.ScriptCommand("probe")) {
					return []byte(probe), nil
				}
				return nil, nil
			}
			home := t.TempDir()
			primaries, filesystems := make(chan *sshHelperProcess, 4), make(chan *sshHelperProcess, 4)
			installation := sshclient.Installation{Catalog: catalog, Artifact: artifact}
			starts := 0
			launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
				transport := sshclient.Filesystem
				if command == installation.TransportCommand(sshclient.Primary) {
					transport = sshclient.Primary
					starts++
					if starts > 1 && (mode == "exhausted" || mode == "hung") {
						return nil, errors.New("private output from failed SSH launch")
					}
				}
				cmd := exec.Command(filepath.Join(root, artifact.Path), "serve", "--stdio", "--transport", string(transport))
				if mode == "incompatible" && starts > 1 {
					cmd = exec.Command("/bin/sh", "-c", `printf 'private stderr\n' >&2; printf '{}\n'`)
				}
				cmd.Env = append(os.Environ(), "HOME="+home)
				process, err := startSSHHelperCommand(ctx, cmd)
				if err == nil {
					if transport == sshclient.Primary {
						primaries <- process
					} else {
						filesystems <- process
					}
				}
				return process, err
			}
			oldIdle, oldDeadline := sshHelperHealthIdle, sshHelperHealthDeadline
			if mode == "hung" {
				sshHelperHealthIdle, sshHelperHealthDeadline = 15*time.Millisecond, 25*time.Millisecond
			}
			stopped := make(chan struct{})
			go func() {
				defer close(stopped)
				s.superviseSSHHelpers(ctx, c, root, run, launch, func(context.Context) bool { return mode != "master_exit" })
			}()
			defer func() {
				cancel()
				<-stopped
				sshHelperHealthIdle, sshHelperHealthDeadline = oldIdle, oldDeadline
			}()
			ready := waitSSHHelper(t, s, c, "ready", "")
			if mode == "primary" {
				s.mu.Lock()
				primary := c.helper.primary
				s.mu.Unlock()
				healthCtx, cancelHealth := context.WithTimeout(ctx, 5*time.Second)
				defer cancelHealth()
				for range 1050 {
					if err := primary.Health(healthCtx); err != nil {
						t.Fatalf("responsive helper exhausted heartbeat history: %v", err)
					}
				}
			}
			process := <-primaries
			if mode == "filesystem" {
				process = <-filesystems
			}
			if mode == "hung" {
				if err := process.command.Process.Signal(syscall.SIGSTOP); err != nil {
					t.Fatal(err)
				}
				defer process.command.Process.Signal(syscall.SIGCONT)
			} else if err := process.command.Process.Kill(); err != nil {
				t.Fatal(err)
			}

			if mode == "primary" || mode == "filesystem" {
				recovered := waitSSHHelper(t, s, c, "ready", ready.SessionID)
				if len(recovered.Capabilities) == 0 || recovered.Generation == ready.Generation {
					t.Fatalf("replacement did not negotiate distinct capabilities: %+v", recovered)
				}
				if mode == "primary" {
					viewer := connectTest(t, s)
					viewer.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: snapshot.Resource.TerminalID, Managed: &ref})
					viewer.kind(t, "snapshot")
					viewer.send(t, request{Op: "input", Data: []byte("pty-still-alive\n")})
					viewer.output(t, "REPLY:pty-still-alive")
				}
				return
			}

			unavailable := waitSSHHelper(t, s, c, "unavailable", "")
			<-stopped
			wantStarts := 1
			if mode == "incompatible" {
				wantStarts = 2
			}
			if mode == "exhausted" || mode == "hung" {
				wantStarts = 4
			}
			if unavailable.Diagnostic != "helper_unavailable" || len(unavailable.Capabilities) != 0 || starts != wantStarts {
				t.Fatalf("terminal helper state %+v, starts=%d, want %d", unavailable, starts, wantStarts)
			}
			data, err := os.ReadFile(s.host.trace.path)
			if err != nil {
				t.Fatal(err)
			}
			if strings.Contains(string(data), "private") || strings.Count(string(data), `"code":"retry_started"`) != wantStarts-1 {
				t.Fatalf("unexpected trace: %s", data)
			}
			if mode == "hung" && strings.Count(string(data), `"stage":"health"`) != 1 {
				t.Fatalf("expected one health failure: %s", data)
			}
			if mode == "incompatible" && strings.Count(string(data), `"code":"protocol_mismatch"`) != 1 {
				t.Fatalf("expected one handshake mismatch: %s", data)
			}

			if mode == "exhausted" {
				retryStopped := make(chan struct{})
				s.mu.Lock()
				c.snapshot.PaneID = "pane"
				c.startHelpers = func() {
					defer close(retryStopped)
					starts = 0
					s.superviseSSHHelpers(ctx, c, root, run, launch, func(context.Context) bool { return true })
				}
				s.mu.Unlock()
				after, changed, _ := s.host.changeWaitState(0, []hostChangeDomain{hostDomainSSHConnections})
				response, code := sshConnectionRequest(t, s.host, "ssh.retry_remote_helper", ref)
				if code != "" || response.Resource.Generation != ref.Generation {
					t.Fatalf("retry changed the SSH connection: code=%s, snapshot=%+v", code, response)
				}
				defer func() {
					cancel()
					<-retryStopped
				}()
				select {
				case <-changed:
					if _, _, relevant := s.host.changeWaitState(after, []hostChangeDomain{hostDomainSSHConnections}); !relevant {
						t.Fatal("helper retry did not invalidate SSH connections")
					}
				default:
					t.Fatal("helper retry did not wake SSH observers")
				}
				retried := waitSSHHelper(t, s, c, "ready", unavailable.SessionID)
				if retried.Generation == unavailable.Generation {
					t.Fatal("retry kept the failed helper generation")
				}
			}
		})
	}
}

func waitSSHHelper(t *testing.T, s *server, c *sshConnection, state, previousSession string) sshHelperSnapshot {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		s.mu.Lock()
		connection := *c.snapshot
		s.mu.Unlock()
		if connection.State != sshConnected || connection.Resource.Generation != testSSHConnectionSnapshot().Resource.Generation {
			t.Fatalf("SSH generation changed during helper recovery: %+v", connection)
		}
		if helper := connection.Helper; helper != nil && helper.State == state && helper.SessionID != previousSession {
			return *helper
		}
		if time.Now().After(deadline) {
			t.Fatalf("waiting for %s, helper=%+v", state, connection.Helper)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestSSHHelperBootstrapFailureTrace(t *testing.T) {
	oldDelays := sshHelperRetryDelays
	sshHelperRetryDelays = [3]time.Duration{}
	t.Cleanup(func() { sshHelperRetryDelays = oldDelays })
	root := "../Ibudo/remote-helpers"
	for _, stage := range []string{"probe", "upload", "self_check"} {
		t.Run(stage, func(t *testing.T) {
			trace := newHostTrace(t.TempDir(), hostIdentity{})
			snapshot := testSSHConnectionSnapshot()
			snapshot.State = sshConnected
			channel, err := sshclient.NewCWDChannel()
			if err != nil {
				t.Fatal(err)
			}
			defer channel.Clear()
			c := &sshConnection{snapshot: snapshot, cwdChannel: channel}
			s := &server{
				host:           &hostServices{trace: trace, changed: make(chan struct{})},
				sshConnections: map[string]*sshConnection{snapshot.Resource.ConnectionID: c},
			}
			run := func(_ context.Context, command string, _ []byte) ([]byte, error) {
				script := stage
				if stage == "self_check" {
					script = "bootstrap"
				}
				if strings.HasPrefix(command, sshclient.ScriptCommand(script)) {
					return nil, errors.New("private hostname in remote stderr")
				}
				if strings.HasPrefix(command, sshclient.ScriptCommand("probe")) {
					return []byte("Linux\x00x86_64\x00/private/path\x00\x00"), nil
				}
				return nil, nil
			}
			s.superviseSSHHelpers(context.Background(), c, root, run, nil, func(context.Context) bool { return false })
			data, err := os.ReadFile(trace.path)
			if err != nil {
				t.Fatal(err)
			}
			if strings.Count(string(data), "\n") != 1 || !strings.Contains(string(data), `"stage":"`+stage+`"`) ||
				!strings.Contains(string(data), `"code":"command_failed"`) || strings.Contains(string(data), "private") {
				t.Fatalf("unexpected trace: %s", data)
			}
		})
	}
}
