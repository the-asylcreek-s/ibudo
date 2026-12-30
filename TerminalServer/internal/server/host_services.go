package server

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

	"ibudo-remote/portscan"
	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/exchange"
	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/github"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/remoteservers"
	"ibudo-terminal-server/internal/storage"
	"ibudo-terminal-server/internal/trace"
)

const changesWaitTimeout = 25 * time.Second

type hostServices struct {
	terminalPolicyPath string
	deviceKind         string
	owner              *server
	uploads            hostUploads
	identity           hostapi.Identity
	git                *git.Service
	github             *github.Service
	storage            *storage.Store
	storageRetry       sync.Mutex
	sshExchanges       *sshExchanges
	snippets           *exchange.Exchanges
	sessions           *exchange.Exchanges
	sessionMu          sync.Mutex
	composerTabs       map[string]*composerTab // Guarded by sessionMu.
	sessionCounter     uint64
	sessionLog         sessionBatchLog
	sessionReceipts    sessionReceipts // Guarded by sessionMu.
	sessionCache       *sessionCache   // Guarded by sessionMu.
	sessionResets      uint64
	activity           *activity.Log
	trace              *trace.Trace
	mu                 sync.Mutex
	revision           uint64
	domainRevisions    map[hostapi.Domain]uint64
	changed            chan struct{}
	toolsRevision      uint64
	toolsRevisions     map[string]uint64 // toolsRevision at each terminal's last change.
	toolsChanged       chan struct{}

	sshRowWake                chan struct{} // cap 1: a pending pass of the SSH row writer
	sshRowStartupSweepDone    bool          // guarded by sessionMu
	sshLedgerReconcilePending bool          // guarded by sessionMu after startup
	remoteServers             *remoteservers.Registry
	network                   *network.Server
	newSessionID              func() (string, error)
	waitTimeout               time.Duration // changes.wait limit; zero means changesWaitTimeout. Tests set it.
	homeForTesting            string        // replaces the user's home directory when set. Tests set it.
	localHostNameForTesting   string        // replaces macOS's local host name when set. Tests set it.
}

func (h *hostServices) userHomeDir() (string, error) {
	if h != nil && h.homeForTesting != "" {
		return h.homeForTesting, nil
	}
	if h != nil && h.owner != nil {
		return h.owner.userHomeDir()
	}
	return os.UserHomeDir()
}

func (h *hostServices) mintSessionID() (string, error) {
	if h != nil && h.newSessionID != nil {
		return h.newSessionID()
	}
	return hostapi.NewUUID()
}

func (h *hostServices) mintSessionIDs(count int) ([]string, error) {
	ids := make([]string, count)
	for i := range ids {
		id, err := h.mintSessionID()
		if err != nil {
			return nil, sessionRefusal("internal_error")
		}
		ids[i] = id
	}
	return ids, nil
}

func newHostServices(dir, epoch string, macStorage ...bool) (*hostServices, error) {
	id, err := hostapi.LoadIdentity(dir)
	if err != nil {
		return nil, err
	}
	h := &hostServices{identity: hostapi.Identity{ServerID: id, Epoch: epoch}, changed: make(chan struct{}), sshRowWake: make(chan struct{}, 1), git: git.New(), sshExchanges: newSSHExchanges(), snippets: exchange.New(), sessions: exchange.New(), storage: storage.New(dir, len(macStorage) > 0 && macStorage[0])}
	h.deviceKind = hostDeviceKind()
	h.terminalPolicyPath = filepath.Join(dir, "terminal-policy.json")
	h.activity = activity.New(h.storage, h.identity)
	h.activity.Committed = func() { h.invalidate(hostapi.DomainActivity) }
	h.trace = trace.New(dir, h.identity)
	h.git.RecordOwnerEvent = h.recordOwnerEvent
	h.github = github.NewService(h.storage, h.git, h.trace, func() { h.invalidate(hostapi.DomainGitHub) })
	if h.storage.StartupFailure() == nil {
		if err := h.activity.StorageReady(context.Background()); err != nil {
			h.storage.SetStartupError(storage.ErrUnavailable)
		}
	}
	h.github.RecoverAtStartup()
	return h, nil
}

