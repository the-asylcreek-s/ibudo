package server

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/trace"
)

type sshHelperStartupFixture struct {
	s            *server
	c            *sshConnection
	ctx          context.Context
	root         string
	home         string
	installation sshclient.Installation
	run          sshclient.RunCommand
}

func newSSHHelperStartupFixture(t *testing.T) *sshHelperStartupFixture {
	t.Helper()
	root, err := filepath.Abs("../../../Ibudo/remote-helpers")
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
	s.sshHelperRetryDelays = []time.Duration{10 * time.Millisecond, 20 * time.Millisecond, 40 * time.Millisecond}
	s.host = &hostServices{owner: s, changed: make(chan struct{}), trace: trace.New(t.TempDir(), hostapi.Identity{})}
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshConnected
	channel, err := sshclient.NewCWDChannel()
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	c := &sshConnection{snapshot: snapshot, cwdChannel: channel, cancel: cancel}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: c}

	kernel, machine := "Darwin", "arm64"
	if runtime.GOOS == "linux" {
		kernel, machine = "Linux", runtime.GOARCH
	}
	probe := strings.Join([]string{kernel, machine, "/fake-home", string(artifact.SelfCheck()) + "\n", "1", ""}, "\x00")
	return &sshHelperStartupFixture{
		s: s, c: c, ctx: ctx, root: root, home: t.TempDir(),
		installation: sshclient.Installation{Catalog: catalog, Artifact: artifact},
		run: func(_ context.Context, command string, _ []byte) ([]byte, error) {
			if strings.HasPrefix(command, sshclient.ScriptCommand("probe")) {
				return []byte(probe), nil
			}
			return nil, nil
		},
	}
}

func (f *sshHelperStartupFixture) transport(command string) sshclient.Transport {
	if command == f.installation.TransportCommand(sshclient.Primary) {
		return sshclient.Primary
	}
	return sshclient.Filesystem
}

// process starts the real helper for the transport the command asks for.
func (f *sshHelperStartupFixture) process(ctx context.Context, command string) (*sshHelperProcess, error) {
	cmd := exec.Command(filepath.Join(f.root, f.installation.Artifact.Path), "serve", "--stdio", "--transport", string(f.transport(command)))
	cmd.Env = append(os.Environ(), "HOME="+f.home)
	return startSSHHelperCommand(ctx, cmd)
}

func TestSSHHelperStartsBothTransportsConcurrently(t *testing.T) {
	t.Parallel()
	f := newSSHHelperStartupFixture(t)
	var requests atomic.Int32
	bothRequested := make(chan struct{})
	launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
		if requests.Add(1) == 2 {
			close(bothRequested)
		}
		select {
		case <-bothRequested:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
		return f.process(ctx, command)
	}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		f.s.superviseSSHHelpers(f.ctx, f.c, f.root, f.run, launch, func(context.Context) bool { return true })
	}()
	defer func() {
		f.c.cancel()
		<-stopped
	}()
	waitSSHHelper(t, f.s, f.c, "ready", "")
	if got := requests.Load(); got != 2 {
		t.Fatalf("launch requests = %d, want 2", got)
	}
}

func TestSSHHelperFilesystemStartFailureClosesPrimary(t *testing.T) {
	t.Parallel()
	f := newSSHHelperStartupFixture(t)
	primary := make(chan *sshHelperProcess, 1)
	launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
		if f.transport(command) == sshclient.Filesystem {
			return nil, errors.New("filesystem launch failed")
		}
		process, err := f.process(ctx, command)
		if err == nil {
			primary <- process
		}
		return process, err
	}
	ctx, cancel := context.WithCancel(f.ctx)
	defer cancel()
	h := &sshHelperSession{context: ctx, cancel: cancel}
	snapshot := sshHelperSnapshot{SessionID: "session"}
	failure := f.s.runSSHHelperSession(f.c, h, snapshot, f.c.cwdChannel.Configuration(), &f.installation, launch, func() {})
	if failure.stage != "handshake" || failure.code != "start_failed" {
		t.Fatalf("failure = %+v, want the filesystem start failure", failure)
	}
	select {
	case <-(<-primary).done:
	case <-time.After(5 * time.Second):
		t.Fatal("primary transport still running after the filesystem failed")
	}
}

func TestSSHGitRetiredSessionsAreCapped(t *testing.T) {
	t.Parallel()
	f := newSSHHelperStartupFixture(t)
	primaries := make(chan *sshHelperProcess, 8)
	launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
		process, err := f.process(ctx, command)
		if err == nil && f.transport(command) == sshclient.Primary {
			primaries <- process
		}
		return process, err
	}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		f.s.superviseSSHHelpers(f.ctx, f.c, f.root, f.run, launch, func(context.Context) bool { return true })
	}()
	defer func() {
		f.c.cancel()
		<-stopped
	}()
	sessions := []string{waitSSHHelper(t, f.s, f.c, "ready", "").SessionID}
	for range 4 {
		if err := (<-primaries).command.Process.Kill(); err != nil {
			t.Fatal(err)
		}
		sessions = append(sessions, waitSSHHelper(t, f.s, f.c, "ready", sessions[len(sessions)-1]).SessionID)
	}
	f.s.mu.Lock()
	var retired []string
	for id := range f.c.retiredGit {
		retired = append(retired, id)
	}
	f.s.mu.Unlock()
	slices.Sort(retired)
	want := []string{sessions[2], sessions[3]}
	slices.Sort(want)
	if !slices.Equal(retired, want) {
		t.Fatalf("retired sessions = %v, want the two newest %v", retired, want)
	}
}
