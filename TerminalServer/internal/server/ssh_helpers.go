package server

import (
	"context"
	"encoding/json"
	"errors"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"ibudo-remote/hosttools"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

type sshHelperSnapshot struct {
	Generation   string                 `json:"generation"`
	SessionID    string                 `json:"sessionID"`
	State        string                 `json:"state"`
	Diagnostic   string                 `json:"diagnostic,omitempty"`
	Capabilities []sshclient.Capability `json:"capabilities,omitempty"`
	CWD          *sshclient.CWDEvent    `json:"cwd,omitempty"`
	// FallbackCWD is the kernel directory of the shell in front when it is not the pane's
	// reporting shell, as the helper last said. It outranks CWD while set.
	FallbackCWD string `json:"fallbackCwd,omitempty"`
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
	// startUpload stands in for an upload's ssh process in tests.
	startUpload func(context.Context) (*sshHelperProcess, error)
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
	s.publishSSHHelperLocked(c, snapshot)
}

func (s *server) publishSSHHelperLocked(c *sshConnection, snapshot sshHelperSnapshot) {
	// CWD events republish the session's snapshot; the fallback belongs to the foreground probe.
	if old := c.snapshot.Helper; old != nil && old.SessionID == snapshot.SessionID && snapshot.State == "ready" {
		snapshot.FallbackCWD = old.FallbackCWD
	}
	s.recordSSHHelperOwnerEvent(c, snapshot)
	c.snapshot.Helper = &snapshot
	switch snapshot.State {
	case "bootstrapping":
		c.snapshot.recordStartupMilestone("helperStarting")
	case "ready":
		c.snapshot.recordStartupMilestone("helperReady")
		c.snapshot.recordStartupMilestone("connected")
	}
	s.recordSSHFolderLocked(c)
	// CWD and helper sessions are process-local observations, never restored as
	// live capabilities from the terminal ledger.
	if s.host != nil {
		s.host.invalidate(hostapi.DomainSSHConnections)
	}
}

// recordSSHFolderLocked keeps the folder a reconnect starts in. A retrying or
// failed helper reports none, which keeps the last one. Requires s.mu.
func (s *server) recordSSHFolderLocked(c *sshConnection) {
	helper := c.snapshot.Helper
	folder := helper.FallbackCWD
	if folder == "" && helper.CWD != nil {
		folder = helper.CWD.Path
	}
	if folder != "" && folder != c.snapshot.Folder {
		c.snapshot.Folder = folder
		s.markMetadataDirtyLocked()
	}
}

func (s *server) failSSHHelper(c *sshConnection, h *sshHelperSession, snapshot sshHelperSnapshot) {
	h.close()
	snapshot.State, snapshot.Diagnostic, snapshot.CWD = "unavailable", "helper_unavailable", nil
	snapshot.Capabilities = nil
	s.publishSSHHelper(c, h, snapshot)
}

// maxRetiredSSHGit bounds the previous helper sessions whose Git receipts stay readable.
const maxRetiredSSHGit = 2

var sshHelperRetryDelays = [...]time.Duration{time.Second, 2 * time.Second, 4 * time.Second}

func (s *server) startSSHHelpers(ctx context.Context, c *sshConnection, directory string) {
	root := s.helperRoot
	run := func(ctx context.Context, command string, input []byte) ([]byte, error) {
		return runSSHHelper(ctx, c.profile, directory, command, input)
	}
	launch := func(ctx context.Context, command string) (*sshHelperProcess, error) {
		return startSSHHelper(ctx, c.profile, directory, command)
	}
	masterAlive := func(ctx context.Context) bool {
		ctx, cancel := context.WithTimeout(ctx, time.Second)
		defer cancel()
		return exec.CommandContext(ctx, "/usr/bin/ssh", sshprofile.MasterCheckArguments(filepath.Join(directory, "s"))...).Run() == nil
	}
	s.superviseSSHHelpers(ctx, c, root, run, launch, masterAlive)
}

func (s *server) superviseSSHHelpers(ctx context.Context, c *sshConnection, root string, run sshclient.RunCommand, launch func(context.Context, string) (*sshHelperProcess, error), masterAlive func(context.Context) bool) {
	resource := c.snapshot.Resource
	var installation *sshclient.Installation
	onReady := sync.OnceFunc(func() {
		i := installation
		go func() {
			// Optional editor integrations never prevent the terminal or files helper from starting,
			// so they install after ready, before the stale-helper cleanup.
			installCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
			_ = i.InstallTools(installCtx, filepath.Join(filepath.Dir(root), "tool-integrations"), run)
			cancel()
			cleanupCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
			defer cancel()
			i.Cleanup(cleanupCtx, run)
		}()
	})
	var retryStarted time.Time
	for attempt := 0; ; attempt++ {
		generation, err := hostapi.NewUUID()
		if err != nil {
			return
		}
		sessionID, err := hostapi.NewUUID()
		if err != nil {
			return
		}
		snapshot := sshHelperSnapshot{Generation: generation, SessionID: sessionID, State: "bootstrapping"}
		s.mu.Lock()
		if ctx.Err() != nil || c.snapshot.State != sshConnected || c.cwdChannel == nil ||
			s.sshConnections[resource.ConnectionID] != c || c.snapshot.Resource.Generation != resource.Generation {
			s.mu.Unlock()
			return
		}
		sessionCtx, cancel := context.WithCancel(ctx)
		h := &sshHelperSession{context: sessionCtx, cancel: cancel}
		c.helper = h
		channelConfiguration := c.cwdChannel.Configuration()
		s.publishSSHHelperLocked(c, snapshot)
		s.mu.Unlock()

		if attempt > 0 {
			s.traceSSHHelperFailure(resource.Generation, newSSHHelperFailure("reconnect", "retry_started", retryStarted))
		}
		var failure sshHelperFailure
		if installation == nil {
			installation, failure = bootstrapSSHHelper(sessionCtx, root, run)
		}
		reachedReady := false
		if installation != nil {
			failure = s.runSSHHelperSession(c, h, snapshot, channelConfiguration, installation, launch, func() {
				reachedReady = true
				onReady()
			})
		}
		h.close()
		if ctx.Err() != nil || failure.code == "" {
			return
		}
		s.traceSSHHelperFailure(resource.Generation, failure)
		if reachedReady {
			// The retry budget is for consecutive failures; a session that was ready starts a new one.
			attempt = 0
		}
		retryDelays := s.sshHelperRetryDelays
		if len(retryDelays) == 0 {
			retryDelays = sshHelperRetryDelays[:]
		}
		if attempt == len(retryDelays) || failure.permanent() {
			s.failSSHHelper(c, h, snapshot)
			return
		}

		// Withdraw capabilities during backoff while retaining the last Git
		// session's receipts. The next attempt gets distinct helper identities.
		s.publishSSHHelper(c, h, snapshot)
		retryStarted = time.Now()
		delay := retryDelays[attempt]
		timer := time.NewTimer(delay + rand.N(delay/5+1))
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
		if !masterAlive(ctx) {
			s.failSSHHelper(c, h, snapshot)
			return
		}
	}
}

// sshHelperRoot is the standalone --helper-root, else the helpers bundled in the app
// that contains this server, else those in the server's own bundle.
func sshHelperRoot(flagRoot string) string {
	executable, _ := os.Executable()
	return sshHelperRootFor(flagRoot, executable)
}

func sshHelperRootFor(flagRoot, executable string) string {
	if flagRoot != "" {
		return flagRoot
	}
	if gui := containingOwnerGUI(); gui != "" {
		return filepath.Join(gui, "Contents", "Resources", "remote-helpers")
	}
	if resources := bundleResources(executable); resources != "" {
		return filepath.Join(resources, "remote-helpers")
	}
	return ""
}

// sshHelperDigests lists the helper builds bootstrapSSHHelper can install
// from root, or nil when there is no usable catalog.
func sshHelperDigests(root string) []string {
	if root == "" {
		return nil
	}
	catalog, err := sshclient.LoadCatalog(root)
	if err != nil {
		return nil
	}
	digests := make([]string, 0, len(catalog.Artifacts))
	for _, artifact := range catalog.Artifacts {
		digests = append(digests, artifact.SHA256)
	}
	return digests
}

func bootstrapSSHHelper(ctx context.Context, root string, run sshclient.RunCommand) (*sshclient.Installation, sshHelperFailure) {
	started := time.Now()
	if root == "" {
		return nil, newSSHHelperFailure("probe", "missing_catalog", started)
	}
	catalog, err := sshclient.LoadCatalog(root)
	if err != nil {
		return nil, newSSHHelperFailure("probe", "incompatible_artifact", started)
	}
	started = time.Now()
	installation, err := sshclient.Install(ctx, catalog, run)
	if err != nil {
		var bootstrap *sshclient.BootstrapError
		if errors.As(err, &bootstrap) {
			return nil, sshHelperFailure{bootstrap.Stage, bootstrap.Code, bootstrap.Duration}
		}
		return nil, newSSHHelperFailure("probe", "command_failed", started)
	}
	return installation, sshHelperFailure{}
}

// remoteToolsConfiguration is the control.configure_remote_tools payload; each discovery field
// is only sent when it is off, which keeps it compatible with helpers that predate the fields.
func remoteToolsConfiguration(address sshclient.ToolSessionAddress, channel string, discovery hosttools.Discovery) map[string]any {
	configuration := map[string]any{"method": "control.configure_remote_tools", "address": address, "channel": channel}
	if !discovery.Nvim {
		configuration["nvimDiscovery"] = false
	}
	if !discovery.Tmux {
		configuration["tmuxDiscovery"] = false
	}
	return configuration
}

func (s *server) runSSHHelperSession(c *sshConnection, h *sshHelperSession, snapshot sshHelperSnapshot, channelConfiguration string, installation *sshclient.Installation, launch func(context.Context, string) (*sshHelperProcess, error), onReady func()) sshHelperFailure {
	ctx := h.context
	sessionID := snapshot.SessionID
	resource := c.snapshot.Resource
	start := func(transport sshclient.Transport) (*sshclient.Client, sshHelperFailure) {
		started := time.Now()
		process, err := launch(ctx, installation.TransportCommand(transport))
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
		return client, sshHelperFailure{}
	}
	// Both transports start under the helper's own context: they outlive this setup.
	type transportStart struct {
		client  *sshclient.Client
		failure sshHelperFailure
	}
	filesystemStarted := make(chan transportStart, 1)
	go func() {
		client, failure := start(sshclient.Filesystem)
		filesystemStarted <- transportStart{client, failure}
	}()
	primary, failure := start(sshclient.Primary)
	filesystemResult := <-filesystemStarted
	filesystem := filesystemResult.client
	switch {
	case failure.code != "":
		if filesystem != nil {
			filesystem.Close()
		}
		return failure
	case filesystemResult.failure.code != "":
		primary.Close()
		return filesystemResult.failure
	}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		primary.Close()
		filesystem.Close()
		return sshHelperFailure{}
	}
	files := newSSHFilesystem(filesystem, func() (*sshclient.Client, error) {
		client, failure := start(sshclient.Filesystem)
		if failure.code != "" {
			return nil, failure
		}
		return client, nil
	})
	files.traceBudget = func(code string, requests, pending int) {
		s.traceSSHFilesystemBudget(resource.Generation, code, requests, pending)
	}
	h.primary, h.filesystem, h.installation = primary, files, installation
	h.mu.Unlock()
	configuration, _ := json.Marshal(map[string]string{"method": "control.configure_remote_cwd", "channel": channelConfiguration})
	address := sshclient.ToolSessionAddress{RemoteCapabilitySessionID: sessionID, PaneContentID: resource.TerminalID, ConnectionGeneration: resource.Generation}
	tools := &sshToolBridge{address: address}
	toolConfiguration, _ := json.Marshal(remoteToolsConfiguration(address, channelConfiguration, s.toolDiscovery()))
	var response, toolResponse sshclient.Frame
	var configurationError, toolError error
	var configuring sync.WaitGroup
	configuring.Add(2)
	go func() {
		defer configuring.Done()
		configureCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		response, configurationError = primary.Request(configureCtx, sshclient.ControlChannel, configuration)
	}()
	go func() {
		defer configuring.Done()
		toolCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		toolResponse, toolError = primary.Request(toolCtx, sshclient.ControlChannel, toolConfiguration)
	}()
	configuring.Wait()
	clear(configuration)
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
	s.foregroundEdgeSSH(resource.ConnectionID)
	channelConfiguration = ""
	var configured struct {
		Status                  string `json:"status"`
		ConfigurationGeneration uint64 `json:"configurationGeneration"`
	}
	if configurationError != nil || response.MessageKind != "response" || json.Unmarshal(response.Payload, &configured) != nil || configured.Status != "configured" || configured.ConfigurationGeneration == 0 {
		snapshot.Diagnostic = "cwd_unavailable"
	}
	remoteGit := &sshRemoteGit{start: func() (*sshclient.Client, error) {
		client, failure := start(sshclient.Git)
		if failure.code != "" {
			if ctx.Err() == nil {
				s.traceSSHHelperFailure(resource.Generation, failure)
			}
			return nil, failure
		}
		return client, nil
	}, bindings: map[string]sshGitBinding{}, contexts: map[string]sshGitContext{}}
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		remoteGit.Close()
		return sshHelperFailure{}
	}
	h.git = remoteGit
	h.mu.Unlock()
	s.mu.Lock()
	if c.helper != h || c.snapshot.State != sshConnected || ctx.Err() != nil {
		s.mu.Unlock()
		return sshHelperFailure{}
	}
	if c.git != nil {
		if c.retiredGit == nil {
			c.retiredGit = make(map[string]*git.Service)
		}
		c.retiredGit[c.gitSessionID] = c.git
		c.retiredGitOrder = append(c.retiredGitOrder, c.gitSessionID)
		// Evicted receipts answer stale_generation. Their transport was closed with their helper
		// session and the service only holds timers that expire on their own.
		for len(c.retiredGitOrder) > maxRetiredSSHGit {
			delete(c.retiredGit, c.retiredGitOrder[0])
			c.retiredGitOrder = c.retiredGitOrder[1:]
		}
	}
	c.git = git.NewRemote(remoteGit)
	if s.host != nil {
		c.git.RecordOwnerEvent = s.host.recordOwnerEvent
	}
	c.git.ActivityContext = sshActivityContext(c)
	c.git.ActivityScope = resource.ConnectionID + "/" + resource.Generation + "/" + sessionID
	c.git.RemoteWatch = s.sshGitRemoteWatch(resource.ConnectionID, resource.Generation, sessionID)
	c.gitSessionID = sessionID
	snapshot.State = "ready"
	snapshot.Capabilities = append(primary.Capabilities(), filesystem.Capabilities()...)
	s.publishSSHHelperLocked(c, snapshot)
	if t := s.terminals[resource.TerminalID]; t != nil {
		t.remoteTmuxNotifications.Store(tools)
	}
	s.mu.Unlock()
	onReady()
	started := time.Now()
	healthIdle := s.sshHelperHealthIdle
	if healthIdle <= 0 {
		healthIdle = sshHelperHealthIdle
	}
	healthDeadline := s.sshHelperHealthDeadline
	if healthDeadline <= 0 {
		healthDeadline = sshHelperHealthDeadline
	}
	healthFailed := monitorSSHHelperHealthWithTiming(ctx, primary, healthIdle, healthDeadline, sshHelperHealthMisses)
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
			return sshHelperFailure{}
		case <-healthFailed:
			return newSSHHelperFailure("health", "miss_limit", started)
		case <-primary.Done():
			return newSSHHelperFailure("transport_exit", "transport_closed", started)
		case <-files.Done():
			var failure sshHelperFailure
			if errors.As(files.Err(), &failure) {
				return failure
			}
			return newSSHHelperFailure("transport_exit", "transport_closed", started)
		case frame, ok := <-events:
			if !ok {
				return newSSHHelperFailure("transport_exit", "transport_closed", started)
			}
			if frame.MessageKind != "event" || !strings.HasPrefix(frame.RequestID, "cwd-") {
				switch frame.MessageKind {
				case "event":
					_ = tools.accept(s, c, h, frame)
				case "request":
					_ = tools.replyToEditorRequest(frame, func(request sshclient.ToolRequest) string {
						if request.Method == sshclient.ToolOpenInIbudoMethod {
							return s.openSSHToolFile(c, h, request)
						}
						return s.appendSSHToolComment(c, h, request)
					}, primary.ReplyTool)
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
	if hostapi.Decode(payload, &request) != nil || len(request.Payload) == 0 || len(request.Payload) > 1024*1024 {
		return nil, "invalid_request"
	}
	frame, code := h.sshFilesChannel(ctx, request.ConnectionID, request.Generation, request.SessionID, request.Payload)
	if code != "" {
		return nil, code
	}
	return frame, ""
}

// sshFilesChannel sends one request on the connection's helper filesystem channel. The connection
// generation and the helper session must still be the ones the caller captured, before the request
// and after the reply. An empty sessionID accepts any session.
func (h *hostServices) sshFilesChannel(ctx context.Context, connectionID, generation, sessionID string, payload []byte) (sshclient.Frame, string) {
	if h.owner == nil {
		return sshclient.Frame{}, "unavailable"
	}
	return h.owner.sshFilesChannel(ctx, connectionID, generation, sessionID, payload)
}

func (s *server) sshFilesChannel(ctx context.Context, connectionID, generation, sessionID string, payload []byte) (sshclient.Frame, string) {
	s.mu.Lock()
	c := s.sshConnections[connectionID]
	if c == nil || c.snapshot.Resource.Generation != generation {
		s.mu.Unlock()
		return sshclient.Frame{}, "stale_generation"
	}
	helper := c.helper
	if c.snapshot.State != sshConnected || helper == nil || c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready" {
		s.mu.Unlock()
		return sshclient.Frame{}, "helper_unavailable"
	}
	if sessionID != "" && c.snapshot.Helper.SessionID != sessionID {
		s.mu.Unlock()
		return sshclient.Frame{}, "stale_session"
	}
	s.mu.Unlock()
	helper.mu.Lock()
	client, closed := helper.filesystem, helper.closed
	helper.mu.Unlock()
	if closed || client == nil {
		return sshclient.Frame{}, "helper_unavailable"
	}
	frame, err := client.Request(ctx, sshclient.FilesystemChannel, payload)
	if err != nil {
		if ctx.Err() != nil { // the caller ended the request: not a failure of the helper
			return sshclient.Frame{}, "cancelled"
		}
		return sshclient.Frame{}, "helper_unavailable"
	}
	s.mu.Lock()
	current := c.helper == helper && c.snapshot.State == sshConnected && c.snapshot.Helper != nil && c.snapshot.Helper.State == "ready" && (sessionID == "" || c.snapshot.Helper.SessionID == sessionID)
	s.mu.Unlock()
	if !current {
		return sshclient.Frame{}, "stale_session"
	}
	return frame, ""
}

