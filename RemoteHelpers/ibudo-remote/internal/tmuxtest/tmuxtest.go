// Package tmuxtest runs throwaway tmux servers for tests. Every server has its own socket in its
// own temporary directory and is killed when the test ends; nothing touches the user's tmux.
package tmuxtest

import (
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

var tools = sync.OnceValues(func() (tmux string, python string) {
	tmux, _ = exec.LookPath("tmux")
	python, _ = exec.LookPath("python3")
	return
})

// ptySpawn runs its arguments on a pseudo-terminal. Ending the copy loop at end-of-file keeps
// Xcode's Python 3.9, the stock python3 on macOS, from blocking forever in select([]).
const ptySpawn = `import os, pty, sys
def read(fd):
    data = os.read(fd, 1024)
    if not data:
        raise OSError
    return data
pty.spawn(sys.argv[1:], read)`

// PtyCommand returns a command that runs name with args on a pseudo-terminal, with env as its
// environment, or skips the test when python3 is missing. Its stdin stays open for the test to
// type into; the caller starts it and kills it (a kill ends the process group python3 leads).
func PtyCommand(t *testing.T, env []string, name string, args ...string) *exec.Cmd {
	t.Helper()
	_, python := tools()
	if python == "" {
		t.Skip("python3 unavailable")
	}
	cmd := exec.Command(python, append([]string{"-c", ptySpawn, name}, args...)...)
	cmd.Env = env
	return cmd
}

// Lab is one tmux server with a session called main running sleep.
type Lab struct {
	t      *testing.T
	Dir    string // private temporary directory holding the socket; "" for a labelled lab
	Socket string
	Bin    string
	server []string // how clients name the server: -S socket, or -L label
}

// New starts a server, or skips the test when tmux or python3 is missing.
func New(t *testing.T) *Lab {
	t.Helper()
	bin := requireTools(t)
	// Unix socket paths are short on macOS, so the directory is in /tmp rather than TMPDIR.
	dir, err := os.MkdirTemp("/tmp", "ibt-")
	if err != nil {
		t.Fatal(err)
	}
	socket := filepath.Join(dir, "s")
	lab := &Lab{t: t, Dir: dir, Socket: socket, Bin: bin, server: []string{"-S", socket}}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return lab.start()
}

// NewLabelled starts a server under a unique -L label in tmux's default socket directory, so
// its clients name it the way a plain tmux does: by label, with no socket path in their argv.
func NewLabelled(t *testing.T) *Lab {
	t.Helper()
	bin := requireTools(t)
	label := "ibt-" + strconv.Itoa(os.Getpid()) + "-" + strconv.FormatInt(time.Now().UnixNano(), 36)
	lab := &Lab{t: t, Bin: bin, server: []string{"-L", label}}
	lab.start()
	lab.Socket = lab.Tmux("display-message", "-p", "#{socket_path}")
	return lab
}

func requireTools(t *testing.T) string {
	bin, python := tools()
	if bin == "" || python == "" {
		t.Skip("tmux or python3 unavailable")
	}
	return bin
}

func (l *Lab) start() *Lab {
	l.t.Cleanup(func() { _ = exec.Command(l.Bin, append(l.server, "kill-server")...).Run() })
	l.Tmux("-f", "/dev/null", "new-session", "-d", "-s", "main", "sleep 300")
	return l
}

// Env is the environment for tmux clients: the test's own without a surrounding $TMUX.
func Env() []string {
	var env []string
	for _, entry := range os.Environ() {
		if !strings.HasPrefix(entry, "TMUX=") {
			env = append(env, entry)
		}
	}
	return append(env, "TERM=xterm-256color")
}

// Tmux runs a tmux command against the lab's server and returns its trimmed output.
func (l *Lab) Tmux(args ...string) string {
	l.t.Helper()
	cmd := exec.Command(l.Bin, append(append([]string{"-u"}, l.server...), args...)...)
	cmd.Env = Env()
	out, err := cmd.CombinedOutput()
	if err != nil {
		l.t.Fatalf("tmux %v: %s %v", args, out, err)
	}
	return strings.TrimSpace(string(out))
}

// ServerPID is the PID of the lab's server.
func (l *Lab) ServerPID() int {
	l.t.Helper()
	pid, err := strconv.Atoi(l.Tmux("display-message", "-p", "#{pid}"))
	if err != nil {
		l.t.Fatal(err)
	}
	return pid
}

// SessionID is the id of the named session.
func (l *Lab) SessionID(name string) string {
	l.t.Helper()
	return l.Tmux("display-message", "-p", "-t", name, "#{session_id}")
}

// Client is a tmux client attached through a pseudo-terminal.
type Client struct {
	PID int // the tmux client process
	TTY string
	cmd *exec.Cmd
}

// Detach ends the client.
func (c *Client) Detach() {
	if c.PID > 0 {
		_ = syscall.Kill(c.PID, syscall.SIGKILL)
	}
	_ = c.cmd.Process.Kill()
	_ = c.cmd.Wait()
}

// Attach attaches a new interactive client to session and waits until the server lists it.
func (l *Lab) Attach(session string) *Client {
	l.t.Helper()
	_, python := tools()
	known := map[string]bool{}
	for _, row := range l.humanClients() {
		known[row[1]] = true
	}
	cmd := exec.Command(python, append(append([]string{"-c", ptySpawn, l.Bin}, l.server...), "attach-session", "-t", session)...)
	cmd.Env = Env()
	input, err := cmd.StdinPipe()
	if err != nil {
		l.t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		l.t.Fatal(err)
	}
	client := &Client{cmd: cmd}
	l.t.Cleanup(func() { input.Close(); client.Detach() })
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		for _, row := range l.humanClients() {
			if !known[row[1]] {
				client.PID, _ = strconv.Atoi(row[0])
				client.TTY = row[1]
				return client
			}
		}
	}
	l.t.Fatal("client did not attach")
	return nil
}

func (l *Lab) humanClients() [][]string {
	return l.clients("0")
}

// ControlClients lists the PIDs of the control-mode clients attached to the server.
func (l *Lab) ControlClients() []int {
	var pids []int
	for _, row := range l.clients("1") {
		pid, _ := strconv.Atoi(row[0])
		pids = append(pids, pid)
	}
	return pids
}

func (l *Lab) clients(control string) [][]string {
	cmd := exec.Command(l.Bin, append(append([]string{"-u"}, l.server...), "list-clients", "-F", "#{client_control_mode} #{client_pid} #{client_tty}")...)
	cmd.Env = Env()
	out, _ := cmd.Output()
	var rows [][]string
	for _, line := range strings.Split(string(out), "\n") {
		// A control client has no terminal, so its row has no third field.
		if f := strings.Fields(line); len(f) >= 2 && f[0] == control {
			rows = append(rows, append(f[1:], ""))
		}
	}
	return rows
}
