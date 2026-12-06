package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const hostProtocolVersion = 1
const hostPayloadLimit = 2 * 1024 * 1024

var changesWaitTimeout = 25 * time.Second

type hostChangeDomain string

const (
	hostDomainSession        hostChangeDomain = "session"
	hostDomainComposer       hostChangeDomain = "composer"
	hostDomainSnippets       hostChangeDomain = "snippets"
	hostDomainSSHProfiles    hostChangeDomain = "sshProfiles"
	hostDomainSSHConnections hostChangeDomain = "sshConnections"
	hostDomainServers        hostChangeDomain = "servers"
	hostDomainActivity       hostChangeDomain = "activity"
	hostDomainGitHub         hostChangeDomain = "github"
	hostDomainStorage        hostChangeDomain = "storage"
)

type hostRequest struct {
	Version  int             `json:"version"`
	ID       string          `json:"id"`
	Identity *hostIdentity   `json:"identity,omitempty"`
	Method   string          `json:"method"`
	Payload  json.RawMessage `json:"payload"`
}

type hostServiceError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Phase   string `json:"phase,omitempty"`
}

type hostResponse struct {
	Version  int               `json:"version"`
	ID       string            `json:"id"`
	Identity hostIdentity      `json:"identity"`
	Revision uint64            `json:"revision"`
	Result   json.RawMessage   `json:"result,omitempty"`
	Error    *hostServiceError `json:"error,omitempty"`
}

type hostInfo struct {
	DeviceKind         string            `json:"deviceKind,omitempty"`
	Hostname           string            `json:"hostname"`
	Home               string            `json:"home"`
	OS                 string            `json:"os"`
	Methods            []string          `json:"methods"`
	Tools              map[string]string `json:"tools,omitempty"`
	ServerOwnedStorage bool              `json:"serverOwnedStorage"`
	DirectOwnerGUI     bool              `json:"directOwnerGUI"`
	HostDefaults       bool              `json:"hostDefaults"`
	SessionCleanup     bool              `json:"sessionLayoutCleanup,omitempty"`
	LargeFileChunks    bool              `json:"largeFileChunks"`
	WhenLastPaneExits  string            `json:"whenLastPaneExits"`

	InputAcknowledgements bool `json:"inputAcknowledgements"`
}

type hostServices struct {
	terminalPolicyPath string
	deviceKind         string
	owner              *server
	uploads            hostUploads
	identity           hostIdentity
	git                *hostGit
	githubRunners      sync.Map
	storage            *hostStorage
	storageRetry       sync.Mutex
	sshExchanges       *sshExchanges
	snippets           *hostExchanges
	sessions           *hostExchanges
	sessionMu          sync.Mutex
	composerTabs       map[string]*composerTab // Guarded by sessionMu.
	sessionCounter     uint64
	sessionLog         sessionBatchLog
	sessionReceipts    sessionReceipts // Guarded by sessionMu.
	sessionResets      uint64
	activity           *hostActivity
	trace              *hostTrace
	mu                 sync.Mutex
	revision           uint64
	domainRevisions    map[hostChangeDomain]uint64
	changed            chan struct{}

	sshRowWake                chan struct{} // cap 1: a pending pass of the SSH row writer
	sshRowStartupSweepDone    bool          // guarded by sessionMu
	sshLedgerReconcilePending bool          // guarded by sessionMu after startup
	remoteServers             *remoteServers
}

func newHostServices(dir, epoch string, macStorage ...bool) (*hostServices, error) {
	id, err := loadHostIdentity(dir)
	if err != nil {
		return nil, err
	}
	h := &hostServices{identity: hostIdentity{id, epoch}, changed: make(chan struct{}), sshRowWake: make(chan struct{}, 1), git: newHostGit(), sshExchanges: newSSHExchanges(), snippets: newHostExchanges(), sessions: newHostExchanges(), storage: newHostStorage(dir, len(macStorage) > 0 && macStorage[0])}
	h.deviceKind = hostDeviceKind()
	h.terminalPolicyPath = filepath.Join(dir, "terminal-policy.json")
	h.activity = newHostActivity(h.storage, h.identity)
	h.activity.notificationCommitted = func() { h.invalidate(hostDomainActivity) }
	h.trace = newHostTrace(dir, h.identity)
	h.git.recordOwnerEvent = h.recordOwnerEvent
	if h.storage.startupError == nil {
		if err := h.activity.storageReady(context.Background()); err != nil {
			h.storage.startupError = errStorageUnavailable
		}
	}
	h.recoverGitHubMutationsAtStartup()
	return h, nil
}