// executeSSHFilesIndex serves the four file index methods of a connection's helper. They are direct
// host methods, not ssh.exchange entries: a palette session opens and refreshes the index, and a
// client pages the snapshot, without waiting in the exchange's non-cancellable slots. The
// client sends fields, never helper JSON; the reply is the helper's reply.
func (h *hostServices) executeSSHFilesIndex(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID    string   `json:"connectionID"`
		Generation      string   `json:"generation"`
		SessionID       string   `json:"sessionID"`
		Root            string   `json:"root"`
		Token           string   `json:"token,omitempty"`
		Page            *int     `json:"page,omitempty"`
		IndexGeneration string   `json:"indexGeneration,omitempty"`
		Cursor          *uint64  `json:"cursor,omitempty"`
		Noise           []string `json:"noise,omitempty"`
	}
	if hostapi.Decode(payload, &request) != nil || request.SessionID == "" || request.Root == "" {
		return nil, "invalid_request"
	}
	if request.Noise != nil && method != "ssh.files.index.open" {
		return nil, "invalid_request"
	}
	var helperRequest map[string]any
	switch method {
	case "ssh.files.index.open":
		if request.Token != "" || request.Page != nil || request.IndexGeneration != "" || request.Cursor != nil {
			return nil, "invalid_request"
		}
		helperRequest = map[string]any{"method": "fs.index.open", "root": request.Root, "noise": request.Noise}
	case "ssh.files.index.page":
		if request.Token == "" || request.Page == nil || request.IndexGeneration != "" || request.Cursor != nil {
			return nil, "invalid_request"
		}
		helperRequest = map[string]any{"method": "fs.index.page", "root": request.Root, "token": request.Token, "page": *request.Page}
	case "ssh.files.index.refresh", "ssh.files.index.changes":
		if request.IndexGeneration == "" || request.Cursor == nil || request.Token != "" || request.Page != nil {
			return nil, "invalid_request"
		}
		// changes waits for the next change of a watched root; refresh scans the root again.
		helperMethod := map[string]string{"ssh.files.index.refresh": "fs.index.refresh", "ssh.files.index.changes": "fs.index.changes"}[method]
		helperRequest = map[string]any{"method": helperMethod, "root": request.Root, "generation": request.IndexGeneration, "cursor": *request.Cursor}
	default:
		return nil, "unsupported_method"
	}
	encoded, _ := json.Marshal(helperRequest)
	frame, code := h.sshFilesChannel(ctx, request.ConnectionID, request.Generation, request.SessionID, encoded)
	if code != "" {
		return nil, code
	}
	return sshFilesReply(frame)
}

