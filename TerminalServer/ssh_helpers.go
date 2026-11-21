package main

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"ibudo-remote/sshclient"
)

type sshHelperSnapshot struct {
	Generation   string                 `json:"generation"`
	SessionID    string                 `json:"sessionID"`
	State        string                 `json:"state"`
	Diagnostic   string                 `json:"diagnostic,omitempty"`
	Capabilities []sshclient.Capability `json:"capabilities,omitempty"`
	CWD          *sshclient.CWDEvent    `json:"cwd,omitempty"`
}
type sshHelperSession struct {
	tools        *sshToolBridge
	context      context.Context
	cancel       context.CancelFunc
	mu           sync.Mutex
	primary      *sshclient.Client
	filesystem   *sshFilesystem
	installation *sshclient.Installation
	closed       bool
	git          *sshRemoteGit
}

func (h *sshHelperSession) close() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.closed = true
	if h.tools != nil {
		h.tools.close()
	}
	if h.cancel != nil {
		h.cancel()
	}
	if h.git != nil {
		h.git.Close()
		h.git = nil
	}
	if h.primary != nil {
		h.primary.Close()
	}
	if h.filesystem != nil {
		h.filesystem.Close()
	}
	h.primary, h.filesystem, h.installation = nil, nil, nil
}
func (s *server) publishSSHHelper(c *sshConnection, h *sshHelperSession, snapshot sshHelperSnapshot) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if c.helper != h || c.snapshot.State != sshConnected {
		return
	}
	s.recordSSHHelperOwnerEvent(c, snapshot)
	c.snapshot.Helper = &snapshot
	// CWD and helper sessions are process-local observations, never restored as
	// live capabilities from the terminal ledger.
	if s.host != nil {
		s.host.invalidate()
	}
}

func (s *server) failSSHHelper(c *sshConnection, h *sshHelperSession, snapshot sshHelperSnapshot) {
	h.close()
	snapshot.State, snapshot.Diagnostic, snapshot.CWD = "unavailable", "helper_unavailable", nil
	snapshot.Capabilities = nil
	s.publishSSHHelper(c, h, snapshot)
}