func (h *hostServices) currentRevision() uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.revision
}

// invalidate advances the host cursor and records the domain's latest change.
// Waiters use these cursors to decide when to refresh authoritative reads.
func (h *hostServices) invalidate(domain hostapi.Domain) uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.invalidateLocked(domain)
}

// invalidateLocked requires h.mu to be held.
func (h *hostServices) invalidateLocked(domain hostapi.Domain) uint64 {
	if h.domainRevisions == nil {
		h.domainRevisions = make(map[hostapi.Domain]uint64)
	}
	h.revision++
	h.domainRevisions[domain] = h.revision
	close(h.changed)
	h.changed = make(chan struct{})
	return h.revision
}

// notifyToolsChanged wakes changes.wait calls that watch the tools domain.
func (h *hostServices) notifyToolsChanged(terminalID string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.toolsRevisions == nil {
		h.toolsRevisions = make(map[string]uint64)
	}
	h.toolsRevision++
	h.toolsRevisions[terminalID] = h.toolsRevision
	if h.toolsChanged != nil {
		close(h.toolsChanged)
	}
	h.toolsChanged = make(chan struct{})
}

func (h *hostServices) currentToolsRevision() uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.toolsRevision
}

// toolsWaitState is the tools counterpart of changeWaitState. The caller read toolsAfter from
// tools.read, so a change between that read and this wait is never missed. A non-empty
// terminalID narrows relevance to that terminal's changes; the channel stays shared, so other
// terminals' changes wake the loop, which finds them irrelevant and waits again.
func (h *hostServices) toolsWaitState(toolsAfter uint64, terminalID string) (changed <-chan struct{}, relevant bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.toolsChanged == nil {
		h.toolsChanged = make(chan struct{})
	}
	if terminalID != "" {
		return h.toolsChanged, h.toolsRevisions[terminalID] > toolsAfter
	}
	return h.toolsChanged, h.toolsRevision > toolsAfter
}

const maxToolsTerminals = 256

type toolsTerminalCursor struct {
	TerminalID string  `json:"terminalID"`
	After      *uint64 `json:"after"`
}

// toolsTerminalsWaitState is toolsWaitState for a set of terminals. It returns the requested IDs
// whose tools changed after their cursor, never nil.
func (h *hostServices) toolsTerminalsWaitState(cursors []toolsTerminalCursor) (changed <-chan struct{}, terminalIDs []string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.toolsChanged == nil {
		h.toolsChanged = make(chan struct{})
	}
	terminalIDs = []string{}
	for _, cursor := range cursors {
		if h.toolsRevisions[cursor.TerminalID] > *cursor.After {
			terminalIDs = append(terminalIDs, cursor.TerminalID)
		}
	}
	return h.toolsChanged, terminalIDs
}

// toolsReplyRevision is the toolsRevision a changes.wait reply carries. A terminal-scoped wait
// echoes toolsAfter until that terminal changes, so another terminal's change never looks like a wake.
func (h *hostServices) toolsReplyRevision(toolsAfter uint64, terminalID string) uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	if terminalID != "" && h.toolsRevisions[terminalID] <= toolsAfter {
		return toolsAfter
	}
	return h.toolsRevision
}

