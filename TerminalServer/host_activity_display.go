package main

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// Display fields are deliberately separate from diagnostic metadata. They may
// contain local names and paths, and must never be copied into the trace sink.
var activityDisplaySecrets = []*regexp.Regexp{
	regexp.MustCompile(`(?i)\b(password|passwd|token|secret|api[_-]?key|authorization)\s*[:=]\s*[^\s,;]+`),
	regexp.MustCompile(`(?i)\b(bearer|basic)\s+[^\s,;]+`),
	regexp.MustCompile(`(?i)[a-z][a-z0-9+.-]*://[^\s/@]+@`),
	regexp.MustCompile(`\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|sk-[A-Za-z0-9_-]+)\b`),
}

func activityDisplayText(value string) string { return boundedActivityDisplayText(value, 256) }

func boundedActivityDisplayText(value string, limit int) string {
	if strings.Contains(value, "-----BEGIN ") {
		return "[redacted]"
	}
	for _, pattern := range activityDisplaySecrets {
		value = pattern.ReplaceAllString(value, "[redacted]")
	}
	value = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			return ' '
		}
		return r
	}, value)
	value = strings.Join(strings.Fields(value), " ")
	chars := []rune(value)
	if len(chars) > limit {
		value = string(chars[:limit-1]) + "…"
	}
	return value
}

func safeHostActivityContext(input hostActivityContext) hostActivityContext {
	// Owners currently know terminal/repository/host scope, not GUI workspace IDs.
	output := hostActivityContext{PaneIndexAtCreation: input.PaneIndexAtCreation}
	for _, pair := range []struct {
		in  *string
		out **string
	}{
		{input.PaneID, &output.PaneID}, {input.PaneKind, &output.PaneKind}, {input.PaneTitle, &output.PaneTitle},
		{input.CWD, &output.CWD}, {input.RepoPath, &output.RepoPath}, {input.HostAlias, &output.HostAlias},
		{input.RemoteContext, &output.RemoteContext}, {input.ScopeType, &output.ScopeType}, {input.ScopeID, &output.ScopeID},
	} {
		if pair.in != nil {
			limit := 256
			if pair.in == input.CWD || pair.in == input.RepoPath {
				limit = 4096
			}
			value := boundedActivityDisplayText(*pair.in, limit)
			if value != "" {
				*pair.out = &value
			}
		}
	}
	return output
}

func activityText(value string) *string {
	if value == "" {
		return nil
	}
	return &value
}

func gitActivityOperation(request gitrepository.Request) string {
	switch request.Method {
	case "git.replace":
		return "replace_file"
	case "git.conflictStage":
		return "resolve_conflict"
	case "github.http":
		return "github_mutation"
	}
	args := request.Arguments
	if len(args) > 0 && args[0] == "--literal-pathspecs" {
		args = args[1:]
	}
	if len(args) > 0 {
		switch args[0] {
		case "apply", "fetch", "pull", "push", "commit", "add", "reset", "restore", "checkout", "switch", "branch", "merge", "rebase", "cherry-pick", "revert", "stash", "tag", "remote", "clean", "rm", "mv", "init", "clone":
			return args[0]
		}
	}
	return "mutation"
}

