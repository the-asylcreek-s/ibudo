package ports

import (
	"bytes"
	"context"
	"errors"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type hostPortProcessResult struct {
	Stdout              []byte `json:"stdout"`
	Stderr              []byte `json:"stderr"`
	ExitCode            int    `json:"exitCode"`
	Unavailable         bool   `json:"unavailable"`
	SpawnFailed         bool   `json:"spawnFailed"`
	TimedOut            bool   `json:"timedOut"`
	Cancelled           bool   `json:"cancelled"`
	StdoutLimitExceeded bool   `json:"stdoutLimitExceeded"`
	StderrLimitExceeded bool   `json:"stderrLimitExceeded"`
}

type hostPortScan struct {
	Listeners hostPortProcessResult `json:"listeners"`
	Processes hostPortProcessResult `json:"processes"`
}

// Several viewers refreshing at once share one lsof run: a caller that arrives while a scan is
// in flight waits for that scan. The scan itself stops only when every waiter has gone.
var flight struct {
	sync.Mutex
	call *scanCall
}

type scanCall struct {
	done    chan struct{}
	result  hostPortScan
	waiters int
	cancel  context.CancelFunc
}

// Only these fixed discovery commands run here; clients cannot supply commands or PIDs.
func Scan(ctx context.Context) hostPortScan {
	flight.Lock()
	call := flight.call
	if call == nil {
		scanCtx, cancel := context.WithCancel(context.WithoutCancel(ctx))
		call = &scanCall{done: make(chan struct{}), cancel: cancel}
		flight.call = call
		go func() {
			result := runScan(scanCtx)
			cancel()
			flight.Lock()
			if flight.call == call {
				flight.call = nil
			}
			flight.Unlock()
			call.result = result
			close(call.done)
		}()
	}
	call.waiters++
	flight.Unlock()
	select {
	case <-call.done:
		return call.result
	case <-ctx.Done():
		flight.Lock()
		call.waiters--
		if call.waiters == 0 {
			if flight.call == call {
				flight.call = nil
			}
			call.cancel()
		}
		flight.Unlock()
		empty := hostPortProcessResult{Stdout: []byte{}, Stderr: []byte{}, ExitCode: -1, Cancelled: true}
		return hostPortScan{Listeners: empty, Processes: hostPortProcessResult{Stdout: []byte{}, Stderr: []byte{}}}
	}
}

// runScan is replaceable so tests can count executions.
var runScan = scan

func scan(ctx context.Context) hostPortScan {
	listeners := runHostPortCommand(ctx, "/usr/sbin/lsof", []string{"-b", "-w", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcnt"}, 1024*1024)
	result := hostPortScan{Listeners: listeners, Processes: hostPortProcessResult{Stdout: []byte{}, Stderr: []byte{}}}
	if listeners.ExitCode != 0 || listeners.StdoutLimitExceeded || listeners.StderrLimitExceeded {
		return result
	}
	pids := hostListenerPIDs(listeners.Stdout)
	if len(pids) == 0 {
		return result
	}
	// Bound the combined base64 payload below the service envelope limit.
	result.Processes = runHostPortCommand(ctx, "/bin/ps", []string{"-p", strings.Join(pids, ","), "-o", "pid=", "-o", "comm=", "-o", "command="}, 256*1024)
	return result
}

func hostListenerPIDs(data []byte) []string {
	seen := map[int]bool{}
	for _, line := range bytes.Split(data, []byte{'\n'}) {
		if len(line) < 2 || line[0] != 'p' {
			continue
		}
		pid, err := strconv.Atoi(string(line[1:]))
		if err == nil && pid > 0 {
			seen[pid] = true
		}
	}
	pids := make([]int, 0, len(seen))
	for pid := range seen {
		pids = append(pids, pid)
	}
	sort.Ints(pids)
	if len(pids) > 1024 {
		pids = pids[:1024]
	}
	result := make([]string, len(pids))
	for i, pid := range pids {
		result[i] = strconv.Itoa(pid)
	}
	return result
}

type hostPortOutput struct {
	bytes.Buffer
	limit    int
	exceeded bool
	cancel   context.CancelFunc
}

func (b *hostPortOutput) Write(p []byte) (int, error) {
	n := len(p)
	remaining := b.limit - b.Len()
	if len(p) > remaining {
		p = p[:remaining]
		b.exceeded = true
		b.cancel()
	}
	b.Buffer.Write(p)
	return n, nil
}

func runHostPortCommand(parent context.Context, executable string, args []string, limit int) hostPortProcessResult {
	ctx, cancel := context.WithTimeout(parent, 5*time.Second)
	defer cancel()
	stdout := &hostPortOutput{limit: limit, cancel: cancel}
	stderr := &hostPortOutput{limit: 65536, cancel: cancel}
	cmd := exec.CommandContext(ctx, executable, args...)
	cmd.Stdout, cmd.Stderr = stdout, stderr
	cmd.WaitDelay = time.Second
	err := cmd.Run()
	result := hostPortProcessResult{Stdout: append([]byte{}, stdout.Bytes()...), Stderr: append([]byte{}, stderr.Bytes()...), StdoutLimitExceeded: stdout.exceeded, StderrLimitExceeded: stderr.exceeded}
	if err == nil {
		return result
	}
	result.ExitCode = -1
	if cmd.ProcessState != nil {
		result.ExitCode = cmd.ProcessState.ExitCode()
	}
	result.TimedOut = errors.Is(ctx.Err(), context.DeadlineExceeded)
	result.Cancelled = parent.Err() != nil
	var exit *exec.ExitError
	result.SpawnFailed = !errors.As(err, &exit) && !result.TimedOut && !result.Cancelled && !stdout.exceeded && !stderr.exceeded
	result.Unavailable = errors.Is(err, exec.ErrNotFound)
	return result
}
