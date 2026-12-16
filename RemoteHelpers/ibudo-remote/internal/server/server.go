package server

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/remotefs"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/nvimdisc"
)

type SelfCheckResult struct {
	HelperName      string                `json:"helperName"`
	HelperVersion   string                `json:"helperVersion"`
	ProtocolVersion uint16                `json:"protocolVersion"`
	Platform        string                `json:"platform"`
	BuildDigest     string                `json:"buildDigest"`
	Capabilities    []protocol.Capability `json:"capabilities"`
}

func SelfCheck(goos, goarch, digest string) (SelfCheckResult, error) {
	platform, err := protocol.NormalizePlatform(goos, goarch)
	if err != nil {
		return SelfCheckResult{}, err
	}
	return SelfCheckResult{protocol.HelperName, protocol.HelperVersion, protocol.ProtocolVersion, platform, digest, []protocol.Capability{protocol.Control, protocol.FilesystemTransport, protocol.RemoteToolIngress, protocol.GitTransport, protocol.GitHubHTTP, protocol.TmuxNotifications}}, nil
}

type Options struct {
	Transport               protocol.Transport
	Platform                string
	BuildDigest             string
	IngressBase             string
	IngressReady            func(string)
	IngressHandshakeTimeout time.Duration
	IngressIdleTimeout      time.Duration
	IngressResponseTimeout  time.Duration
	OutboundWriteTimeout    time.Duration
	RemoteCWDNamespace      string
	HandshakeWiped          func(bool, bool, bool)
	HandshakeBufferWiped    func(HandshakeBufferObservation)
	// ForegroundDiscoverers observe the pane foreground alongside the tools this helper hosts.
	ForegroundDiscoverers []foreground.Discoverer
	// ToolActionForTesting replaces the tool action a control request runs. Nil outside tests.
	ToolActionForTesting func(remotetool.Request) error
}

type HandshakeBufferObservation struct {
	Initial          *byte
	Final            *byte
	Capacity         int
	EntireBufferZero bool
}

type handshakeBuffer struct {
	data    []byte
	length  int
	initial *byte
	observe func(HandshakeBufferObservation)
	wiped   bool
}

type ownedInput struct {
	reader    io.ReadCloser
	closeOnce sync.Once
}

type readerCloserAdapter struct {
	io.Reader
}

type frameReadResult struct {
	line []byte
	err  error
}

type frameReaderTask struct {
	input      *ownedInput
	results    chan frameReadResult
	cancel     chan struct{}
	stopped    chan struct{}
	cancelOnce sync.Once
}