func (h *hostServices) currentRevision() uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.revision
}

// invalidate advances the host cursor and records the domain's latest change.
// Waiters use these cursors to decide when to refresh authoritative reads.
func (h *hostServices) invalidate(domain hostChangeDomain) uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.invalidateLocked(domain)
}

// invalidateLocked requires h.mu to be held.
func (h *hostServices) invalidateLocked(domain hostChangeDomain) uint64 {
	if h.domainRevisions == nil {
		h.domainRevisions = make(map[hostChangeDomain]uint64)
	}
	h.revision++
	h.domainRevisions[domain] = h.revision
	close(h.changed)
	h.changed = make(chan struct{})
	return h.revision
}

func (h *hostServices) changeWaitState(after uint64, domains []hostChangeDomain) (revision uint64, changed <-chan struct{}, relevant bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	revision, changed = h.revision, h.changed
	if len(domains) == 0 {
		return revision, changed, revision > after
	}
	if h.domainRevisions[hostDomainStorage] > after {
		return revision, changed, true
	}
	for _, domain := range domains {
		if h.domainRevisions[domain] > after {
			return revision, changed, true
		}
	}
	return revision, changed, false
}

// envelopeFailure checks version, id, payload size and identity. The code is
// empty when the envelope is acceptable.
func (h *hostServices) envelopeFailure(req hostRequest) (code, message, phase string) {
	if req.Version != hostProtocolVersion {
		return "incompatible", "Unsupported host service protocol.", ""
	}
	if req.ID == "" || len(req.ID) > 128 || len(req.Payload) > hostPayloadLimit {
		return "invalid_request", "Invalid host service request.", ""
	}
	if req.Identity == nil && req.Method != "server.info" || req.Identity != nil && *req.Identity != h.identity {
		return "stale_identity", "The owning server or its process has changed. Refresh before retrying.", "before_execution"
	}
	return "", "", ""
}

