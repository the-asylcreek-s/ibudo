package main

import (
	"bytes"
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

func startShutdownServer(t *testing.T, socket string) *exec.Cmd {
	t.Helper()
	cmd := exec.Command(os.Args[0], "-test.run=^TestShutdownServerProcess$")
	cmd.Env = append(os.Environ(), "IBUDO_SHUTDOWN_TEST_SOCKET="+socket)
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
			// Keep the Unix socket below Darwin's path limit.
			dir, err := os.MkdirTemp("", "ib-stop-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.RemoveAll(dir) })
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
				if _, err := os.Stat(socket); errors.Is(err, os.ErrNotExist) {
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("shutdown left its socket")
				}
				time.Sleep(10 * time.Millisecond)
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
