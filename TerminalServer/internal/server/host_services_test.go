package server

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

func TestHostInstallationIdentity(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	a, err := newHostServices(dir, "one")
	if err != nil {
		t.Fatal(err)
	}
	b, err := newHostServices(dir, "two")
	if err != nil {
		t.Fatal(err)
	}
	if a.identity.ServerID != b.identity.ServerID || a.identity.Epoch == b.identity.Epoch {
		t.Fatal("identity lifetime")
	}
	if err := os.WriteFile(filepath.Join(dir, "installation-id"), []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := newHostServices(dir, "three"); err == nil {
		t.Fatal("corruption accepted")
	}
	if err := os.WriteFile(filepath.Join(dir, "installation-id"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if id, err := hostapi.LoadIdentity(dir); err != nil || len(id) != 32 {
		t.Fatal("empty identity not regenerated", id, err)
	}
}

func hostExchange(t *testing.T, s *server, req hostapi.Request) hostapi.Response {
	t.Helper()
	client, peer := net.Pipe()
	defer client.Close()
	go s.handle(peer)
	client.SetDeadline(time.Now().Add(10 * time.Second))
	if err := json.NewEncoder(client).Encode(request{Op: "service", Service: &req}); err != nil {
		t.Fatal(err)
	}
	var reply struct {
		Type    string
		Service hostapi.Response
	}
	if err := json.NewDecoder(client).Decode(&reply); err != nil {
		t.Fatal(err)
	}
	if reply.Type != "service" {
		t.Fatalf("unexpected reply: %+v", reply)
	}
	var b [1]byte
	if _, err := client.Read(b[:]); err == nil {
		t.Fatal("connection remained open")
	}
	return reply.Service
}

func TestStreamConnectionsAllocateNoViewer(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	s := &server{host: h}
	hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	if got := s.viewersCreated.Load(); got != 0 {
		t.Fatalf("service connection created %d viewers", got)
	}
	client, peer := net.Pipe()
	defer client.Close()
	go s.handle(peer)
	client.SetDeadline(time.Now().Add(time.Second))
	if err := json.NewEncoder(client).Encode(request{Op: "hello"}); err != nil {
		t.Fatal(err)
	}
	var reply event
	if err := json.NewDecoder(client).Decode(&reply); err != nil || reply.Type != "hello" {
		t.Fatalf("hello reply %+v: %v", reply, err)
	}
	if got := s.viewersCreated.Load(); got != 1 {
		t.Fatalf("hello connection created %d viewers, want 1", got)
	}
}

func TestHostUnattachedAndSuccessiveWaits(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	s := &server{host: h}
	info := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	if info.Error != nil || info.Identity != h.identity || len(s.terminals) != 0 {
		t.Fatalf("%+v", info)
	}
	var capabilities hostapi.Info
	if err := json.Unmarshal(info.Result, &capabilities); err != nil || !capabilities.HostDefaults {
		t.Fatalf("server.info did not advertise host defaults: %s (%v)", info.Result, err)
	}
	if capabilities.DeviceKind == "" || capabilities.DeviceKind != hostDeviceKind() {
		t.Fatalf("server.info did not advertise this host's device kind: %s", info.Result)
	}
	for i := uint64(0); i < 2; i++ {
		h.invalidate(hostapi.DomainActivity)
		payload, _ := json.Marshal(map[string]uint64{"after": i})
		response := hostExchange(t, s, hostapi.Request{Version: 1, ID: "wait", Identity: &h.identity, Method: "changes.wait", Payload: payload})
		if response.Error != nil || response.Revision != i+1 {
			t.Fatalf("%+v", response)
		}
	}
	wrong := hostapi.Identity{ServerID: h.identity.ServerID, Epoch: "old"}
	response := hostExchange(t, s, hostapi.Request{Version: 1, ID: "stale", Identity: &wrong, Method: "changes.wait", Payload: json.RawMessage(`{"after":0}`)})
	if response.Error == nil || response.Error.Code != "stale_identity" {
		t.Fatalf("%+v", response)
	}
}

type hostWaitContext struct {
	context.Context
	waiting chan struct{}
}

func (c hostWaitContext) Done() <-chan struct{} {
	select {
	case c.waiting <- struct{}{}:
	default:
	}
	return c.Context.Done()
}

func startHostWait(t *testing.T, h *hostServices, payload string) (awaitWait func(), reply <-chan hostapi.Response) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	waiting := make(chan struct{}, 1)
	replies := make(chan hostapi.Response, 1)
	done := make(chan struct{})
	t.Cleanup(func() {
		cancel()
		<-done
	})
	go func() {
		defer close(done)
		replies <- h.execute(hostWaitContext{ctx, waiting}, hostapi.Request{
			Version: 1, ID: "wait", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(payload),
		})
	}()
	return func() {
		t.Helper()
		select {
		case <-waiting:
		case r := <-replies:
			t.Fatalf("wait returned before a matching change: %+v", r)
		case <-ctx.Done():
			t.Fatal("request did not reach its wait")
		}
	}, replies
}

func requireHostWaitRevision(t *testing.T, reply hostapi.Response, revision uint64) {
	t.Helper()
	if reply.Error != nil || reply.Revision != revision || string(reply.Result) != "{}" {
		t.Fatalf("want revision %d and empty result, got %+v", revision, reply)
	}
}

func requireHostWaitToolsRevision(t *testing.T, reply hostapi.Response, revision, toolsRevision uint64) {
	t.Helper()
	want := fmt.Sprintf(`{"toolsRevision":%d}`, toolsRevision)
	if reply.Error != nil || reply.Revision != revision || string(reply.Result) != want {
		t.Fatalf("want revision %d and result %s, got %+v", revision, want, reply)
	}
}

func TestHostWaitFiltersUnrelatedWrites(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.activity.Committed = nil // exact revision counts below cover the explicit invalidations only
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["session"]}`)
	awaitWait()

	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	for i, write := range []struct{ method, payload string }{
		{"ssh.profiles.create", `{"draft":{"displayName":"Test","address":"example.invalid","identityFilePaths":[],"tags":[],"setEnv":[]}}`},
		{"activity.append", `{"id":"gui-event","producerInstance":"test-gui","occurredAt":"` + activity.Timestamp(time.Now()) + `","category":"github","eventType":"github.operation","severity":"info","status":"started","summary":"Starting","attentionState":"unread"}`},
		{"snippets.create", `{"id":"snippet","title":"Test","body":"test"}`},
	} {
		r := h.execute(owner, hostapi.Request{
			Version: 1, ID: "write", Identity: &h.identity, Method: write.method, Payload: json.RawMessage(write.payload),
		})
		if r.Error != nil || r.Revision != uint64(i+1) {
			t.Fatalf("%s: %+v", write.method, r)
		}
		awaitWait()
	}

	bootstrapSession(t, h, "wake-session")
	revision := h.currentRevision()
	if revision != 4 {
		t.Fatal(revision)
	}
	requireHostWaitRevision(t, <-reply, revision)
}

func TestHostWaitFilteredTimeoutPreservesCursor(t *testing.T) {
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.waitTimeout = 250 * time.Millisecond
	h.invalidate(hostapi.DomainActivity)
	h.invalidate(hostapi.DomainActivity)
	awaitWait, reply := startHostWait(t, h, `{"after":1,"domains":["session","unknown"]}`)
	awaitWait()
	h.invalidate(hostapi.DomainActivity)
	awaitWait()
	requireHostWaitRevision(t, <-reply, 1)
}

func TestHostWaitFilteredStorageReady(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	path := filepath.Join(dir, "server.sqlite")
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	h, err := newHostServices(dir, "epoch")
	if err != nil {
		t.Fatal(err)
	}
	if h.storage.StartupFailure() == nil {
		t.Fatal("storage unexpectedly ready")
	}
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["session"]}`)
	awaitWait()
	if err := os.Rename(path, path+".blocked"); err != nil {
		t.Fatal(err)
	}
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	status := h.execute(owner, hostapi.Request{
		Version: 1, ID: "status", Identity: &h.identity, Method: "storage.status", Payload: json.RawMessage("{}"),
	})
	if status.Error != nil {
		t.Fatalf("storage retry: %+v", status.Error)
	}
	requireHostWaitRevision(t, <-reply, 1)
}