// executeSSHPortsScan lists the TCP ports a connection's host listens on, through its helper.
func (h *hostServices) executeSSHPortsScan(ctx context.Context, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string `json:"connectionID"`
		Generation   string `json:"generation"`
		SessionID    string `json:"sessionID"`
	}
	if hostapi.Decode(payload, &request) != nil || request.ConnectionID == "" || request.Generation == "" || request.SessionID == "" {
		return nil, "invalid_request"
	}
	// Longer than the helper's own scan deadline, so its answer arrives first.
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	frame, code := h.sshFilesChannel(ctx, request.ConnectionID, request.Generation, request.SessionID, []byte(`{"method":"ports.scan"}`))
	if code == "cancelled" && errors.Is(ctx.Err(), context.DeadlineExceeded) {
		code = "timeout"
	}
	if code != "" {
		return nil, code
	}
	return sshFilesReply(frame)
}

// sshFilesReply is a helper reply passed on as it is, or its error code if it is one the client knows.
func sshFilesReply(frame sshclient.Frame) (any, string) {
	if frame.MessageKind != "error" {
		return json.RawMessage(frame.Payload), ""
	}
	var failure struct {
		Code string `json:"code"`
	}
	if json.Unmarshal(frame.Payload, &failure) != nil {
		return nil, "internal_error"
	}
	switch failure.Code {
	case "not_found", "permission_denied", "not_directory", "too_broad", "too_large", "busy", "stale_cursor",
		"cancelled", "timeout", "invalid_path", "unsupported_method":
		return nil, failure.Code
	}
	return nil, "internal_error"
}