func Serve(output io.Writer, input io.Reader, options Options) error {
	capabilities := []protocol.Capability{protocol.FilesystemTransport}
	if options.Transport == protocol.Primary {
		capabilities = []protocol.Capability{protocol.Control, protocol.RemoteToolIngress}
	} else if options.Transport == protocol.Git {
		capabilities = []protocol.Capability{protocol.GitTransport, protocol.GitHubHTTP}
	} else if options.Transport != protocol.Filesystem {
		return errors.New("invalid transport")
	}

	ownedInput := newOwnedInput(input)
	defer ownedInput.close()
	handshake, err := readHandshakeLine(ownedInput, options.HandshakeBufferWiped)
	if err != nil {
		return err
	}
	helloLine := handshake.line()
	var client protocol.ClientHello
	wiped := false
	wipe := func() {
		if wiped {
			return
		}
		zeroBytes(client.Challenge)
		zeroBytes(client.SessionSecret)
		rawZero := handshake.wipe()
		challengeZero := allZero(client.Challenge)
		secretZero := allZero(client.SessionSecret)
		client.Challenge = nil
		client.SessionSecret = nil
		wiped = true
		if options.HandshakeWiped != nil {
			options.HandshakeWiped(rawZero, challengeZero, secretZero)
		}
	}
	defer wipe()
	if err := json.Unmarshal(helloLine, &client); err != nil {
		return errors.New("malformed client hello")
	}
	if err := client.Validate(); err != nil {
		return err
	}
	tmuxNotifications := options.Transport == protocol.Primary && slices.Contains(client.RequestedCapabilities, protocol.TmuxNotifications)
	if tmuxNotifications {
		capabilities = append(capabilities, protocol.TmuxNotifications)
	}
	if !containsAll(client.RequestedCapabilities, capabilities) {
		return errors.New("unsupported requested capabilities")
	}
	hello, err := protocol.MakeServerHello(client, options.Platform, options.BuildDigest, capabilities)
	if err != nil {
		return err
	}
	wipe()
	if err := writeJSONLine(output, hello); err != nil {
		return err
	}
	writeTimeout := outboundWriteDeadline
	if options.OutboundWriteTimeout > 0 {
		writeTimeout = options.OutboundWriteTimeout
	}
	writer := newOutboundSchedulerWithTimeout(output, writeTimeout)
	defer writer.close()
	state := protocol.NewTransportState(options.Transport)
	var bridge *ingressBridge
	if options.Transport == protocol.Primary {
		base := options.IngressBase
		if base == "" {
			base = "/tmp"
		}
		_, _ = ingress.CleanupStale(base, ingress.MaxCleanupProbes)
		if entry, createError := ingress.Create(base); createError == nil {
			bridge = newIngressBridge(entry, writer, state, options)
			if tmuxNotifications {
				bridge.enableTmuxNotifications()
			}
			bridge.start()
			defer bridge.close()
			if options.IngressReady != nil {
				options.IngressReady(entry.Path)
			}
		}
	}
	readerTask := startFrameReaderTask(ownedInput)
	defer readerTask.stop(writeTimeout)
	if options.Transport == protocol.Git {
		return serveGit(readerTask, writer)
	}
	if options.Transport == protocol.Filesystem {
		service := remotefs.NewService(remotefs.IndexOptions{})
		defer service.Close() // stops the watches of the indexed folders
		return serveFilesystem(readerTask, writer, state, service.Execute)
	}

	actions := newToolActionRunner(writer)
	for {
		var result frameReadResult
		select {
		case err := <-writer.failures():
			return err
		case err := <-actions.failures:
			return err
		case result = <-readerTask.results:
		}
		select {
		case err := <-writer.failures():
			return err
		case err := <-actions.failures:
			return err
		default:
		}
		line, err := result.line, result.err
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		frame, err := protocol.DecodeFrameLine(line, options.Transport)
		if err != nil {
			return err
		}
		if bridge != nil && (frame.MessageKind == protocol.ResponseKind || frame.MessageKind == protocol.ErrorKind) {
			if err := bridge.routeResponse(frame); err != nil {
				return err
			}
			continue
		}
		var stateError error
		if bridge != nil {
			stateError = bridge.acceptClientFrame(frame)
		} else {
			stateError = state.AcceptClientFrame(frame)
		}
		if stateError != nil {
			return stateError
		}
		if frame.MessageKind == protocol.CancellationKind {
			continue
		}
		if frame.MessageKind != protocol.RequestKind {
			return errors.New("unexpected client frame")
		}
		var response protocol.Frame
		shutdown := false
		if bridge != nil && isToolAction(frame) {
			if actions.start(frame, bridge) {
				continue
			}
			response = replyFrame(frame, protocol.ErrorKind, map[string]any{"code": "tool_action_busy"})
		} else {
			response, shutdown = localResponse(frame, bridge)
		}
		receipt, err := writer.enqueue(response)
		if err != nil {
			return err
		}
		if err := <-receipt; err != nil {
			return err
		}
		if shutdown {
			return nil
		}
	}
}

func newOwnedInput(input io.Reader) *ownedInput {
	reader, ok := input.(io.ReadCloser)
	if !ok {
		reader = readerCloserAdapter{Reader: input}
	}
	return &ownedInput{reader: reader}
}

func (input *ownedInput) Read(data []byte) (int, error) {
	return input.reader.Read(data)
}

func (input *ownedInput) close() {
	input.closeOnce.Do(func() { _ = input.reader.Close() })
}

func (readerCloserAdapter) Close() error {
	return nil
}

func startFrameReaderTask(input *ownedInput) *frameReaderTask {
	task := &frameReaderTask{input: input, results: make(chan frameReadResult, 1), cancel: make(chan struct{}), stopped: make(chan struct{})}
	go task.readLoop()
	return task
}

