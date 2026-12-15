package server

import (
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/trace"
	"time"
)

type sshHelperFailure struct {
	stage, code string
	duration    time.Duration
}

func (f sshHelperFailure) Error() string { return f.stage + ": " + f.code }

func (f sshHelperFailure) permanent() bool {
	return f.code == "incompatible_artifact" || f.code == "missing_catalog" || f.code == "protocol_mismatch"
}

func newSSHHelperFailure(stage, code string, started time.Time) sshHelperFailure {
	return sshHelperFailure{stage, code, time.Since(started)}
}

func (s *server) traceSSHHelperFailure(generation string, failure sshHelperFailure) {
	if s.host == nil || !hostapi.ValidUUID(generation) {
		return
	}
	switch failure.stage {
	case "probe", "upload", "self_check", "handshake", "health", "transport_exit", "reconnect":
	default:
		return
	}
	switch failure.code {
	case "missing_catalog", "incompatible_artifact", "nonce_failed", "invalid_output", "command_failed",
		"start_failed", "timeout", "protocol_mismatch", "stderr_received", "miss_limit", "transport_closed",
		"retry_started":
	default:
		return
	}
	status := "failed"
	if failure.code == "retry_started" {
		status = "started"
	}
	s.host.trace.Append(trace.Record{
		Name: "ssh.helper." + status, Status: status, Code: failure.code,
		DurationMS: max(1, failure.duration.Milliseconds()),
		Metadata:   map[string]any{"stage": failure.stage, "connection_generation": generation},
	})
}

// IBD-721 trigger signal: a filesystem client hit its request budget ("retired") or the
// replacement was refused because two retired clients are still draining ("gave_up").
func (s *server) traceSSHFilesystemBudget(generation, code string, requests, pending int) {
	if s.host == nil || !hostapi.ValidUUID(generation) {
		return
	}
	s.host.trace.Append(trace.Record{
		Name: "ssh.filesystem.budget", Status: code, Code: code,
		Metadata: map[string]any{"connection_generation": generation, "requests": requests, "pending": pending},
	})
}
