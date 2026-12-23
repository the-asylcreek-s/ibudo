package portscan

import (
	"bytes"
	"context"
	"errors"
	"os/exec"
	"time"
)

type limitedOutput struct {
	bytes.Buffer
	limit    int
	exceeded bool
	cancel   context.CancelFunc
}

func (b *limitedOutput) Write(p []byte) (int, error) {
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

// scan runs one fixed command; clients cannot supply commands or PIDs.
func scan(parent context.Context) (Result, error) {
	ctx, cancel := context.WithTimeout(parent, scanTimeout)
	defer cancel()
	stdout := &limitedOutput{limit: 1 << 20, cancel: cancel}
	stderr := &limitedOutput{limit: 64 << 10, cancel: cancel}
	cmd := exec.CommandContext(ctx, "/usr/sbin/lsof", "-b", "-w", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcnt")
	cmd.Stdout, cmd.Stderr = stdout, stderr
	cmd.WaitDelay = time.Second
	err := cmd.Run()
	if stdout.exceeded || stderr.exceeded {
		return Result{}, errTooLarge
	}
	if err != nil {
		if ctx.Err() != nil {
			return Result{}, ctx.Err()
		}
		var exit *exec.ExitError
		if !errors.As(err, &exit) {
			return Result{}, err
		}
		// lsof exits 1 and prints nothing when nothing listens.
		if stdout.Len() == 0 && (exit.ExitCode() != 1 || stderr.Len() > 0) {
			return Result{}, err
		}
	}
	return parseLsof(stdout.Bytes()), nil
}