func (task *frameReaderTask) readLoop() {
	defer close(task.stopped)
	reader := bufio.NewReaderSize(task.input, 64*1024)
	for {
		line, err := readBoundedLine(reader)
		select {
		case task.results <- frameReadResult{line: line, err: err}:
		case <-task.cancel:
			return
		}
		if err != nil {
			return
		}
	}
}

func (task *frameReaderTask) stop(timeout time.Duration) {
	task.cancelOnce.Do(func() {
		close(task.cancel)
		task.input.close()
	})
	select {
	case <-task.stopped:
	case <-time.After(timeout):
	}
}

// maximumToolActions bounds the tool actions in flight, so a stalled tool cannot hold the
// control loop or pile up goroutines.
const maximumToolActions = 4

// toolActionRunner runs control tool actions off the control loop, which must keep answering
// health checks while a tmux or Neovim call is slow.
type toolActionRunner struct {
	writer   *outboundScheduler
	slots    chan struct{}
	failures chan error // the first reply that could not be delivered; the loop ends on it
}

func newToolActionRunner(writer *outboundScheduler) *toolActionRunner {
	return &toolActionRunner{writer: writer, slots: make(chan struct{}, maximumToolActions), failures: make(chan error, 1)}
}

func isToolAction(request protocol.Frame) bool {
	var payload struct {
		Method string `json:"method"`
	}
	_ = json.Unmarshal(request.Payload, &payload)
	return request.Channel == protocol.ControlChannel && (payload.Method == "tool.tmux.select" || payload.Method == "tool.nvim.open")
}

// start runs the action in the background and reports false, without starting it, when
// maximumToolActions are already running.
func (runner *toolActionRunner) start(request protocol.Frame, bridge *ingressBridge) bool {
	select {
	case runner.slots <- struct{}{}:
	default:
		return false
	}
	go func() {
		defer func() { <-runner.slots }()
		response, _ := localResponse(request, bridge)
		receipt, err := runner.writer.enqueue(response)
		if err == nil {
			err = <-receipt
		}
		if err != nil {
			select {
			case runner.failures <- err:
			default:
			}
		}
	}()
	return true
}

func replyFrame(request protocol.Frame, kind protocol.MessageKind, payload any) protocol.Frame {
	encoded, _ := json.Marshal(payload)
	return protocol.Frame{ProtocolVersion: protocol.ProtocolVersion, Channel: request.Channel, RequestID: request.RequestID, Sequence: request.Sequence + 1, MessageKind: kind, Payload: encoded}
}