func (s *server) startSSHHelpers(ctx context.Context, c *sshConnection, directory string) {
	generation, err := sshNewUUID()
	if err != nil {
		return
	}
	sessionID, err := sshNewUUID()
	if err != nil {
		return
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	h := &sshHelperSession{context: ctx, cancel: cancel}
	s.mu.Lock()
	if c.snapshot.State != sshConnected || c.cwdChannel == nil {
		s.mu.Unlock()
		return
	}
	c.helper = h
	channelConfiguration := c.cwdChannel.Configuration()
	root := s.helperRoot
	s.mu.Unlock()
	if root == "" {
		if gui := containingOwnerGUI(); gui != "" {
			root = filepath.Join(gui, "Contents", "Resources", "remote-helpers")
		}
	}
	snapshot := sshHelperSnapshot{Generation: generation, SessionID: sessionID, State: "bootstrapping"}
	s.publishSSHHelper(c, h, snapshot)
	resource := c.snapshot.Resource
	fail := func(failure sshHelperFailure) {
		if ctx.Err() != nil {
			h.close()
			return
		}
		s.traceSSHHelperFailure(resource.Generation, failure)
		s.failSSHHelper(c, h, snapshot)
	}
	started := time.Now()
	if root == "" {
		fail(newSSHHelperFailure("probe", "missing_catalog", started))
		return
	}
	catalog, err := sshclient.LoadCatalog(root)
	if err != nil {
		fail(newSSHHelperFailure("probe", "incompatible_artifact", started))
		return
	}
	run := func(ctx context.Context, command string, input []byte) ([]byte, error) {
		return runSSHHelper(ctx, c.profile, directory, command, input)
	}
	started = time.Now()
	installation, err := sshclient.Install(ctx, catalog, run)
	if err != nil {
		var bootstrap *sshclient.BootstrapError
		if errors.As(err, &bootstrap) {
			fail(sshHelperFailure{bootstrap.Stage, bootstrap.Code, bootstrap.Duration})
		} else {
			fail(newSSHHelperFailure("probe", "command_failed", started))
		}
		return
	}
	// Optional editor integrations never prevent the terminal or files helper from starting.
	_ = installation.InstallTools(ctx, filepath.Join(filepath.Dir(root), "tool-integrations"), run)
	start := func(transport sshclient.Transport) (*sshclient.Client, error) {
		started := time.Now()
		process, err := startSSHHelper(ctx, c.profile, directory, installation.TransportCommand(transport))
		if err != nil {
			return nil, newSSHHelperFailure("handshake", "start_failed", started)
		}
		client, err := sshclient.Connect(ctx, process, transport, installation.Artifact)
		if err != nil {
			code := "transport_closed"
			switch {
			case errors.Is(err, context.DeadlineExceeded):
				code = "timeout"
			case errors.Is(err, sshclient.ErrProtocol):
				code = "protocol_mismatch"
			case !process.stderr.empty():
				code = "stderr_received"
			}
			return nil, newSSHHelperFailure("handshake", code, started)
		}
		if !process.stderr.empty() {
			client.Close()
			return nil, newSSHHelperFailure("handshake", "stderr_received", started)
		}
		return client, nil
	}
	primary, err := start(sshclient.Primary)
	if err != nil {
		fail(err.(sshHelperFailure))
		return
	}
	filesystem, err := start(sshclient.Filesystem)
	if err != nil {
		primary.Close()
		fail(err.(sshHelperFailure))
		return
	}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		primary.Close()
		filesystem.Close()
		return
	}
	files := newSSHFilesystem(filesystem, func() (*sshclient.Client, error) { return start(sshclient.Filesystem) })
	h.primary, h.filesystem, h.installation = primary, files, installation
	h.mu.Unlock()
	configuration, _ := json.Marshal(map[string]string{"method": "control.configure_remote_cwd", "channel": channelConfiguration})
	configureCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	response, configurationError := primary.Request(configureCtx, sshclient.ControlChannel, configuration)
	cancel()
	clear(configuration)
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: sessionID, PaneContentID: c.snapshot.Resource.TerminalID, ConnectionGeneration: c.snapshot.Resource.Generation}
	tools := newSSHToolBridge(primary, address)
	toolConfiguration, _ := json.Marshal(map[string]any{"method": "control.configure_remote_tools", "address": address, "channel": channelConfiguration})
	toolCtx, toolCancel := context.WithTimeout(ctx, 5*time.Second)
	toolResponse, toolError := primary.Request(toolCtx, sshclient.ControlChannel, toolConfiguration)
	toolCancel()
	clear(toolConfiguration)
	var toolConfigured struct {
		Status string `json:"status"`
	}
	if toolError != nil || toolResponse.MessageKind != "response" || json.Unmarshal(toolResponse.Payload, &toolConfigured) != nil || toolConfigured.Status != "configured" {
		tools.close()
	}
	h.mu.Lock()
	if h.closed {
		tools.close()
	} else {
		h.tools = tools
	}
	h.mu.Unlock()
	channelConfiguration = ""
	var configured struct {
		Status                  string `json:"status"`
		ConfigurationGeneration uint64 `json:"configurationGeneration"`
	}
	if configurationError != nil || response.MessageKind != "response" || json.Unmarshal(response.Payload, &configured) != nil || configured.Status != "configured" || configured.ConfigurationGeneration == 0 {
		snapshot.Diagnostic = "cwd_unavailable"
	}
	remoteGit := &sshRemoteGit{start: func() (*sshclient.Client, error) { return start(sshclient.Git) }, bindings: map[string]sshGitBinding{}, contexts: map[string]sshGitContext{}}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		remoteGit.Close()
		return
	}
	h.git = remoteGit
	h.mu.Unlock()
	s.mu.Lock()
	c.git = &hostGit{leaseIdle: gitLeaseIdle, retainActiveLeases: true, service: remoteGit, leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
	if s.host != nil {
		c.git.recordOwnerEvent = s.host.recordOwnerEvent
	}
	c.git.activityContext = sshActivityContext(c)
	c.git.activityScope = c.snapshot.Resource.ConnectionID + "/" + c.snapshot.Resource.Generation + "/" + sessionID
	c.gitSessionID = sessionID
	s.mu.Unlock()
	snapshot.State = "ready"
	snapshot.Capabilities = append(primary.Capabilities(), filesystem.Capabilities()...)
	s.publishSSHHelper(c, h, snapshot)
	go func() {
		cleanupCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		installation.Cleanup(cleanupCtx, run)
	}()
	started = time.Now()
	healthFailed := monitorSSHHelperHealth(ctx, primary)
	state := sshclient.CWDState{Generation: configured.ConfigurationGeneration}
	events := make(chan sshclient.Frame)
	go func() {
		defer close(events)
		for {
			frame, err := primary.NextEvent(ctx)
			if err != nil {
				return
			}
			select {
			case events <- frame:
			case <-ctx.Done():
				return
			case <-primary.Done():
				return
			}
		}
	}()
	for {
		select {
		case <-ctx.Done():
			h.close()
			return
		case <-healthFailed:
			fail(newSSHHelperFailure("health", "miss_limit", started))
			return
		case <-primary.Done():
			fail(newSSHHelperFailure("transport_exit", "transport_closed", started))
			return
		case <-files.Done():
			fail(newSSHHelperFailure("transport_exit", "transport_closed", started))
			return
		case frame, ok := <-events:
			if !ok {
				fail(newSSHHelperFailure("transport_exit", "transport_closed", started))
				return
			}
			if frame.MessageKind != "event" || !strings.HasPrefix(frame.RequestID, "cwd-") {
				if err := tools.accept(frame); err != nil && frame.MessageKind == "request" {
					_ = primary.ReplyTool(frame.RequestID, "tool_unavailable")
				}
				if s.host != nil {
					s.host.invalidate()
				}
				continue
			}
			event, err := sshclient.DecodeCWDEvent(frame)
			if err != nil {
				snapshot.CWD = nil
				snapshot.Diagnostic = "cwd_unavailable"
				s.publishSSHHelper(c, h, snapshot)
				continue
			}
			if state.Accept(event) {
				snapshot.CWD = state.Current
				s.publishSSHHelper(c, h, snapshot)
			}
		}
	}
}

