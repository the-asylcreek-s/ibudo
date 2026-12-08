package server

import (
	"context"
	"time"
)

var (
	sshHelperHealthIdle     = 15 * time.Second
	sshHelperHealthDeadline = 10 * time.Second
	sshHelperHealthMisses   = 3
)

type sshHelperHealthClient interface {
	LastInbound() time.Time
	Health(context.Context) error
	Done() <-chan struct{}
}

func monitorSSHHelperHealth(ctx context.Context, primary sshHelperHealthClient) <-chan struct{} {
	return monitorSSHHelperHealthWithTiming(ctx, primary, sshHelperHealthIdle, sshHelperHealthDeadline, sshHelperHealthMisses)
}

func monitorSSHHelperHealthWithTiming(ctx context.Context, primary sshHelperHealthClient, idle, deadline time.Duration, maxMisses int) <-chan struct{} {
	failed := make(chan struct{})
	go func() {
		lastInbound := primary.LastInbound()
		nextProbe := lastInbound.Add(idle)
		misses := 0
		var pending <-chan error
		for {
			timer := time.NewTimer(time.Until(nextProbe))
			select {
			case <-ctx.Done():
				timer.Stop()
				return
			case <-primary.Done():
				timer.Stop()
				return
			case <-timer.C:
			}
			if activity := primary.LastInbound(); activity.After(lastInbound) {
				lastInbound, misses = activity, 0
				nextProbe = activity.Add(idle)
				continue
			}

			probeCtx, cancel := context.WithTimeout(ctx, deadline)
			// A call from an earlier window may still be stuck writing to a stalled
			// transport. Its late result is not this window's answer, so start a
			// fresh probe once it exits and keep at most one call in flight.
			fresh := pending == nil
			if fresh {
				pending = startHealthProbe(probeCtx, primary)
			}
		wait:
			for {
				select {
				case <-pending:
					pending = nil
					if fresh || probeCtx.Err() != nil {
						break wait
					}
					fresh = true
					pending = startHealthProbe(probeCtx, primary)
				case <-probeCtx.Done():
					break wait
				case <-primary.Done():
					cancel()
					return
				}
			}
			cancel()
			if ctx.Err() != nil {
				return
			}
			if activity := primary.LastInbound(); activity.After(lastInbound) {
				lastInbound, misses = activity, 0
				nextProbe = time.Now().Add(idle)
				continue
			}
			misses++
			if misses >= maxMisses {
				close(failed)
				return
			}
			// Consecutive misses probe back to back so detection is idle + misses*deadline.
			nextProbe = time.Now()
		}
	}()
	return failed
}

func startHealthProbe(ctx context.Context, primary sshHelperHealthClient) <-chan error {
	result := make(chan error, 1)
	go func() { result <- primary.Health(ctx) }()
	return result
}
