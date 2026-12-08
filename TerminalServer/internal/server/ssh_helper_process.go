package server

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

type sshHelperProcess struct {
	input   *os.File
	output  *os.File
	command *exec.Cmd
	done    chan struct{}
	once    sync.Once
	stderr  *sshHelperStderr
	err     error
}
type sshHelperStderr struct {
	mu    sync.Mutex
	count int
}

func (w *sshHelperStderr) Write(data []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.count += len(data)
	if w.count > 64*1024 {
		return 0, errors.New("helper stderr overflow")
	}
	return len(data), nil
}
func (w *sshHelperStderr) empty() bool { w.mu.Lock(); defer w.mu.Unlock(); return w.count == 0 }

func sshMuxCommand(executable string, profile sshprofile.Profile, directory string, prefix, tail []string) (*exec.Cmd, error) {
	base, err := sshprofile.Arguments(profile)
	if err != nil {
		return nil, err
	}
	slave := sshprofile.SlaveArguments(base, filepath.Join(directory, "s"), false)
	args := make([]string, 0, len(prefix)+len(slave)+len(tail))
	args = append(args, prefix...)
	args = append(args, slave...)
	args = append(args, tail...)
	cmd := exec.Command(executable, args...)
	cmd.Env, cmd.Dir, err = sshprofile.OwnerEnvironment()
	if err != nil {
		return nil, err
	}
	// The private mux is already authenticated. Helpers never acquire a new
	// identity, invoke askpass, or use an agent if the mux disappears.
	filtered := cmd.Env[:0]
	for _, entry := range cmd.Env {
		if !strings.HasPrefix(entry, "SSH_AUTH_SOCK=") {
			filtered = append(filtered, entry)
		}
	}
	cmd.Env = filtered
	return cmd, nil
}

func startSSHHelper(ctx context.Context, profile sshprofile.Profile, directory, remoteCommand string) (*sshHelperProcess, error) {
	cmd, err := sshMuxCommand("/usr/bin/ssh", profile, directory, []string{"-T", "-o", "BatchMode=yes"}, []string{remoteCommand})
	if err != nil {
		return nil, err
	}
	return startSSHHelperCommand(ctx, cmd)
}

func startSSHHelperCommand(ctx context.Context, cmd *exec.Cmd) (*sshHelperProcess, error) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	inputRead, inputWrite, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	outputRead, outputWrite, err := os.Pipe()
	if err != nil {
		inputRead.Close()
		inputWrite.Close()
		return nil, err
	}
	p := &sshHelperProcess{input: inputWrite, output: outputRead, command: cmd, done: make(chan struct{}), stderr: &sshHelperStderr{}}
	cmd.Stdin, cmd.Stdout, cmd.Stderr = inputRead, outputWrite, p.stderr
	err = cmd.Start()
	inputRead.Close()
	outputWrite.Close()
	if err != nil {
		inputWrite.Close()
		outputRead.Close()
		return nil, err
	}
	go func() { p.err = cmd.Wait(); close(p.done) }()
	go func() {
		select {
		case <-ctx.Done():
			p.Close()
		case <-p.done:
		}
	}()
	return p, nil
}
func (p *sshHelperProcess) Read(data []byte) (int, error)  { return p.output.Read(data) }
func (p *sshHelperProcess) Write(data []byte) (int, error) { return p.input.Write(data) }
func (p *sshHelperProcess) Close() error {
	p.once.Do(func() {
		p.input.Close()
		p.output.Close()
		select {
		case <-p.done:
			return
		default:
		}
		syscall.Kill(-p.command.Process.Pid, syscall.SIGTERM)
		go func() {
			select {
			case <-p.done:
			case <-time.After(2 * time.Second):
				syscall.Kill(-p.command.Process.Pid, syscall.SIGKILL)
			}
		}()
	})
	return nil
}
func runSSHHelper(ctx context.Context, profile sshprofile.Profile, directory, command string, input []byte) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	p, err := startSSHHelper(ctx, profile, directory, command)
	if err != nil {
		return nil, err
	}
	defer p.Close()
	written := make(chan error, 1)
	go func() { _, err := io.Copy(p.input, bytes.NewReader(input)); p.input.Close(); written <- err }()
	output, err := io.ReadAll(io.LimitReader(p, 64*1024+1))
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if err != nil || len(output) > 64*1024 {
		return nil, errors.New("helper output failed")
	}
	select {
	case err = <-written:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if err != nil {
		return nil, err
	}
	select {
	case <-p.done:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	var status *exec.ExitError
	if errors.As(p.err, &status) && status.ExitCode() == 78 {
		return nil, status
	}
	if p.err != nil || !p.stderr.empty() {
		return nil, errors.New("helper command failed")
	}
	return output, nil
}