func (h *hostServices) executeSSHFiles(ctx context.Context, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string `json:"connectionID"`
		Generation   string `json:"generation"`
		SessionID    string `json:"sessionID,omitempty"`
		Payload      []byte `json:"payload"`
	}
	if decodeSSHRequest(payload, &request) != nil || len(request.Payload) == 0 || len(request.Payload) > 1024*1024 {
		return nil, "invalid_request"
	}
	if h.owner == nil {
		return nil, "unavailable"
	}
	s := h.owner
	s.mu.Lock()
	c := s.sshConnections[request.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != request.Generation {
		s.mu.Unlock()
		return nil, "stale_generation"
	}
	helper := c.helper
	if c.snapshot.State != sshConnected || helper == nil || c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready" {
		s.mu.Unlock()
		return nil, "helper_unavailable"
	}
	if request.SessionID != "" && c.snapshot.Helper.SessionID != request.SessionID {
		s.mu.Unlock()
		return nil, "stale_session"
	}
	s.mu.Unlock()
	helper.mu.Lock()
	client, closed := helper.filesystem, helper.closed
	helper.mu.Unlock()
	if closed || client == nil {
		return nil, "helper_unavailable"
	}
	frame, err := client.Request(ctx, sshclient.FilesystemChannel, request.Payload)
	if err != nil {
		return nil, "helper_unavailable"
	}
	s.mu.Lock()
	current := c.helper == helper && c.snapshot.State == sshConnected && c.snapshot.Helper != nil && c.snapshot.Helper.State == "ready" && (request.SessionID == "" || c.snapshot.Helper.SessionID == request.SessionID)
	s.mu.Unlock()
	if !current {
		return nil, "stale_session"
	}
	return frame, ""
}