func localResponse(request protocol.Frame, bridge *ingressBridge) (protocol.Frame, bool) {
	payload := map[string]any{"code": "unsupported_method", "message": "method is not supported"}
	kind := protocol.ErrorKind
	shutdown := false
	var requestPayload struct {
		Method string `json:"method"`
	}
	_ = json.Unmarshal(request.Payload, &requestPayload)
	if request.Channel == protocol.ControlChannel && requestPayload.Method == "control.health" {
		payload = map[string]any{"status": "ok", "ingressAvailable": bridge != nil}
		kind = protocol.ResponseKind
	}
	if request.Channel == protocol.ControlChannel && requestPayload.Method == "control.configure_remote_cwd" {
		if bridge == nil {
			payload = map[string]any{"code": "ingress_unavailable", "message": "remote cwd ingress is unavailable"}
		} else {
			var configuration struct {
				Method  string `json:"method"`
				Channel string `json:"channel"`
			}
			if decodeSingleJSON(request.Payload, &configuration) == nil && configuration.Method == requestPayload.Method {
				if generation, err := bridge.configureRemoteCWD(configuration.Channel); err == nil {
					payload = map[string]any{"status": "configured", "configurationGeneration": generation}
					kind = protocol.ResponseKind
				} else {
					payload = map[string]any{"code": "remote_cwd_configuration_failed", "message": "remote cwd configuration failed"}
				}
			}
		}
	}
	if request.Channel == protocol.ControlChannel && bridge != nil {
		if requestPayload.Method == "control.configure_remote_tools" {
			var configuration remotetool.Configuration
			if remotetool.Decode(request.Payload, &configuration) == nil && bridge.remoteTools.Configure(configuration) == nil {
				bridge.addDiscoverers(configuration.NvimDiscoveryEnabled(), configuration.TmuxDiscoveryEnabled())
				payload = map[string]any{"status": "configured"}
				kind = protocol.ResponseKind
			}
		}
		if requestPayload.Method == "tool.tmux.select" || requestPayload.Method == "tool.nvim.open" {
			var action remotetool.Request
			if remotetool.Decode(request.Payload, &action) == nil {
				if err := bridge.toolAction(action); err == nil {
					payload = map[string]any{"status": "ok"}
					kind = protocol.ResponseKind
				} else {
					payload = map[string]any{"code": err.Error()}
				}
			}
		}
	}
	if request.Channel == protocol.ControlChannel && requestPayload.Method == remotecwd.ForegroundMethod && bridge != nil && bridge.remoteCWD != nil {
		var query struct {
			Method  string `json:"method"`
			Locator string `json:"locator"`
		}
		if decodeSingleJSON(request.Payload, &query) == nil {
			process, info, err := bridge.remoteCWD.ForegroundWithCWD(query.Locator, foreground.SystemCWDKernel())
			if err == nil {
				payload = map[string]any{"status": "ok", "foreground": process}
				kind = protocol.ResponseKind
				if identity, identifyErr := foreground.Identify(info); identifyErr == nil {
					bridge.remoteTools.Foreground().Update(identity)
				}
			} else {
				payload = map[string]any{"code": remotecwd.ForegroundErrorCode(err)}
				if errors.Is(err, remotecwd.ErrNoForeground) {
					bridge.remoteTools.Foreground().Update(foreground.Identity{})
				}
			}
		}
	}
	if request.Channel == protocol.ControlChannel && requestPayload.Method == "control.shutdown" {
		payload = map[string]any{"status": "shutting_down"}
		kind = protocol.ResponseKind
		shutdown = true
	}
	return replyFrame(request, kind, payload), shutdown
}

type ingressBridge struct {
	entry            *ingress.Entry
	writer           *outboundScheduler
	state            *protocol.TransportState
	mu               sync.Mutex
	discoverers      atomic.Bool // set once the enabled discoverers were added
	connections      map[*ingressClient]bool
	pending          map[string]*ingressClient
	commentWaiters   map[string]chan protocol.Frame
	closed           bool
	handshakeTimeout time.Duration
	idleTimeout      time.Duration
	responseTimeout  time.Duration
	commentTimeout   time.Duration
	remoteCWD        *remotecwd.Service
	remoteTools      *remotetool.Service
	toolAction       func(remotetool.Request) error
	tmuxLockRoot     string
}

const maximumIngressConnections = 16
const maximumIngressOutboundFrames = 64
const maximumIngressOutboundBytes = 4 * 1024 * 1024
const ingressWriteDeadline = 250 * time.Millisecond

type ingressClient struct {
	connection   *net.UnixConn
	bridge       *ingressBridge
	outbound     chan []byte
	done         chan struct{}
	closeOnce    sync.Once
	mu           sync.Mutex
	queuedBytes  int
	queuedFrames int
}

func newIngressBridge(entry *ingress.Entry, writer *outboundScheduler, state *protocol.TransportState, options Options) *ingressBridge {
	handshakeTimeout := options.IngressHandshakeTimeout
	if handshakeTimeout <= 0 {
		handshakeTimeout = 5 * time.Second
	}
	idleTimeout := options.IngressIdleTimeout
	if idleTimeout <= 0 {
		idleTimeout = 5 * time.Minute
	}
	responseTimeout := options.IngressResponseTimeout
	if responseTimeout <= 0 {
		responseTimeout = 30 * time.Second
	}
	namespace := options.RemoteCWDNamespace
	if namespace == "" {
		if home, err := os.UserHomeDir(); err == nil {
			namespace = remotecwd.DefaultNamespace(home)
		}
	}
	bridge := &ingressBridge{entry: entry, writer: writer, state: state, connections: map[*ingressClient]bool{}, pending: map[string]*ingressClient{}, handshakeTimeout: handshakeTimeout, idleTimeout: idleTimeout, responseTimeout: responseTimeout}
	if namespace != "" {
		bridge.tmuxLockRoot = filepath.Dir(namespace)
	}
	bridge.remoteCWD = remotecwd.NewService(namespace, entry.Path, bridge.enqueueRemoteCWDEvent)
	bridge.commentWaiters = map[string]chan protocol.Frame{}
	bridge.remoteTools = remotetool.New(bridge.enqueueRemoteToolSnapshot)
	bridge.toolAction = bridge.remoteTools.Action
	if options.ToolActionForTesting != nil {
		bridge.toolAction = options.ToolActionForTesting
	}
	bridge.remoteTools.SetCommentForwarder(bridge.forwardEditorRequest)
	bridge.remoteTools.SetOpenForwarder(bridge.forwardEditorRequest)
	for _, discoverer := range options.ForegroundDiscoverers {
		bridge.remoteTools.Foreground().Add(discoverer)
	}
	return bridge
}