func hostActivitySummary(event hostActivityEvent) string {
	operation, _ := event.Metadata["operation"].(string)
	label := "Server operation"
	switch {
	case event.EventType == terminalNotificationEvent:
		if event.Summary == "" {
			return "Terminal notification"
		}
		return event.Summary
	case event.EventType == "git.operation":
		labels := map[string]string{"apply": "Apply patch", "fetch": "Git fetch", "pull": "Git pull", "push": "Git push", "commit": "Git commit", "add": "Stage files", "reset": "Git reset", "restore": "Restore files", "checkout": "Git checkout", "switch": "Switch branch", "branch": "Update branch", "merge": "Git merge", "rebase": "Git rebase", "cherry-pick": "Git cherry-pick", "revert": "Git revert", "stash": "Update stash", "tag": "Update tag", "remote": "Update Git remote", "clean": "Clean files", "rm": "Remove files", "mv": "Move files", "init": "Initialize repository", "clone": "Clone repository", "replace_file": "Replace file", "resolve_conflict": "Resolve conflict", "github_mutation": "GitHub request"}
		label = labels[operation]
		if label == "" {
			label = "Git change"
		}
	case strings.HasPrefix(event.EventType, "terminal."):
		switch strings.TrimPrefix(event.EventType, "terminal.") {
		case "created":
			label = "Terminal opened"
		case "exited":
			label = "Terminal exited"
		case "lost":
			label = "Terminal lost after server restart"
		case "failed":
			label = "Open terminal"
		}
	case strings.HasPrefix(event.EventType, "ssh.connection."):
		label = map[string]string{"accepted": "Connect SSH", "connected": "SSH connected", "disconnected": "SSH disconnected", "failed": "Connect SSH", "lost": "SSH connection lost"}[strings.TrimPrefix(event.EventType, "ssh.connection.")]
	case event.EventType == "remote_server.reconnect_gave_up":
		label = "Remote server turned off"
	case strings.HasPrefix(event.EventType, "ssh.helper."):
		label = "Remote helper"
		if strings.HasSuffix(event.EventType, ".ready") {
			label = "Remote helper ready"
		}
		if strings.HasSuffix(event.EventType, ".ended") {
			label = "Remote helper ended"
		}
	case event.EventType == "ssh.transfer":
		label = "Upload file"
		if operation == "copy" {
			label = "Copy file"
		}
	case strings.HasPrefix(event.EventType, "snippet."):
		label = map[string]string{"create": "Create snippet", "update": "Update snippet", "delete": "Delete snippet"}[strings.TrimPrefix(event.EventType, "snippet.")]
	case strings.HasPrefix(event.EventType, "ssh.profile."):
		label = map[string]string{"create": "Create SSH profile", "update": "Update SSH profile", "favorite": "Set SSH profile favorite", "duplicate": "Duplicate SSH profile", "delete": "Delete SSH profile", "recover": "Recover SSH profile", "deleteInvalid": "Delete invalid SSH profile", "import": "Import SSH profiles"}[operation]
	}
	if label == "" {
		label = "Server operation"
	}
	detail := ""
	if name, ok := event.Metadata["display_name"].(string); ok {
		detail = name
	}
	if detail == "" {
		for _, value := range []*string{event.Context.RepoPath, event.Context.HostAlias, event.Context.CWD, event.Context.PaneTitle} {
			if value != nil && *value != "" {
				detail = *value
				if value == event.Context.RepoPath || value == event.Context.CWD {
					detail = filepath.Base(detail)
				}
				break
			}
		}
	}
	if detail != "" {
		detail = boundedActivityDisplayText(detail, 100)
		label += ": " + detail
	}
	switch event.Status {
	case "started":
		label += " · in progress"
	case "failed":
		if event.DiagnosticCode == "snippet_missing" || event.DiagnosticCode == "profile_missing" {
			label += " · no longer exists"
		} else if event.DiagnosticCode == "reconnect_gave_up" {
			label += " · reconnects failed for 10 minutes"
		} else {
			label += " · failed"
		}
	case "blocked":
		if event.DiagnosticCode == "cancelled" {
			label += " · cancelled"
		} else if event.DiagnosticCode == "owner_interrupted" {
			label += " · interrupted; outcome unknown"
		} else if event.DiagnosticCode == "profile_conflict" {
			label += " · profile changed; retry required"
		} else if event.DiagnosticCode == "local_authentication_required" {
			label += " · local authentication required"
		} else if event.DiagnosticCode != "server_restarted" && event.EventType != "ssh.connection.lost" {
			label += " · outcome unconfirmed"
		}
	case "succeeded":
		if event.EventType == "git.operation" || event.EventType == "ssh.transfer" || strings.HasPrefix(event.EventType, "snippet.") || strings.HasPrefix(event.EventType, "ssh.profile.") {
			label += " · completed"
		}
	}
	if code, ok := event.Metadata["exit_code"]; ok && event.EventType == "terminal.exited" {
		label += fmt.Sprintf(" · exit %v", code)
	}
	return label
}

func (h *hostServices) recordSSHProfileMutation(method string, payload json.RawMessage, result any, code string, previousName string) {
	operation := strings.TrimPrefix(method, "ssh.profiles.")
	var request struct {
		ID    string            `json:"id"`
		Draft *sshprofile.Draft `json:"draft"`
	}
	// This read only extracts the identity and human label. Credentials, options,
	// command strings and authentication material never enter the event.
	_ = json.Unmarshal(payload, &request)
	mutation, _ := result.(sshprofile.MutationResult)
	status := "succeeded"
	if code != "" {
		status = "failed"
	} else if mutation.Outcome != "succeeded" {
		status = "blocked"
	}
	if mutation.Outcome == "missing" {
		status = "failed"
		code = "profile_missing"
	}
	label := previousName
	if request.Draft != nil {
		label = request.Draft.DisplayName
	}
	if mutation.Profile != nil {
		label = mutation.Profile.DisplayName
		request.ID = mutation.Profile.ID
	}
	if !hostapi.ValidUUID(request.ID) {
		request.ID = ""
	}
	id := ownerEventID("ssh_profile", h.identity.Epoch, time.Now().UTC().Format(time.RFC3339Nano))
	event := ownerEvent(id, id, "ssh", "ssh.profile."+operation, status, map[string]any{"operation": operation, "display_name": label})
	event.Context = hostActivityContext{HostAlias: activityText(label), ScopeType: activityText("host"), ScopeID: activityText(request.ID)}
	event.DiagnosticCode = code
	if status == "blocked" {
		switch mutation.Outcome {
		case "stale":
			event.DiagnosticCode = "profile_conflict"
		case "local_authentication_required":
			event.DiagnosticCode = "local_authentication_required"
		default:
			event.Status, event.Severity, event.DiagnosticCode = "failed", "warning", "profile_unavailable"
		}
	}
	h.recordOwnerEvent(event)
}