func (h *hostServices) execute(ctx context.Context, req hostRequest) hostResponse {
	started := time.Now()
	response := hostResponse{Version: hostProtocolVersion, ID: req.ID}
	fail := func(code, message string) hostResponse {
		if h != nil {
			h.trace.serviceFailure(req, code, time.Since(started))
		}
		switch code {
		case string(errStorageBusy):
			message = "Another process is using workspace storage. Retry when it is available."
		case string(errStorageSchemaTooOld):
			message = "Open the previous version of Ibudo once to upgrade this database."
		case string(errStorageSchemaTooNew):
			message = "This database is from a newer version of Ibudo. Update Ibudo to open it."
		}
		response.Error = &hostServiceError{Code: code, Message: message}
		return response
	}
	if h == nil {
		return fail("unavailable", "Host services are unavailable.")
	}
	response.Identity, response.Revision = h.identity, h.currentRevision()
	if code, message, phase := h.envelopeFailure(req); code != "" {
		response = fail(code, message)
		response.Error.Phase = phase
		return response
	}
	var result any
	switch req.Method {
	case "server.info":
		hostname, _ := os.Hostname()
		home, _ := os.UserHomeDir()
		info := hostInfo{DeviceKind: h.deviceKind, Hostname: hostname, Home: home, OS: runtime.GOOS, Methods: []string{"server.info", "terminal.policy.set", "changes.wait", "storage.status", "session.exchange.begin", "session.exchange.append", "session.exchange.submit", "session.exchange.status", "session.exchange.page", "session.exchange.release", "activity.history", "activity.get", "activity.health", "activity.acknowledge_terminal_notifications", "activity.append", "activity.reclassify", "snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release", "snippets.list", "snippets.read", "snippets.create", "snippets.update", "snippets.delete", "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit", "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release", "ssh.connections.list", "ssh.connections.read", "ssh.connections.operation", "ssh.retry_remote_helper", "ssh.close", "ssh.tools.read", "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel", "ssh.upload.release", "ssh.git.capabilities", "ssh.git.command.start", "ssh.git.command.status", "ssh.git.command.input", "ssh.git.command.page", "ssh.git.command.cancel", "ssh.git.command.ack", "ssh.git.lease.acquire", "ssh.git.lease.renew", "ssh.git.lease.release", "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.create", "ssh.profiles.update", "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken", "ssh.profiles.recover", "ssh.profiles.deleteInvalid", "files.list", "files.stat", "files.resolve", "files.read", "files.search", "files.page", "files.watch", "ports.scan", "git.command.start", "git.command.status", "git.command.input", "git.command.page", "git.command.cancel", "git.command.ack", "git.lease.acquire", "git.lease.renew", "git.lease.release", "git.watch", "session.subscribe", "session.command"}, ServerOwnedStorage: true, DirectOwnerGUI: directOwnerGUI(ctx), HostDefaults: true, SessionCleanup: h.owner != nil}
		info.LargeFileChunks = true
		info.InputAcknowledgements = h.owner != nil
		info.Methods = append(info.Methods, "composer.list", "composer.add", "composer.remove", "composer.update")
		info.Methods = append(info.Methods, sshCredentialOwnerMethods...)
		if h.githubReader() != nil {
			info.Methods = append(info.Methods, hostGitHubReadMethods...)
		}
		if h.githubMutator() != nil {
			info.Methods = append(info.Methods, hostGitHubMutationMethods...)
		}
		if h.owner != nil {
			info.Methods = append(info.Methods, hostUploadMethods...)
			info.Methods = append(info.Methods, "files.paste.begin", "files.paste.finish", "relay.open")
			info.Methods = append(info.Methods, "tools.read", "tools.action")
			info.Tools = discoverHostTools()
		}
		if h.remoteServers != nil {
			info.Methods = append(info.Methods, "servers.list", "servers.add", "servers.retry", "servers.remove", "servers.setColor", "servers.rename", "servers.setEnabled")
		}
		policy, _ := loadTerminalPolicy(h.terminalPolicyPath)
		info.WhenLastPaneExits = policy.WhenLastPaneExits
		if info.WhenLastPaneExits == "" {
			info.WhenLastPaneExits = defaultLastPaneExit
		}
		result = info
	case "terminal.policy.set":
		if !directOwnerGUI(ctx) {
			return fail("local_owner_required", "Terminal policy requires the direct owning GUI.")
		}
		if _, err := decodeTerminalPolicy(req.Payload); err != nil {
			return fail("invalid_request", "Invalid terminal policy.")
		}
		if err := saveTerminalPolicy(h.terminalPolicyPath, req.Payload); err != nil {
			return fail("terminal_policy_unavailable", "Could not save the terminal policy.")
		}
		result = struct{}{}
	case "servers.list", "servers.add", "servers.retry", "servers.remove", "servers.setColor", "servers.rename", "servers.setEnabled":
		var failure remoteServerFailure
		result, failure = h.executeRemoteServers(ctx, req.Method, req.Payload)
		if failure.code != "" {
			response = fail(failure.code, "Remote servers: "+failure.code)
			response.Error.Phase = failure.phase
			return response
		}
		if req.Method != "servers.list" {
			response.Revision = h.currentRevision()
		}
	case "storage.status":
		if !directOwnerGUI(ctx) {
			return fail("local_owner_required", "Storage status requires the direct owning GUI.")
		}
		var code string
		result, code = h.storageStatus(ctx, req.Payload)
		if code != "" {
			return fail(code, "Storage status: "+code)
		}
	case "git.command.start", "git.command.status", "git.command.input", "git.command.page", "git.command.cancel", "git.command.ack", "git.lease.acquire", "git.lease.renew", "git.lease.release", "git.watch":
		var code string
		result, code = h.git.execute(ctx, req.Method, req.Payload, !directOwnerGUI(ctx))
		if code != "" {
			return fail(code, "Git service: "+code)
		}
	case "github.mutation.begin", "github.mutation.progress", "github.mutation.complete", "github.mutation.listUnfinished", "github.mutation.recover":
		var code string
		result, code = h.executeGitHubMutation(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "GitHub mutation: "+code)
		}
	case "tools.read", "tools.action":
		var code, detail string
		result, code, detail = h.executeTools(req.Method, req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("Host tools: ", code, detail))
		}
	case "ssh.tools.read":
		var code, detail string
		result, code, detail = h.executeSSHToolsDetailed(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("SSH tools: ", code, detail))
		}
	case "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel", "ssh.upload.release":
		var code string
		result, code = h.executeSSHUpload(req.Method, req.Payload)
		if code != "" {
			return fail(code, "SSH upload: "+code)
		}
	case "ssh.git.capabilities", "ssh.git.command.start", "ssh.git.command.status", "ssh.git.command.input", "ssh.git.command.page", "ssh.git.command.cancel", "ssh.git.command.ack", "ssh.git.lease.acquire", "ssh.git.lease.renew", "ssh.git.lease.release":
		var code string
		result, code = h.executeSSHGit(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "SSH Git: "+code)
		}
	case "ssh.connections.list", "ssh.connections.read", "ssh.connections.operation", "ssh.retry_remote_helper":
		var code, detail string
		result, code, detail = h.executeSSHConnectionsDetailed(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("SSH connection: ", code, detail))
		}
	case "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.create", "ssh.profiles.update", "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken", "ssh.profiles.recover", "ssh.profiles.deleteInvalid":
		var code, detail string
		result, code, detail = h.executeSSHProfilesDetailed(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("SSH profiles service: ", code, detail))
		}
		// Reads retain the entry cursor. A commit after their SQLite snapshot
		// must still wake changes.wait, even if it races response encoding.
		if sshProfileMethodMutates(req.Method) {
			response.Revision = h.currentRevision()
		}
	case "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit", "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release":
		var code, detail string
		result, code, detail = h.executeSSHExchange(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("SSH exchange: ", code, detail))
		}
	case "snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release":
		var code, detail string
		result, code, detail = h.executeSnippetExchange(req.Method, req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("Snippets service: ", code, detail))
		}
	case "snippets.list", "snippets.read", "snippets.create", "snippets.update", "snippets.delete":
		var code, detail string
		var revision uint64
		result, revision, code, detail = h.executeSnippet(ctx, strings.TrimPrefix(req.Method, "snippets."), req.Payload)
		if code != "" {
			return fail(code, invalidRequestMessage("Snippets service: ", code, detail))
		}
		response.Revision = revision
	case "session.command":
		command := decodeSessionRequest[sessionCommandRequest](bytes.NewReader(req.Payload))
		if command != nil && command.Operation != "session.bootstrap" {
			return fail("unsupported_operation", "Session command: unsupported_operation")
		}
		var code string
		result, response.Revision, code = h.runDecodedSessionCommand(ctx, command)
		if code != "" {
			return fail(code, "Session command: "+code)
		}
	case "session.exchange.begin", "session.exchange.append", "session.exchange.submit", "session.exchange.status", "session.exchange.page", "session.exchange.release":
		var code, detail string
		result, code, detail = h.sessions.execute(strings.TrimPrefix(req.Method, "session.exchange."), req.Payload, directOwnerGUI(ctx),
			[]string{"read", "replace", "reset", "acknowledgeReset"}, h.writeSessionOperation)
		if code != "" {
			return fail(code, invalidRequestMessage("Session exchange: ", code, detail))
		}
	case "ssh.credentials.profile", "ssh.credentials.references", "ssh.credentials.preflight",
		"ssh.credentials.create", "ssh.credentials.update", "ssh.credentials.unlink", "ssh.credentials.delete",
		"ssh.credentials.deleteInvalid", "ssh.credentials.advanceUpdatedAt", "ssh.credentials.pending.record",
		"ssh.credentials.pending.upperBound", "ssh.credentials.pending.page", "ssh.credentials.pending.prepare",
		"ssh.credentials.pending.complete", "ssh.credentials.pending.discard":
		if !directOwnerGUI(ctx) {
			return fail("local_owner_required", "SSH credential metadata requires the direct owning GUI.")
		}
		var code string
		result, code = h.executeSSHCredentials(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "SSH credential metadata: "+code)
		}
		response.Revision = h.currentRevision()
	case "activity.append", "activity.reclassify":
		if !directOwnerGUI(ctx) {
			return fail("local_owner_required", "Activity writes require the direct owning GUI.")
		}
		if code := h.activity.executeOwnerWrite(ctx, req.Method, req.Payload); code != "" {
			return fail(code, "Activity service: "+code)
		}
		response.Revision = h.invalidate(hostDomainActivity)
		result = struct{}{}
	case "activity.acknowledge_terminal_notifications":
		changed, code := h.activity.acknowledgeTerminalNotifications(ctx, req.Payload)
		if code != "" {
			return fail(code, "Terminal notification acknowledgement: "+code)
		}
		if changed {
			response.Revision = h.invalidate(hostDomainActivity)
		}
		result = struct{}{}
	case "activity.history", "activity.get", "activity.health":
		var code string
		result, code = h.activity.execute(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "Activity service: "+code)
		}
		if req.Method == "activity.health" {
			result = struct {
				hostActivityHealth
				TraceFailures uint64 `json:"traceFailures"`
			}{h.activity.health(), h.trace.failureCount()}
		}
	case "ports.scan":
		result = scanHostPorts(ctx)
	case "files.paste.begin", "files.paste.finish":
		if h.owner == nil {
			return fail("unavailable", "Host paste is unavailable.")
		}
		var code string
		result, code = h.executePaste(ctx, strings.TrimPrefix(req.Method, "files.paste."), req.Payload)
		if code != "" {
			return fail(code, "Paste service: "+code)
		}
	case "files.upload.destination", "files.upload.begin", "files.upload.beginHost", "files.upload.append", "files.upload.commit", "files.upload.status", "files.upload.cancel", "files.upload.release":
		if h.owner == nil {
			return fail("unavailable", "Host uploads are unavailable.")
		}
		var code string
		result, code = h.executeUpload(ctx, strings.TrimPrefix(req.Method, "files.upload."), req.Payload)
		if code != "" {
			return fail(code, "Upload service: "+code)
		}
	case "files.list", "files.stat", "files.resolve", "files.read", "files.search", "files.page", "files.watch":
		var code string
		result, code = h.executeFiles(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "Files service: "+code)
		}
	case "composer.list", "composer.add", "composer.remove", "composer.update":
		var code string
		result, response.Revision, code = h.executeComposer(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "Composer service: "+code)
		}
	case "changes.wait":
		var payload struct {
			After   *uint64            `json:"after"`
			Domains []hostChangeDomain `json:"domains"`
		}
		if json.Unmarshal(req.Payload, &payload) != nil || payload.After == nil {
			return fail("invalid_request", "A revision cursor is required.")
		}
		after := *payload.After
		revision, changed, relevant := h.changeWaitState(after, payload.Domains)
		if after > revision {
			return fail("stale_cursor", "Refresh after an invalid revision cursor.")
		}
		if !relevant {
			timer := time.NewTimer(changesWaitTimeout)
			defer timer.Stop()
		wait:
			for !relevant {
				select {
				case <-ctx.Done():
					return fail("cancelled", "The read was cancelled.")
				case <-timer.C:
					// A change may have been ready alongside the timer.
					revision, _, relevant = h.changeWaitState(after, payload.Domains)
					break wait
				case <-changed:
					revision, changed, relevant = h.changeWaitState(after, payload.Domains)
				}
			}
		}
		switch {
		case len(payload.Domains) == 0:
			response.Revision = h.currentRevision()
		case relevant:
			response.Revision = revision
		default:
			response.Revision = after
		}
		result = struct{}{}
	default:
		reader := h.githubReader()
		if reader == nil || !slices.Contains(hostGitHubReadMethods, req.Method) {
			if exchange := hostExchangeRoute(req.Method); exchange != "" {
				return fail("unsupported_method", "Call "+req.Method+" through "+exchange+".")
			}
			return fail("unsupported_method", "This server does not support the requested method.")
		}
		var code string
		result, code = reader.ReadGitHub(ctx, req.Method, req.Payload)
		if code == "authenticationRequired" {
			return fail(code, "GitHub authentication is required on the repository owner.")
		}
		if code != "" {
			return fail(code, "GitHub read failed.")
		}
	}
	if ctx.Err() != nil {
		return fail("cancelled", "The read was cancelled.")
	}
	encoded, err := json.Marshal(result)
	if err != nil || len(encoded) > hostPayloadLimit {
		return fail("too_large", "Host service result exceeds its limit.")
	}
	response.Result = encoded
	return response
}

// Some advertised methods only run as operations staged through an exchange.
// Clients also use their names as capability markers.
func hostExchangeRoute(method string) string {
	if sshExchangeMethod(method) {
		return "ssh.exchange.begin with method " + strconv.Quote(method)
	}
	return ""
}