// addDiscoverers starts looking for the enabled unconfigured tools, once. It waits for the
// configuration so [terminal] nvim_discovery or tmux_discovery = false can keep that tool's
// discoverer from ever running; the tracker tells the discoverers about a job already in front.
func (bridge *ingressBridge) addDiscoverers(nvim, tmux bool) {
	if !bridge.discoverers.CompareAndSwap(false, true) {
		return
	}
	for _, discoverer := range toolDiscoverers(bridge.remoteTools, nvim, tmux) {
		bridge.remoteTools.Foreground().Add(discoverer)
	}
}

func toolDiscoverers(service *remotetool.Service, nvim, tmux bool) []foreground.Discoverer {
	var discoverers []foreground.Discoverer
	if tmux {
		discoverers = append(discoverers, remotetool.NewTmuxDiscoverer(service, remotetool.SharedTmuxHub()))
	}
	if nvim {
		discoverers = append(discoverers, nvimdisc.New(service))
	}
	return discoverers
}

func (bridge *ingressBridge) start() { go bridge.acceptLoop() }

func (bridge *ingressBridge) acceptLoop() {
	for {
		connection, err := bridge.entry.Accept()
		if err != nil {
			return
		}
		bridge.mu.Lock()
		if bridge.closed {
			bridge.mu.Unlock()
			_ = connection.Close()
			return
		}
		if len(bridge.connections) >= maximumIngressConnections {
			bridge.mu.Unlock()
			_ = connection.Close()
			continue
		}
		client := &ingressClient{connection: connection, bridge: bridge, outbound: make(chan []byte, maximumIngressOutboundFrames), done: make(chan struct{})}
		bridge.connections[client] = true
		bridge.mu.Unlock()
		go client.writeLoop()
		go bridge.serveConnection(client)
	}
}

func (bridge *ingressBridge) serveConnection(client *ingressClient) {
	defer bridge.dropClient(client)
	_ = client.connection.SetReadDeadline(time.Now().Add(bridge.handshakeTimeout))
	reader := bufio.NewReaderSize(client.connection, 64*1024)
	line, err := readBoundedLine(reader)
	if err != nil {
		return
	}
	if bridge.remoteTools.Handle(client.connection, line, reader) {
		return
	}
	var hello struct {
		ProtocolVersion uint16           `json:"protocolVersion"`
		Channel         protocol.Channel `json:"channel"`
	}
	if decodeSingleJSON(line, &hello) != nil || hello.ProtocolVersion != protocol.ProtocolVersion || hello.Channel != protocol.RemoteToolChannel {
		if bridge.remoteCWD != nil {
			_ = bridge.remoteCWD.Handle(client.connection, line, reader)
		}
		return
	}
	return
}

func (bridge *ingressBridge) routeResponse(frame protocol.Frame) error {
	bridge.mu.Lock()
	if bridge.closed {
		bridge.mu.Unlock()
		return net.ErrClosed
	}
	if err := bridge.state.AcceptClientFrame(frame); err != nil {
		bridge.mu.Unlock()
		if errors.Is(err, protocol.ErrAbandonedResponse) {
			return nil
		}
		return err
	}
	if waiter := bridge.commentWaiters[frame.RequestID]; waiter != nil {
		delete(bridge.commentWaiters, frame.RequestID)
		bridge.mu.Unlock()
		waiter <- frame
		return nil
	}
	client := bridge.pending[frame.RequestID]
	if client == nil {
		bridge.mu.Unlock()
		return errors.New("missing remote tool owner")
	}
	delete(bridge.pending, frame.RequestID)
	bridge.mu.Unlock()
	encoded, err := protocol.EncodeFrameLine(frame)
	if err != nil {
		return err
	}
	if !client.enqueue(encoded) {
		bridge.dropClient(client)
	}
	return nil
}

