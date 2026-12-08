package remoteservers

import (
	"context"
	"os/exec"
	"strings"
	"sync"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

type remoteSSHOutput struct {
	mu      sync.Mutex
	content strings.Builder
	limit   int
}

func (o *remoteSSHOutput) Write(p []byte) (int, error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	_, _ = o.content.Write(p[:min(len(p), o.limit-o.content.Len())])
	return len(p), nil
}

func (o *remoteSSHOutput) text() string {
	o.mu.Lock()
	defer o.mu.Unlock()
	return o.content.String()
}

func (o *remoteSSHOutput) reset() {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.content.Reset()
}

type remoteSSHProcess struct {
	cmd    *exec.Cmd
	done   chan struct{}
	stdout remoteSSHOutput
	stderr remoteSSHOutput
	err    error // read only after done closes
}

func startRemoteSSH(ctx context.Context, executable string, args []string, captureStdout bool) (*remoteSSHProcess, error) {
	env, home, err := sshprofile.OwnerEnvironment()
	if err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	cmd := exec.Command(executable, args...)
	cmd.Dir, cmd.Env = home, append(env, "LC_ALL=C")
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	// A proxy can retain a pipe after ssh itself exits. Bound the wait for it.
	cmd.WaitDelay = 250 * time.Millisecond
	process := &remoteSSHProcess{
		cmd: cmd, done: make(chan struct{}),
		stderr: remoteSSHOutput{limit: 8192}, stdout: remoteSSHOutput{limit: remoteDiscoveryLimit + 1},
	}
	cmd.Stderr = &process.stderr
	if captureStdout {
		cmd.Stdout = &process.stdout
	}
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	go func() {
		process.err = cmd.Wait()
		process.killGroup()
		close(process.done)
	}()
	return process, nil
}

func (p *remoteSSHProcess) killGroup() {
	_ = syscall.Kill(-p.cmd.Process.Pid, syscall.SIGKILL)
}

func (p *remoteSSHProcess) stop() {
	select {
	case <-p.done:
		return
	default:
		p.killGroup()
		<-p.done
	}
}