func TestHostWaitWithoutDomainsWakesForAnyChange(t *testing.T) {
	t.Parallel()
	for _, payload := range []string{`{"after":0}`, `{"after":0,"domains":[]}`} {
		t.Run(payload, func(t *testing.T) {
			h, err := newHostServices(t.TempDir(), "epoch")
			if err != nil {
				t.Fatal(err)
			}
			awaitWait, reply := startHostWait(t, h, payload)
			awaitWait()
			revision := h.invalidate(hostapi.DomainActivity)
			requireHostWaitRevision(t, <-reply, revision)
		})
	}
}

func TestHostWaitFilteredChecksPriorChangeAndFutureCursor(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	bootstrapSession(t, h, "prior-session-change")
	revision := h.invalidate(hostapi.DomainActivity)
	s := &server{host: h}
	reply := hostExchange(t, s, hostapi.Request{
		Version: 1, ID: "prior", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":0,"domains":["session"]}`),
	})
	requireHostWaitRevision(t, reply, revision)
	reply = hostExchange(t, s, hostapi.Request{
		Version: 1, ID: "future", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":3,"domains":["session"]}`),
	})
	if reply.Error == nil || reply.Error.Code != "stale_cursor" {
		t.Fatalf("future cursor: %+v", reply)
	}
}