func (h *hostServices) changeWaitState(after uint64, domains []hostapi.Domain) (revision uint64, changed <-chan struct{}, relevant bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	revision, changed = h.revision, h.changed
	if len(domains) == 0 {
		return revision, changed, revision > after
	}
	if h.domainRevisions[hostapi.DomainStorage] > after {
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
func (h *hostServices) envelopeFailure(req hostapi.Request) (code, message, phase string) {
	if req.Version != hostapi.Version {
		return "incompatible", "Unsupported host service protocol.", ""
	}
	if req.ID == "" || len(req.ID) > 128 || len(req.Payload) > hostapi.PayloadLimit {
		return "invalid_request", "Invalid host service request.", ""
	}
	if req.Identity == nil && req.Method != "server.info" || req.Identity != nil && *req.Identity != h.identity {
		return "stale_identity", "The owning server or its process has changed. Refresh before retrying.", "before_execution"
	}
	return "", "", ""
}

func (h *hostServices) execute(ctx context.Context, req hostapi.Request) hostapi.Response {
	started := time.Now()
	response := hostapi.Response{Version: hostapi.Version, ID: req.ID}
	fail := func(code, message string) hostapi.Response {
		if h != nil {
			h.trace.ServiceFailure(req, code, time.Since(started))
		}
		switch code {
		case string(storage.ErrBusy):
			message = "Another process is using workspace storage. Retry when it is available."
		case string(storage.ErrSchemaTooOld):
			message = "Open the previous version of ibùdó once to upgrade this database."
		case string(storage.ErrSchemaTooNew):
			message = "This database is from a newer version of ibùdó. Update ibùdó to open it."
		}
		response.Error = &hostapi.Error{Code: code, Message: message}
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
		home, _ := h.userHomeDir()
		info := hostapi.Info{DeviceKind: h.deviceKind, Hostname: hostname, Home: home, OS: runtime.GOOS, Methods: []string{"server.info", "terminal.policy.set", "changes.wait", "storage.status", "session.exchange.begin", "session.exchange.append", "session.exchange.submit", "session.exchange.status", "session.exchange.page", "session.exchange.release", "activity.history", "activity.get", "activity.health", "activity.acknowledge_terminal_notifications", "terminal.acknowledge_program_status", "activity.append", "activity.reclassify", "snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release", "snippets.list", "snippets.read", "snippets.create", "snippets.update", "snippets.delete", "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit", "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release", "ssh.connections.list", "ssh.connections.read", "ssh.connections.operation", "ssh.retry_remote_helper", "ssh.close", "ssh.tools.read", "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel", "ssh.upload.release", "ssh.files.index.open", "ssh.files.index.page", "ssh.files.index.refresh", "ssh.files.index.changes", "ssh.files.watch", "ssh.ports.scan", "ssh.git.capabilities", "ssh.git.command.start", "ssh.git.command.status", "ssh.git.command.input", "ssh.git.command.page", "ssh.git.command.cancel", "ssh.git.command.ack", "ssh.git.lease.acquire", "ssh.git.lease.renew", "ssh.git.lease.release", "ssh.git.watch", "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.create", "ssh.profiles.update", "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken", "ssh.profiles.recover", "ssh.profiles.deleteInvalid", "ssh.import.preview", "ssh.import.commit", "files.list", "files.stat", "files.resolve", "files.read", "files.page", "files.watch", "files.index.open", "files.index.changes", "files.mkdir", "ports.scan", "git.command.start", "git.command.status", "git.command.input", "git.command.page", "git.command.cancel", "git.command.ack", "git.lease.acquire", "git.lease.renew", "git.lease.release", "git.watch", "session.subscribe", "session.command"}, ServerOwnedStorage: true, DirectOwnerGUI: directOwnerGUI(ctx), HostDefaults: true, SessionCleanup: h.owner != nil}
		info.InputAcknowledgements = h.owner != nil
		info.Methods = append(info.Methods, "composer.list", "composer.add", "composer.remove", "composer.update")
		info.Methods = append(info.Methods, sshCredentialOwnerMethods...)
		if github.ReaderFor(h.git) != nil {
			info.Methods = append(info.Methods, github.ReadMethods...)
		}
		if h.githubMutator() != nil {
			info.Methods = append(info.Methods, github.MutationMethods...)
		}
		if h.owner != nil {
			info.Methods = append(info.Methods, hostUploadMethods...)
			info.Methods = append(info.Methods, "files.paste.begin", "files.paste.finish", "relay.open")
			info.Methods = append(info.Methods, "tools.read", "tools.action")
			info.ChangeDomains = []string{string(hostapi.DomainTools)}
		}
		if h.remoteServers != nil {
			info.Methods = append(info.Methods, "servers.list", "servers.add", "servers.retry", "servers.remove", "servers.setColor", "servers.rename", "servers.setEnabled", "servers.kick", "servers.setProfile", "servers.removeProfile")
		}
		if h.network != nil {
			info.Methods = append(info.Methods, "network.read", "network.setEnabled", "network.removeDevice", "network.startPairing", "network.cancelPairing", "network.provision")
			if status, err := h.network.Status(); err == nil && status.Listening {
				// The name still leads here after the IPs change. network.read leaves it out, as
				// its list is shown to people.
				if name, err := h.localHostName(ctx); err == nil {
					status.Addresses = append(status.Addresses, hostapi.NetworkAddress{Address: name + ".local", Kind: "lan"})
				}
				info.Network = &hostapi.NetworkInfo{Port: status.Port, Key: status.Key, Addresses: status.Addresses}
			}
		}
		info.ChangeDomains = append(info.ChangeDomains, string(hostapi.DomainTerminalPolicy))
		policy, _ := loadTerminalPolicy(h.terminalPolicyPath)
		info.WhenLastPaneExits = policy.lastPaneExit()
		info.Programs = append([]hostapi.Program{}, policy.Programs...)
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
		h.invalidate(hostapi.DomainTerminalPolicy)
		result = struct{}{}
	case "servers.list", "servers.add", "servers.retry", "servers.remove", "servers.setColor", "servers.rename", "servers.setEnabled", "servers.kick", "servers.setProfile", "servers.removeProfile":
		var failure remoteservers.Failure
		result, failure = h.executeRemoteServers(ctx, req.Method, req.Payload)
		if failure.Code != "" {
			response = fail(failure.Code, "Remote servers: "+failure.Code)
			response.Error.Phase = failure.Phase
			return response
		}
		if req.Method != "servers.list" {
			response.Revision = h.currentRevision()
		}
	case "network.read", "network.setEnabled", "network.removeDevice", "network.startPairing", "network.cancelPairing", "network.provision":
		var code string
		result, code = h.executeNetwork(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "Network access: "+code)
		}
		if req.Method != "network.read" {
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
		result, code = h.git.Execute(ctx, req.Method, req.Payload, !directOwnerGUI(ctx))
		if code != "" {
			return fail(code, "Git service: "+code)
		}
	case "github.mutation.begin", "github.mutation.progress", "github.mutation.complete", "github.mutation.listUnfinished", "github.mutation.recover":
		var code string
		result, code = h.githubExecute(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "GitHub mutation: "+code)
		}
	case "tools.read", "tools.action":
		var code, detail string
		result, code, detail = h.executeTools(req.Method, req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("Host tools: ", code, detail))
		}
	case "ssh.tools.read":
		var code, detail string
		result, code, detail = h.executeSSHToolsDetailed(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("SSH tools: ", code, detail))
		}
	case "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel", "ssh.upload.release":
		var code string
		result, code = h.executeSSHUpload(req.Method, req.Payload)
		if code != "" {
			return fail(code, "SSH upload: "+code)
		}
	case "ssh.files.index.open", "ssh.files.index.page", "ssh.files.index.refresh", "ssh.files.index.changes":
		var code string
		result, code = h.executeSSHFilesIndex(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "SSH files index: "+code)
		}
	case "ssh.files.watch":
		var code string
		result, code = h.executeSSHFilesWatch(ctx, req.Payload)
		if code != "" {
			return fail(code, "SSH files watch: "+code)
		}
	case "ssh.ports.scan":
		var code string
		result, code = h.executeSSHPortsScan(ctx, req.Payload)
		if code != "" {
			return fail(code, "SSH port scan: "+code)
		}
	case "ssh.git.capabilities", "ssh.git.command.start", "ssh.git.command.status", "ssh.git.command.input", "ssh.git.command.page", "ssh.git.command.cancel", "ssh.git.command.ack", "ssh.git.lease.acquire", "ssh.git.lease.renew", "ssh.git.lease.release", "ssh.git.watch":
		var code string
		result, code = h.executeSSHGit(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "SSH Git: "+code)
		}
	case "ssh.connections.list", "ssh.connections.read", "ssh.connections.operation", "ssh.retry_remote_helper":
		var code, detail string
		result, code, detail = h.executeSSHConnectionsDetailed(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("SSH connection: ", code, detail))
		}
	case "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.create", "ssh.profiles.update", "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete", "ssh.profiles.recovery", "ssh.profiles.invalidDeletionToken", "ssh.profiles.recover", "ssh.profiles.deleteInvalid":
		var code, detail string
		result, code, detail = h.executeSSHProfilesDetailed(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("SSH profiles service: ", code, detail))
		}
		// Reads retain the entry cursor. A commit after their SQLite snapshot
		// must still wake changes.wait, even if it races response encoding.
		// Reads over the result cap below fail too_large; clients then read through ssh.exchange.*.
		if sshProfileMethodMutates(req.Method) {
			response.Revision = h.currentRevision()
		}
	case "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit", "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release":
		var code, detail string
		result, code, detail = h.executeSSHExchange(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("SSH exchange: ", code, detail))
		}
	case "snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release":
		var code, detail string
		result, code, detail = h.executeSnippetExchange(req.Method, req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("Snippets service: ", code, detail))
		}
	case "snippets.list", "snippets.read", "snippets.create", "snippets.update", "snippets.delete":
		var code, detail string
		var revision uint64
		result, revision, code, detail = h.executeSnippet(ctx, strings.TrimPrefix(req.Method, "snippets."), req.Payload)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("Snippets service: ", code, detail))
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
		result, code, detail = h.sessions.Execute(strings.TrimPrefix(req.Method, "session.exchange."), req.Payload, directOwnerGUI(ctx),
			[]string{"read", "reset", "acknowledgeReset"}, h.writeSessionOperation)
		if code != "" {
			return fail(code, hostapi.InvalidRequestMessage("Session exchange: ", code, detail))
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
		if code := h.activity.ExecuteOwnerWrite(ctx, req.Method, req.Payload); code != "" {
			return fail(code, "Activity service: "+code)
		}
		response.Revision = h.invalidate(hostapi.DomainActivity)
		result = struct{}{}
	case "activity.acknowledge_terminal_notifications":
		changed, code := h.activity.AcknowledgeTerminalNotifications(ctx, req.Payload)
		if code != "" {
			return fail(code, "Terminal notification acknowledgement: "+code)
		}
		if changed {
			response.Revision = h.invalidate(hostapi.DomainActivity)
		}
		result = struct{}{}
	case "terminal.acknowledge_program_status":
		changed, code := h.acknowledgeProgramStatus(req.Payload)
		if code != "" {
			return fail(code, "Program status acknowledgement: "+code)
		}
		if changed {
			response.Revision = h.invalidate(hostapi.DomainSession)
		}
		result = struct{}{}
	case "activity.history", "activity.get", "activity.health":
		var code string
		result, code = h.activity.Execute(ctx, req.Method, req.Payload)
		if code != "" {
			return fail(code, "Activity service: "+code)
		}
		if req.Method == "activity.health" {
			result = struct {
				activity.Health
				TraceFailures uint64 `json:"traceFailures"`
			}{h.activity.Health(), h.trace.FailureCount()}
		}
	case "ports.scan":
		scanned, err := portscan.Scan(ctx)
		if err != nil {
			code := portscan.Code(err)
			return fail(code, "Port scan: "+code)
		}
		result = scanned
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
	case "files.list", "files.stat", "files.resolve", "files.read", "files.page", "files.watch", "files.index.open", "files.index.changes", "files.mkdir":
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
			After   *uint64          `json:"after"`
			Domains []hostapi.Domain `json:"domains"`
			// ToolsAfter is the toolsRevision of the client's last tools.read. It only matters
			// when Domains includes tools, which wakes the wait without moving the host revision.
			ToolsAfter *uint64 `json:"toolsAfter"`
			// ToolsTerminalID scopes the tools wake to one terminal. Empty or absent waits on any.
			ToolsTerminalID *string `json:"toolsTerminalID"`
			// ToolsTerminals waits on several terminals, each from its own cursor, and replaces
			// toolsAfter and toolsTerminalID. The reply lists the terminals that changed.
			ToolsTerminals []toolsTerminalCursor `json:"toolsTerminals"`
		}
		if json.Unmarshal(req.Payload, &payload) != nil || payload.After == nil {
			return fail("invalid_request", "A revision cursor is required.")
		}
		after := *payload.After
		toolsDomain := slices.Contains(payload.Domains, hostapi.DomainTools)
		watchTools := payload.ToolsAfter != nil && toolsDomain
		toolsTerminalID := ""
		if watchTools && payload.ToolsTerminalID != nil {
			toolsTerminalID = *payload.ToolsTerminalID
			if !hostapi.ValidTerminalID(toolsTerminalID) {
				return fail("invalid_request", "A valid tools terminal ID is required.")
			}
		}
		toolsTerminals := payload.ToolsTerminals
		if toolsTerminals != nil {
			valid := toolsDomain && len(toolsTerminals) > 0 && len(toolsTerminals) <= maxToolsTerminals && payload.ToolsAfter == nil && payload.ToolsTerminalID == nil
			for _, cursor := range toolsTerminals {
				valid = valid && cursor.After != nil && hostapi.ValidTerminalID(cursor.TerminalID)
			}
			if !valid {
				return fail("invalid_request", "Invalid tools terminals.")
			}
		}
		toolsTerminalIDs := []string{}
		state := func() (uint64, <-chan struct{}, <-chan struct{}, bool) {
			revision, changed, relevant := h.changeWaitState(after, payload.Domains)
			var toolsChanged <-chan struct{}
			if watchTools {
				var toolsRelevant bool
				toolsChanged, toolsRelevant = h.toolsWaitState(*payload.ToolsAfter, toolsTerminalID)
				relevant = relevant || toolsRelevant
			}
			if toolsTerminals != nil {
				toolsChanged, toolsTerminalIDs = h.toolsTerminalsWaitState(toolsTerminals)
				relevant = relevant || len(toolsTerminalIDs) > 0
			}
			return revision, changed, toolsChanged, relevant
		}
		revision, changed, toolsChanged, relevant := state()
		if after > revision {
			return fail("stale_cursor", "Refresh after an invalid revision cursor.")
		}
		if !relevant {
			timeout := h.waitTimeout
			if timeout == 0 {
				timeout = changesWaitTimeout
			}
			timer := time.NewTimer(timeout)
			defer timer.Stop()
		wait:
			for !relevant {
				select {
				case <-ctx.Done():
					return fail("cancelled", "The read was cancelled.")
				case <-timer.C:
					// A change may have been ready alongside the timer.
					revision, _, _, relevant = state()
					break wait
				case <-changed:
					revision, changed, toolsChanged, relevant = state()
				case <-toolsChanged:
					revision, changed, toolsChanged, relevant = state()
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
		if toolsTerminals != nil {
			result = struct {
				ToolsTerminalIDs []string `json:"toolsTerminalIDs"`
			}{toolsTerminalIDs}
		} else if payload.ToolsAfter != nil {
			// A timeout and a tools wake both leave the host revision alone; the tools revision
			// tells the client which one it got.
			result = struct {
				ToolsRevision uint64 `json:"toolsRevision"`
			}{h.toolsReplyRevision(*payload.ToolsAfter, toolsTerminalID)}
		}
	default:
		reader := github.ReaderFor(h.git)
		if reader == nil || !slices.Contains(github.ReadMethods, req.Method) {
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
	if err != nil || len(encoded) > hostapi.PayloadLimit {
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

// githubMutator and githubExecute allow fixtures built without a GitHub service.
func (h *hostServices) githubMutator() github.Mutator {
	if h.github == nil {
		return nil
	}
	return h.github.Mutator()
}

func (h *hostServices) githubExecute(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	if h.github == nil {
		return nil, "unavailable"
	}
	return h.github.Execute(ctx, method, payload)
}
