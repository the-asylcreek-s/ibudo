package server

import (
	"bytes"
	"context"
	"errors"
	"fmt"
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

// Every helper exit after a session was ready is a fresh failure: the connection
// must recover again, with the existing shell reporting its folder, however many
// times that happens (more than the retry budget of consecutive failures).
func TestSSHHelperRecoversFromRepeatedExitsAfterReady(t *testing.T) {
	t.Parallel()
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
	s.sshHelperRetryDelays = []time.Duration{10 * time.Millisecond, 20 * time.Millisecond}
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
	home, err := os.MkdirTemp("/tmp", "ibudo-cwd-restart-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(home)
	binary := filepath.Join(root, artifact.Path)
	installation := sshclient.Installation{Catalog: catalog, Artifact: artifact}
	primaries, filesystems := make(chan *sshHelperProcess, 4), make(chan *sshHelperProcess, 4)
	launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
		transport := sshclient.Filesystem
		if command == installation.TransportCommand(sshclient.Primary) {
			transport = sshclient.Primary
		}
		cmd := exec.Command(binary, "serve", "--stdio", "--transport", string(transport))
		cmd.Env = append(os.Environ(), "HOME="+home)
		process, err := startSSHHelperCommand(ctx, cmd)
		if err == nil && transport == sshclient.Primary {
			primaries <- process
		} else if err == nil {
			filesystems <- process
		}
		return process, err
	}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		s.superviseSSHHelpers(ctx, c, root, run, launch, func(context.Context) bool { return true })
	}()
	defer func() {
		cancel()
		<-stopped
	}()

	// report runs the shell's reporter CLI; exit 4 means "start a new reporter".
	report := func(instance string, sequence int, path string) int {
		command := exec.Command(binary, "internal-cwd-report")
		command.Env = []string{"HOME=" + home, "PATH=/usr/bin:/bin"}
		command.Stdin = bytes.NewReader([]byte(channel.Configuration() + "\x00bash\x00" + instance + "\x00" + fmt.Sprint(sequence) + "\x00" + path + "\x00"))
		var exitError *exec.ExitError
		if err := command.Run(); errors.As(err, &exitError) {
			return exitError.ExitCode()
		} else if err != nil {
			t.Fatal(err)
		}
		return 0
	}
	waitCWD := func(path string) bool {
		deadline := time.Now().Add(time.Second)
		for time.Now().Before(deadline) {
			s.mu.Lock()
			helper := c.snapshot.Helper
			ok := helper != nil && helper.State == "ready" && helper.CWD != nil && helper.CWD.Path == path
			s.mu.Unlock()
			if ok {
				return true
			}
			time.Sleep(5 * time.Millisecond)
		}
		return false
	}

	ready := waitSSHHelper(t, s, c, "ready", "")
	instance, sequence := "shell-0", 0
	paths := []string{"/tmp", "/usr", "/var", "/etc", "/bin"}
	for cycle, path := range paths {
		if cycle > 0 {
			// pkill -f "ibudo-remote serve" takes down every helper at once.
			for _, process := range []*sshHelperProcess{<-primaries, <-filesystems} {
				// Losing one helper makes the server stop the other, so it can already be gone.
				if err := process.command.Process.Signal(syscall.SIGTERM); err != nil && !errors.Is(err, os.ErrProcessDone) {
					t.Fatal(err)
				}
			}
			ready = waitSSHHelper(t, s, c, "ready", ready.SessionID)
		}
		// The shell's prompts, as its script sends them: exit 4 starts a new reporter.
		reported := false
		for prompt := 0; prompt < 3 && !reported; prompt++ {
			switch report(instance, sequence, path) {
			case 0:
				sequence++
				reported = waitCWD(path)
			case 4:
				instance, sequence = fmt.Sprintf("shell-%d-%d", cycle, prompt), 0
			}
		}
		if !reported {
			s.mu.Lock()
			helper := *c.snapshot.Helper
			s.mu.Unlock()
			t.Fatalf("cycle %d: no folder %s after three prompts: %+v", cycle, path, helper)
		}
	}
}