func TestHostCancellationAndBounds(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	r := h.execute(ctx, hostapi.Request{Version: 1, ID: "cancel", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":0}`)})
	if r.Error == nil || r.Error.Code != "cancelled" {
		t.Fatalf("%+v", r)
	}
	r = h.execute(context.Background(), hostapi.Request{Version: 1, ID: "missing", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{}`)})
	if r.Error == nil || r.Error.Code != "invalid_request" {
		t.Fatalf("%+v", r)
	}
	client, peer := net.Pipe()
	done := make(chan struct{})
	go func() { (&server{host: h}).handle(peer); close(done) }()
	json.NewEncoder(client).Encode(request{Op: "service", Service: &hostapi.Request{Version: 1, ID: "cancel", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":0}`)}})
	client.Close()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("disconnect did not cancel")
	}
}

func TestHostRejectsOversizedEnvelope(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		method string
		limit  int
	}{{"server.info", 64 << 10}, {"files.upload.append", 2 << 20}} {
		t.Run(tc.method, func(t *testing.T) {
			client, peer := net.Pipe()
			defer client.Close()
			go func() {
				defer peer.Close()
				req := &hostapi.Request{Version: 1, ID: "large", Method: tc.method}
				(&server{host: h}).serveHost(peer, bufio.NewScanner(peer), req, tc.limit+1)
			}()
			var reply struct{ Service hostapi.Response }
			if err := json.NewDecoder(client).Decode(&reply); err != nil {
				t.Fatal(err)
			}
			if reply.Service.Error == nil || reply.Service.Error.Code != "invalid_request" {
				t.Fatalf("%+v", reply)
			}
		})
	}
}