func (bridge *ingressBridge) acceptClientFrame(frame protocol.Frame) error {
	bridge.mu.Lock()
	defer bridge.mu.Unlock()
	if bridge.closed {
		return net.ErrClosed
	}
	return bridge.state.AcceptClientFrame(frame)
}

func (bridge *ingressBridge) dropClient(client *ingressClient) {
	bridge.mu.Lock()
	delete(bridge.connections, client)
	for requestID, owner := range bridge.pending {
		if owner == client {
			delete(bridge.pending, requestID)
			bridge.state.AbandonRemote(requestID)
		}
	}
	bridge.mu.Unlock()
	client.shutdown()
}

func (bridge *ingressBridge) close() {
	bridge.mu.Lock()
	if bridge.closed {
		bridge.mu.Unlock()
		return
	}
	bridge.closed = true
	for id, waiter := range bridge.commentWaiters {
		bridge.state.AbandonRemote(id)
		close(waiter)
	}
	bridge.commentWaiters = map[string]chan protocol.Frame{}
	connections := make([]*ingressClient, 0, len(bridge.connections))
	for client := range bridge.connections {
		connections = append(connections, client)
		for requestID, owner := range bridge.pending {
			if owner == client {
				bridge.state.AbandonRemote(requestID)
			}
		}
	}
	bridge.connections = map[*ingressClient]bool{}
	bridge.pending = map[string]*ingressClient{}
	bridge.mu.Unlock()
	_ = bridge.entry.Invalidate()
	bridge.remoteTools.Close()
	if bridge.remoteCWD != nil {
		bridge.remoteCWD.Close()
	}
	for _, client := range connections {
		client.shutdown()
	}
	_ = bridge.entry.Unlink()
}

func (bridge *ingressBridge) configureRemoteCWD(channel string) (uint64, error) {
	if bridge.remoteCWD == nil {
		return 0, errors.New("cwd unavailable")
	}
	generation, err := bridge.remoteCWD.Configure(channel)
	if err != nil {
		return 0, err
	}
	if active := bridge.writer.invalidateCWDGenerationsBefore(generation); active != nil {
		if err := <-active; err != nil {
			return 0, err
		}
	}
	return generation, nil
}

func (bridge *ingressBridge) enqueueRemoteCWDEvent(event remotecwd.Event) bool {
	payload, err := json.Marshal(event)
	if err != nil {
		return false
	}
	random := make([]byte, 16)
	if _, err := rand.Read(random); err != nil {
		return false
	}
	frame := protocol.Frame{ProtocolVersion: protocol.ProtocolVersion, Channel: protocol.RemoteToolChannel, RequestID: "cwd-" + hex.EncodeToString(random), Sequence: 0, MessageKind: protocol.EventKind, Payload: payload}
	_, err = bridge.writer.enqueueCWD(frame, event.ConfigurationGeneration)
	return err == nil
}

func (client *ingressClient) enqueue(frame []byte) bool {
	if len(frame) == 0 || len(frame) > protocol.MaximumFrameBytes {
		return false
	}
	client.mu.Lock()
	defer client.mu.Unlock()
	select {
	case <-client.done:
		return false
	default:
	}
	if client.queuedFrames >= maximumIngressOutboundFrames || client.queuedBytes+len(frame) > maximumIngressOutboundBytes {
		return false
	}
	select {
	case client.outbound <- frame:
		client.queuedBytes += len(frame)
		client.queuedFrames++
		return true
	default:
		return false
	}
}

func (client *ingressClient) writeLoop() {
	for {
		select {
		case <-client.done:
			return
		case frame := <-client.outbound:
			_ = client.connection.SetWriteDeadline(time.Now().Add(ingressWriteDeadline))
			_, err := client.connection.Write(frame)
			client.mu.Lock()
			client.queuedBytes -= len(frame)
			client.queuedFrames--
			client.mu.Unlock()
			if err != nil {
				client.bridge.dropClient(client)
				return
			}
		}
	}
}