// executeSSHFilesWatch serves ssh.files.watch: the Files tree's long poll of a remote folder's changes,
// the helper's fs.watch in its tree view, or in its paths view for the one file a preview follows. Like the
// index methods it is a direct host method that checks the connection generation and the helper session,
// and the reply is the helper's.
func (h *hostServices) executeSSHFilesWatch(ctx context.Context, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string   `json:"connectionID"`
		Generation   string   `json:"generation"`
		SessionID    string   `json:"sessionID"`
		Root         string   `json:"root"`
		After        *uint64  `json:"after"`
		View         string   `json:"view"`
		Noise        []string `json:"noise"`
	}
	if hostapi.Decode(payload, &request) != nil || request.SessionID == "" || request.Root == "" || request.After == nil {
		return nil, "invalid_request"
	}
	switch request.View {
	case "":
		request.View = "tree"
	case "tree", "paths":
	default:
		return nil, "invalid_request"
	}
	encoded, _ := json.Marshal(map[string]any{"method": "fs.watch", "root": request.Root, "after": *request.After, "view": request.View, "noise": request.Noise})
	frame, code := h.sshFilesChannel(ctx, request.ConnectionID, request.Generation, request.SessionID, encoded)
	if code != "" {
		return nil, code
	}
	return sshFilesReply(frame)
}