func TestHostEnvelopeValidation(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	foreign := hostapi.Identity{ServerID: "another-installation", Epoch: "epoch"}
	cases := []struct {
		req  hostapi.Request
		code string
	}{
		{hostapi.Request{Version: 2, ID: "version", Method: "server.info"}, "incompatible"},
		{hostapi.Request{Version: 1, ID: "", Method: "server.info"}, "invalid_request"},
		{hostapi.Request{Version: 1, ID: "owner", Identity: &foreign, Method: "server.info"}, "stale_identity"},
		{hostapi.Request{Version: 1, ID: "missing", Method: "changes.wait"}, "stale_identity"},
		{hostapi.Request{Version: 1, ID: "future", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":1}`)}, "stale_cursor"},
	}
	for _, test := range cases {
		r := hostExchange(t, &server{host: h}, test.req)
		if r.Error == nil || r.Error.Code != test.code || r.ID != test.req.ID {
			t.Fatalf("%+v", r)
		}
	}
}

func TestHostCannotSwitchExistingTerminalProtocolConnection(t *testing.T) {
	t.Parallel()
	client, peer := net.Pipe()
	defer client.Close()
	s := &server{id: "terminal-epoch"}
	go s.handle(peer)
	client.SetDeadline(time.Now().Add(time.Second))
	encoder, decoder := json.NewEncoder(client), json.NewDecoder(client)
	if err := encoder.Encode(request{Op: "hello"}); err != nil {
		t.Fatal(err)
	}
	var hello event
	if err := decoder.Decode(&hello); err != nil {
		t.Fatal(err)
	}
	if hello.Type != "hello" || hello.ServerID != s.id || hello.ProtocolVersion != hostapi.TerminalProtocolVersion || hello.ServerVersion != hostapi.ServerVersion {
		t.Fatalf("%+v", hello)
	}
	if err := encoder.Encode(request{Op: "service", Service: &hostapi.Request{Version: 1, ID: "late", Method: "server.info"}}); err != nil {
		t.Fatal(err)
	}
	var reply event
	if err := decoder.Decode(&reply); err != nil {
		t.Fatal(err)
	}
	if reply.Type != "error" || reply.Message != "service requires a fresh connection" {
		t.Fatalf("%+v", reply)
	}
}

func TestHandlerPanicClosesOnlyThatConnection(t *testing.T) {
	recoverHandlerPanics = true
	t.Cleanup(func() { recoverHandlerPanics = false })
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	s := &server{host: h}
	healthy := h.activity
	h.activity = nil
	client, peer := net.Pipe()
	defer client.Close()
	done := make(chan struct{})
	go func() { s.handle(peer); close(done) }()
	client.SetDeadline(time.Now().Add(time.Second))
	json.NewEncoder(client).Encode(request{Op: "service", Service: &hostapi.Request{Version: 1, ID: "panic", Identity: &h.identity, Method: "activity.health", Payload: json.RawMessage(`{}`)}})
	if _, err := bufio.NewReader(client).ReadByte(); err == nil {
		t.Fatal("panicking request replied")
	}
	<-done
	h.activity = healthy
	if r := hostExchange(t, s, hostapi.Request{Version: 1, ID: "after", Method: "server.info"}); r.Error != nil {
		t.Fatalf("%+v", r)
	}
}

// The tools domain has its own counter: it wakes a tools waiter, never moves the host revision,
// and stays silent for waiters that did not ask for it.
func TestHostWaitWakesOnToolsWithoutMovingHostRevision(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	toolsOnly, toolsReply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0}`)
	toolsOnly()
	sessionOnly, sessionReply := startHostWait(t, h, `{"after":0,"domains":["session"]}`)
	sessionOnly()

	h.notifyToolsChanged("terminal")
	select {
	case r := <-toolsReply:
		requireHostWaitToolsRevision(t, r, 0, 1)
	case <-time.After(2 * time.Second):
		t.Fatal("tools change did not wake the tools waiter")
	}
	select {
	case r := <-sessionReply:
		t.Fatalf("tools change woke a session waiter: %+v", r)
	case <-time.After(50 * time.Millisecond):
	}
	if h.currentRevision() != 0 {
		t.Fatal("tools change moved the host revision")
	}

	// A change that landed between the client's tools.read and its wait is not lost.
	_, staleReply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0}`)
	select {
	case r := <-staleReply:
		requireHostWaitToolsRevision(t, r, 0, 1)
	case <-time.After(2 * time.Second):
		t.Fatal("a tools change before the wait was missed")
	}
}

// A timed-out tools wait reports the unchanged tools revision, so the client can tell it from a
// tools wake and skip the read.
func TestHostWaitToolsTimeoutReportsUnchangedToolsRevision(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.waitTimeout = 20 * time.Millisecond
	h.notifyToolsChanged("terminal")
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":1}`)
	awaitWait()
	requireHostWaitToolsRevision(t, <-reply, 0, 1)
}

