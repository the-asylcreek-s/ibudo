package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"time"

	"ibudo-remote/gitrepository"
)

// Recording never retries the operation. The writer owns bounded pending
// evidence and non-recursive health counters when storage is unavailable.
func (h *hostServices) recordOwnerEvent(event hostActivityEvent) {
	if h == nil || h.activity == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
	defer cancel()
	err := h.activity.write(ctx, event)
	h.trace.ownerEvent(event, err != nil)
}

func ownerEventID(kind string, parts ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(parts, "\x00")))
	return kind + "/" + hex.EncodeToString(sum[:])
}

func ownerEvent(id, operationID, category, kind, status string, metadata map[string]any) hostActivityEvent {
	severity := "info"
	if status == "failed" || status == "blocked" {
		severity = "warning"
	}
	if operationID == "" {
		operationID = id
	}
	if !activityCode.MatchString(operationID) {
		operationID = ownerEventID("operation", operationID)
	}
	return hostActivityEvent{ID: id, OperationID: operationID, Category: category, EventType: kind, Severity: severity, Status: status, Metadata: metadata}
}

func (s *server) recordTerminalOwnerEvent(id, kind string, code *int, intentional bool, contexts ...hostActivityContext) {
	if s.host == nil {
		return
	}
	metadata := map[string]any{"resource_id": ownerEventID("terminal", id)}
	status := "succeeded"
	if kind == "lost" {
		status = "blocked"
		metadata["reason"] = "server_restarted"
	}
	if code != nil {
		metadata["exit_code"] = *code
		if *code != 0 && !intentional {
			status = "failed"
		}
	}
	if intentional {
		metadata["reason"] = "intentional_close"
	}
	eventID := ownerEventID("terminal", s.id, id, kind)
	if kind == "failed" {
		eventID = ownerEventID("terminal", s.id, id, kind, time.Now().UTC().Format(time.RFC3339Nano))
	}
	event := ownerEvent(eventID, "", "terminal", "terminal."+kind, status, metadata)
	event.Context = hostActivityContext{PaneKind: activityText("terminal"), PaneTitle: activityText("Terminal"), ScopeType: activityText("pane"), ScopeID: activityText(metadata["resource_id"].(string))}
	if len(contexts) > 0 {
		event.Context.CWD = contexts[0].CWD
		event.Context.HostAlias = contexts[0].HostAlias
	}
	if kind == "failed" {
		event.Status, event.Severity, event.DiagnosticCode = "failed", "warning", "launch_failed"
	}
	if kind == "lost" {
		event.DiagnosticCode = "server_restarted"
	}
	s.host.recordOwnerEvent(event)
}

// Call with server.mu held. Compare lifecycle only: CWD and capability snapshots
// can change frequently without representing another owner transition.
func (s *server) recordSSHConnectionOwnerEvent(c *sshConnection) {
	if s.host == nil || c.activityState == c.snapshot.State {
		return
	}
	state := c.snapshot.State
	previous := c.activityState
	if state == sshConnected {
		c.activityConnected = true
	}
	c.activityState = state
	if state == sshStarting || state == sshAuthenticating || state == sshDisconnecting {
		return
	}
	r := c.snapshot.Resource
	status := "succeeded"
	if state == sshAccepted {
		status = "started"
	}
	if state == sshFailed {
		status = "failed"
	}
	if state == sshLost {
		status = "blocked"
	}
	kind := "ssh.connection." + string(state)
	key := string(state)
	if state == sshAccepted || state == sshConnected || ((state == sshFailed || state == sshDisconnected) && !c.activityConnected) {
		key = "connect"
	}
	event := ownerEvent(ownerEventID("ssh", r.ConnectionID, r.Generation, key), r.OperationID, "ssh", kind, status, map[string]any{"resource_id": r.ConnectionID, "generation": r.Generation, "outcome": string(state)})
	event.Context = sshActivityContext(c)
	if state == sshDisconnected && !c.activityConnected {
		event.Status, event.Severity, event.DiagnosticCode = "blocked", "warning", "connection_not_established"
		if previous == sshAccepted || previous == sshDisconnecting {
			event.DiagnosticCode = "cancelled"
			event.Metadata["cancelled"] = true
		}
	}
	if c.snapshot.ExitCode != nil {
		event.Metadata["exit_code"] = *c.snapshot.ExitCode
	}
	switch c.snapshot.Error {
	case "server_restarted", "process_exited", "launch_failed", "state_persistence_failed":
		event.DiagnosticCode = c.snapshot.Error
	}
	s.host.recordOwnerEvent(event)
}

func (s *server) recordSSHHelperOwnerEvent(c *sshConnection, snapshot sshHelperSnapshot) {
	if s.host == nil || (c.activityHelperGeneration == snapshot.Generation && c.activityHelperState == snapshot.State) {
		return
	}
	c.activityHelperGeneration, c.activityHelperState = snapshot.Generation, snapshot.State
	if snapshot.State == "bootstrapping" {
		return
	}
	status := "succeeded"
	if snapshot.State != "ready" && snapshot.State != "ended" {
		status = "failed"
	}
	event := ownerEvent(ownerEventID("helper", c.snapshot.Resource.ConnectionID, snapshot.Generation, snapshot.State), c.snapshot.Resource.OperationID, "remote_helper", "ssh.helper."+snapshot.State, status, map[string]any{"resource_id": c.snapshot.Resource.ConnectionID, "generation": snapshot.Generation})
	event.Context = sshActivityContext(c)
	if status == "failed" {
		event.DiagnosticCode = "helper_unavailable"
	}
	s.host.recordOwnerEvent(event)
}

func gitOwnerMutation(request gitrepository.Request) bool {
	// A remote GitHub context also accompanies reads; lease ownership alone does
	// not turn discovery, inspection or status traffic into a mutation.
	request.GitHubContext = ""
	return gitRequiresLease(request)
}

func (j *sshUploadJob) recordOwnerOutcomeLocked() {
	if j.recordOwnerEvent == nil || j.activity == nil || j.activityFinal || !j.terminal() {
		return
	}
	j.activityFinal = true
	event := *j.activity
	event.Metadata = map[string]any{"operation": j.activity.Metadata["operation"], "transport": "ssh", "bytes": j.status.Received, "outcome": j.status.State}
	for _, key := range []string{"display_name", "source_name", "destination_name"} {
		if value, ok := j.activity.Metadata[key]; ok {
			event.Metadata[key] = value
		}
	}
	event.Status = "succeeded"
	if j.status.State != "completed" {
		event.Status, event.Severity, event.DiagnosticCode = "failed", "warning", "transfer_failed"
	}
	if j.status.State == "unconfirmed" {
		event.Status, event.DiagnosticCode = "blocked", "unconfirmed"
		event.Metadata["uncertain"] = true
	}
	if j.activityCancelled && j.status.State != "unconfirmed" {
		event.Status, event.DiagnosticCode = "blocked", "cancelled"
		event.Metadata["outcome"] = "cancelled"
		event.Metadata["cancelled"] = true
	}
	duration := time.Since(j.activityStarted).Milliseconds()
	event.DurationMS = &duration
	j.recordOwnerEvent(event)
}

func sshActivityContext(c *sshConnection) hostActivityContext {
	return hostActivityContext{HostAlias: activityText(c.profile.DisplayName), ScopeType: activityText("host"), ScopeID: activityText(c.snapshot.Resource.ConnectionID)}
}