// sshGitRemoteWatch is what a connection's git service asks of its helper: the changes under a root
// (fs.watch's paths view), through the same connection and session checks as every filesystem request.
func (s *server) sshGitRemoteWatch(connectionID, generation, sessionID string) func(context.Context, string, uint64, []string) (git.RemoteChanges, string) {
	return func(ctx context.Context, root string, after uint64, noise []string) (git.RemoteChanges, string) {
		encoded, _ := json.Marshal(map[string]any{"method": "fs.watch", "root": root, "after": after, "view": "paths", "noise": noise})
		frame, code := s.sshFilesChannel(ctx, connectionID, generation, sessionID, encoded)
		if code != "" {
			return git.RemoteChanges{}, code
		}
		reply, code := sshFilesReply(frame)
		if code != "" {
			return git.RemoteChanges{}, code
		}
		var changes struct {
			After    uint64   `json:"after"`
			Changed  bool     `json:"changed"`
			Rescan   bool     `json:"rescan"`
			Watching bool     `json:"watching"`
			Paths    []string `json:"paths"`
		}
		if json.Unmarshal(reply.(json.RawMessage), &changes) != nil {
			return git.RemoteChanges{}, "internal_error"
		}
		return git.RemoteChanges{After: changes.After, Changed: changes.Changed, Rescan: changes.Rescan, Watching: changes.Watching, Paths: changes.Paths}, ""
	}
}