func TestHostWaitToolsWakeReportsNewToolsRevision(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0}`)
	awaitWait()
	h.notifyToolsChanged("terminal")
	requireHostWaitToolsRevision(t, <-reply, 0, 1)
}

// A tools change in one terminal must not wake a waiter bound to another.
func TestHostWaitToolsChangeInAnotherTerminalDoesNotWake(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0,"toolsTerminalID":"y"}`)
	awaitWait()
	h.notifyToolsChanged("x")
	select {
	case r := <-reply:
		t.Fatalf("a change in another terminal woke the waiter: %+v", r)
	case <-time.After(50 * time.Millisecond):
	}
	h.notifyToolsChanged("y")
	select {
	case r := <-reply:
		requireHostWaitToolsRevision(t, r, 0, 2)
	case <-time.After(2 * time.Second):
		t.Fatal("a change in the waited terminal did not wake the waiter")
	}

	// A change that landed between the client's tools.read and its wait is not lost.
	_, staleReply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0,"toolsTerminalID":"y"}`)
	select {
	case r := <-staleReply:
		requireHostWaitToolsRevision(t, r, 0, 2)
	case <-time.After(2 * time.Second):
		t.Fatal("a change in the waited terminal before the wait was missed")
	}
}

// A timeout must look unchanged to the client even when another terminal moved the counter.
func TestHostWaitToolsTimeoutForATerminalEchoesToolsAfter(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.waitTimeout = 20 * time.Millisecond
	h.notifyToolsChanged("x")
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0,"toolsTerminalID":"y"}`)
	awaitWait()
	requireHostWaitToolsRevision(t, <-reply, 0, 0)
}

func TestHostWaitToolsRejectsInvalidTerminalID(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{`""`, `"a\nb"`} {
		_, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsAfter":0,"toolsTerminalID":`+id+`}`)
		if r := <-reply; r.Error == nil || r.Error.Code != "invalid_request" {
			t.Fatalf("terminal ID %s: want invalid_request, got %+v", id, r)
		}
	}
}

func TestHostWaitToolsTerminalsReportsChangedTerminals(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	h.waitTimeout = 2 * time.Second
	h.notifyToolsChanged("x")
	// A change before the wait is not lost, and only listed terminals past their cursor count.
	_, reply := startHostWait(t, h, `{"after":0,"domains":["tools"],"toolsTerminals":[{"terminalID":"x","after":0},{"terminalID":"y","after":0},{"terminalID":"z","after":1}]}`)
	if r := <-reply; r.Error != nil || string(r.Result) != `{"toolsTerminalIDs":["x"]}` {
		t.Fatalf("got %+v (%s)", r, r.Result)
	}

	// A wake from another requested domain reports no terminal.
	awaitWait, reply := startHostWait(t, h, `{"after":0,"domains":["tools","storage"],"toolsTerminals":[{"terminalID":"y","after":0}]}`)
	awaitWait()
	h.invalidate(hostapi.DomainStorage)
	if r := <-reply; r.Error != nil || r.Revision != 1 || string(r.Result) != `{"toolsTerminalIDs":[]}` {
		t.Fatalf("got %+v (%s)", r, r.Result)
	}
}

func TestHostWaitToolsTerminalsRejectsInvalidRequests(t *testing.T) {
	t.Parallel()
	h, err := newHostServices(t.TempDir(), "epoch")
	if err != nil {
		t.Fatal(err)
	}
	tooMany := strings.TrimSuffix(strings.Repeat(`{"terminalID":"x","after":0},`, maxToolsTerminals+1), ",")
	for name, tail := range map[string]string{
		"empty":            `"domains":["tools"],"toolsTerminals":[]`,
		"with toolsAfter":  `"domains":["tools"],"toolsAfter":0,"toolsTerminals":[{"terminalID":"x","after":0}]`,
		"with terminal ID": `"domains":["tools"],"toolsTerminalID":"x","toolsTerminals":[{"terminalID":"x","after":0}]`,
		"empty ID":         `"domains":["tools"],"toolsTerminals":[{"terminalID":"","after":0}]`,
		"bad ID":           `"domains":["tools"],"toolsTerminals":[{"terminalID":"a\nb","after":0}]`,
		"missing after":    `"domains":["tools"],"toolsTerminals":[{"terminalID":"x"}]`,
		"without tools":    `"domains":["storage"],"toolsTerminals":[{"terminalID":"x","after":0}]`,
		"too many":         `"domains":["tools"],"toolsTerminals":[` + tooMany + `]`,
	} {
		_, reply := startHostWait(t, h, `{"after":0,`+tail+`}`)
		if r := <-reply; r.Error == nil || r.Error.Code != "invalid_request" {
			t.Fatalf("%s: want invalid_request, got %+v", name, r)
		}
	}
}
