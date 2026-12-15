package remotegit

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"strings"
	"sync"
	"syscall"
	"time"
)

func (service *Service) run(parent context.Context, root string, request Request, input *os.File, emit func(Event) error) Result {
	ctx, cancel := context.WithTimeout(parent, time.Duration(request.TimeoutMS)*time.Millisecond)
	defer cancel()
	if ctx.Err() != nil {
		return Result{ExitCode: 1, Cancelled: true}
	}
	base := []string{"-C", root, "-c", "color.ui=false", "-c", "core.pager=cat", "-c", "diff.external=", "-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit"}
	env := environment(request.Environment)
	snapshot := request.Snapshot
	if owner, err := service.networkSnapshot(ctx, root, request); err != nil {
		return Result{ExitCode: 1, TimedOut: errors.Is(ctx.Err(), context.DeadlineExceeded), Cancelled: parent.Err() != nil}
	} else if owner != nil {
		snapshot = owner
	}
	if snapshot != nil {
		// A snapshot supplies the environment only; it never chooses the executable.
		env = snapshotEnvironment(snapshot, request.Environment)
	}
	cancelled := func() Result {
		return Result{ExitCode: 1, TimedOut: errors.Is(ctx.Err(), context.DeadlineExceeded), Cancelled: parent.Err() != nil}
	}
	executable, found := service.gitBinary(ctx, env)
	if ctx.Err() != nil {
		return cancelled()
	}
	if !found {
		return Result{ExitCode: 127, Code: "missing_git"}
	}
	arguments := append(base, request.Arguments...)
	if service.RestrictReadCommands && readsWithoutTransport(request.Arguments) {
		// Never retried unsandboxed: a Git that cannot run in the sandbox is replaced by the toolchain's.
		real, ok := sandboxable(executable)
		if !ok {
			if toolchain, found := service.toolchainGit(env); found {
				real, ok = sandboxable(toolchain)
			}
		}
		if !ok {
			return Result{ExitCode: 127, Code: "missing_git"}
		}
		arguments, env = restrictedRead(ctx, real, base, request.Arguments, env)
		if ctx.Err() != nil {
			return cancelled()
		}
		executable = "/usr/bin/sandbox-exec"
	}
	command := exec.Command(executable, arguments...)
	command.Env = env
	command.Stdin = input
	command.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	command.WaitDelay = time.Second
	var emission sync.Mutex
	output := func(event Event) error {
		emission.Lock()
		defer emission.Unlock()
		if err := emit(event); err != nil {
			cancel()
			return err
		}
		return nil
	}
	stdout := &boundedOutput{limit: request.StdoutLimit, kind: "stdout", emit: output}
	stderr := &boundedOutput{limit: request.StderrLimit, kind: "stderr", emit: output}
	command.Stdout, command.Stderr = stdout, stderr
	emission.Lock()
	if err := command.Start(); err != nil {
		emission.Unlock()
		code := "start_failed"
		if errors.Is(err, exec.ErrNotFound) || errors.Is(err, os.ErrNotExist) {
			code = "missing_git"
			service.forgetGit()
		}
		return Result{ExitCode: 127, Code: code}
	}
	result := Result{DidStart: true}
	if err := emit(Event{Kind: "started"}); err != nil {
		cancel()
	}
	emission.Unlock()
	stopped := make(chan struct{})
	joined := make(chan struct{})
	go func() {
		defer close(joined)
		select {
		case <-ctx.Done():
			_ = syscall.Kill(-command.Process.Pid, syscall.SIGTERM)
			timer := time.NewTimer(250 * time.Millisecond)
			defer timer.Stop()
			select {
			case <-timer.C:
			case <-stopped:
			}
			_ = syscall.Kill(-command.Process.Pid, syscall.SIGKILL)
		case <-stopped:
		}
	}()
	err := command.Wait()
	_ = syscall.Kill(-command.Process.Pid, syscall.SIGKILL)
	close(stopped)
	<-joined
	result.ExitCode = command.ProcessState.ExitCode()
	result.TimedOut = errors.Is(ctx.Err(), context.DeadlineExceeded)
	result.Cancelled = parent.Err() != nil || (ctx.Err() != nil && !result.TimedOut)
	result.StdoutTruncated, result.StderrTruncated = stdout.truncated, stderr.truncated
	if err != nil && result.ExitCode == 0 {
		result.ExitCode = 1
		result.Code = "output_failed"
	}
	if result.ExitCode == 127 {
		// The binary may have been removed under us; the next call resolves again. This run is not replayed.
		service.forgetGit()
	}
	return result
}

type boundedOutput struct {
	limit     uint64
	written   uint64
	truncated bool
	kind      string
	emit      func(Event) error
}

func (output *boundedOutput) Write(data []byte) (int, error) {
	count := len(data)
	remaining := output.limit - output.written
	if uint64(len(data)) > remaining {
		output.truncated = true
		data = data[:remaining]
	}
	for len(data) > 0 {
		length := min(len(data), ChunkBytes)
		if err := output.emit(Event{Kind: output.kind, Data: append([]byte(nil), data[:length]...)}); err != nil {
			return 0, err
		}
		output.written += uint64(length)
		data = data[length:]
	}
	return count, nil
}

func environment(overrides map[string]string) []string {
	values := map[string]string{}
	for _, item := range os.Environ() {
		key, value, ok := strings.Cut(item, "=")
		if ok {
			values[key] = value
		}
	}
	for key, value := range overrides {
		values[key] = value
	}
	for _, key := range []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CEILING_DIRECTORIES", "GIT_EXTERNAL_DIFF"} {
		delete(values, key)
	}
	values["GIT_TERMINAL_PROMPT"] = "0"
	values["GIT_OPTIONAL_LOCKS"] = "0"
	values["GIT_PAGER"] = "cat"
	values["PAGER"] = "cat"
	values["NO_COLOR"] = "1"
	result := make([]string, 0, len(values))
	for key, value := range values {
		result = append(result, key+"="+value)
	}
	return result
}

func snapshotEnvironment(snapshot, overrides map[string]string) []string {
	values := map[string]string{}
	for k, v := range snapshot {
		values[k] = v
	}
	for k, v := range overrides {
		values[k] = v
	}
	for _, k := range []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CEILING_DIRECTORIES", "GIT_EXTERNAL_DIFF"} {
		delete(values, k)
	}
	values["GIT_TERMINAL_PROMPT"] = "0"
	values["GIT_OPTIONAL_LOCKS"] = "0"
	values["GIT_PAGER"] = "cat"
	values["PAGER"] = "cat"
	values["NO_COLOR"] = "1"
	result := []string{}
	for k, v := range values {
		result = append(result, k+"="+v)
	}
	return result
}