func (client *ingressClient) shutdown() {
	client.closeOnce.Do(func() { close(client.done); _ = client.connection.Close() })
}

func readHandshakeLine(reader io.Reader, observe func(HandshakeBufferObservation)) (*handshakeBuffer, error) {
	buffer := make([]byte, protocol.MaximumFrameBytes+1)
	handshake := &handshakeBuffer{data: buffer, initial: &buffer[0], observe: observe}
	for handshake.length < len(buffer) {
		count, err := reader.Read(buffer[handshake.length : handshake.length+1])
		if count > 0 {
			handshake.length += count
			if handshake.length > protocol.MaximumFrameBytes {
				handshake.wipe()
				return nil, errors.New("oversized frame")
			}
			if buffer[handshake.length-1] == '\n' {
				return handshake, nil
			}
		}
		if err != nil {
			empty := handshake.length == 0
			handshake.wipe()
			if errors.Is(err, io.EOF) && empty {
				return nil, io.EOF
			}
			return nil, errors.New("unterminated input")
		}
	}
	handshake.wipe()
	return nil, errors.New("oversized frame")
}

func (handshake *handshakeBuffer) line() []byte {
	return handshake.data[:handshake.length]
}

func (handshake *handshakeBuffer) wipe() bool {
	if handshake.wiped {
		return true
	}
	zeroBytes(handshake.data)
	final := &handshake.data[0]
	zero := allZero(handshake.data)
	if handshake.observe != nil {
		handshake.observe(HandshakeBufferObservation{Initial: handshake.initial, Final: final, Capacity: cap(handshake.data), EntireBufferZero: zero})
	}
	handshake.wiped = true
	return zero
}

func writeJSONLine(writer io.Writer, value any) error {
	var line bytes.Buffer
	if err := json.NewEncoder(&line).Encode(value); err != nil {
		return err
	}
	for line.Len() > 0 {
		written, err := writer.Write(line.Bytes())
		if err != nil {
			return err
		}
		if written <= 0 {
			return io.ErrShortWrite
		}
		line.Next(written)
	}
	return nil
}

func zeroBytes(data []byte) {
	for index := range data {
		data[index] = 0
	}
}

func allZero(data []byte) bool {
	for _, value := range data {
		if value != 0 {
			return false
		}
	}
	return true
}

func readBoundedLine(reader *bufio.Reader) ([]byte, error) {
	line := make([]byte, 0, 64*1024)
	for {
		fragment, err := reader.ReadSlice('\n')
		if len(line)+len(fragment) > protocol.MaximumFrameBytes {
			return nil, errors.New("oversized frame")
		}
		line = append(line, fragment...)
		if err == nil {
			return line, nil
		}
		if errors.Is(err, bufio.ErrBufferFull) {
			continue
		}
		if errors.Is(err, io.EOF) && len(line) == 0 {
			return nil, io.EOF
		}
		return nil, errors.New("unterminated input")
	}
}

func decodeSingleJSON(data []byte, value any) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		return err
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return errors.New("trailing JSON")
	}
	return nil
}

func containsAll(requested, supported []protocol.Capability) bool {
	set := map[protocol.Capability]bool{}
	for _, value := range supported {
		set[value] = true
	}
	for _, value := range requested {
		if !set[value] {
			return false
		}
	}
	return true
}

func (bridge *ingressBridge) enqueueRemoteToolSnapshot(snapshot remotetool.Snapshot) bool {
	payload, err := json.Marshal(snapshot)
	if err != nil {
		return false
	}
	random := make([]byte, 16)
	if _, err = rand.Read(random); err != nil {
		return false
	}
	frame := protocol.Frame{ProtocolVersion: protocol.ProtocolVersion, Channel: protocol.RemoteToolChannel, RequestID: "tool-snapshot-" + hex.EncodeToString(random), Sequence: 0, MessageKind: protocol.EventKind, Payload: payload}
	_, err = bridge.writer.enqueueToolSnapshot(frame)
	return err == nil
}
