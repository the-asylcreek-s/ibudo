package remoteservers

import (
	"bufio"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
	"ibudo-terminal-server/internal/sshprofile"
)

var testViewer = network.Peer{ID: strings.Repeat("a", 32), Name: "book", DeviceKind: "laptop"}

// testRelay passes TCP on to a server. Gone silent it drops everything, as a black hole does.
type testRelay struct {
	address  string
	silent   atomic.Bool
	accepted atomic.Int32
	mu       sync.Mutex
	refusing bool
	conns    []net.Conn
}

// refuse ends every connection and each new one, until accept.
func (r *testRelay) refuse() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.refusing = true
	for _, conn := range r.conns {
		_ = conn.Close()
	}
	r.conns = nil
}

func (r *testRelay) accept() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.refusing = false
}

// keep tracks the two ends of a connection, unless the relay refuses them.
func (r *testRelay) keep(client, server net.Conn) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.refusing {
		_ = client.Close()
		_ = server.Close()
		return false
	}
	r.conns = append(r.conns, client, server)
	return true
}

func startTestRelay(t *testing.T, target string) *testRelay {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	relay := &testRelay{address: listener.Addr().String()}
	var accepting, passing sync.WaitGroup
	t.Cleanup(func() {
		_ = listener.Close()
		accepting.Wait()
		relay.refuse()
		passing.Wait()
	})
	pass := func(to, from net.Conn) {
		defer to.Close()
		defer from.Close()
		buffer := make([]byte, 32<<10)
		for {
			n, err := from.Read(buffer)
			if err != nil {
				return
			}
			if !relay.silent.Load() {
				if _, err := to.Write(buffer[:n]); err != nil {
					return
				}
			}
		}
	}
	accepting.Go(func() {
		for {
			client, err := listener.Accept()
			if err != nil {
				return
			}
			relay.accepted.Add(1)
			server, err := net.Dial("tcp", target)
			if err != nil {
				_ = client.Close()
				continue
			}
			if !relay.keep(client, server) {
				continue
			}
			passing.Go(func() { pass(server, client) })
			passing.Go(func() { pass(client, server) })
		}
	})
	return relay
}

// testMac is another Mac: a real network server that answers as a host server does.
type testMac struct {
	server  *network.Server
	relay   *testRelay
	frames  atomic.Pointer[remoteProbeFrames]
	serving atomic.Int32  // streams it has not finished with
	reply   string        // what an open stream is told first, "remote" if empty
	hold    chan struct{} // if set, nothing is answered until it is closed
	// provision answers network.provision, which only an SSH stand-in is asked.
	provision func(network.Peer) (network.Provisioned, error)
}

func newTestMac(t *testing.T) *testMac {
	t.Helper()
	mac := &testMac{}
	frames := goodRemoteProbeFrames()
	mac.frames.Store(&frames)
	self := network.Peer{ID: testRemoteInstallation, Name: "mini", DeviceKind: "mini"}
	mac.server = network.Open(t.TempDir(), "127.0.0.1:0", self, mac.serve, func() {})
	t.Cleanup(mac.server.Close)
	if err := mac.server.SetEnabled(true); err != nil {
		t.Fatal(err)
	}
	status, err := mac.server.Status()
	if err != nil || !status.Listening {
		t.Fatal(status, err)
	}
	mac.relay = startTestRelay(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(status.Port)))
	return mac
}

func (m *testMac) serve(conn net.Conn) {
	m.serving.Add(1)
	defer m.serving.Add(-1)
	if m.hold != nil {
		<-m.hold
	}
	reader := bufio.NewReader(conn)
	line, err := reader.ReadString('\n')
	if line == helloLine {
		_, _ = io.WriteString(conn, m.frames.Load().hello)
		line, err = reader.ReadString('\n')
	}
	switch {
	case err != nil:
	case strings.Contains(line, `"method":"server.info"`):
		_, _ = io.WriteString(conn, m.frames.Load().info)
	case strings.Contains(line, `"method":"network.provision"`):
		m.answerProvision(conn, line)
	default:
		// Any other request stays open and is echoed until the other side ends it.
		_, _ = io.WriteString(conn, cmp.Or(m.reply, "remote")+"\n")
		_, _ = io.Copy(conn, reader)
	}
}

// answerProvision refuses a request without this server run's identity, as a server does.
func (m *testMac) answerProvision(conn net.Conn, line string) {
	var request struct{ Service hostapi.Request }
	var peer network.Peer
	identity := hostapi.Identity{ServerID: testRemoteInstallation, Epoch: testRemoteEpoch}
	response := hostapi.Response{Error: &hostapi.Error{Code: "stale_identity"}}
	if json.Unmarshal([]byte(line), &request) == nil && request.Service.Identity != nil &&
		*request.Service.Identity == identity && json.Unmarshal(request.Service.Payload, &peer) == nil {
		reply, err := m.provision(peer)
		if err != nil {
			response.Error = &hostapi.Error{Code: err.Error()}
		} else {
			response.Error = nil
			response.Result, _ = json.Marshal(reply)
		}
	}
	_ = json.NewEncoder(conn).Encode(map[string]any{"type": "service", "service": response})
}

func (m *testMac) code(t *testing.T) string {
	t.Helper()
	code, _, err := m.server.StartPairing()
	if err != nil {
		t.Fatal(err)
	}
	return code
}

// pair pairs testViewer with the Mac and returns what would be saved for it.
func (m *testMac) pair(t *testing.T) (SavedServer, string) {
	t.Helper()
	conn, err := net.Dial("tcp", m.relay.address)
	if err != nil {
		t.Fatal(err)
	}
	paired, err := network.Pair(t.Context(), conn, m.code(t), testViewer)
	if err != nil {
		t.Fatal(err)
	}
	host, port, _ := net.SplitHostPort(m.relay.address)
	number, err := strconv.ParseUint(port, 10, 16)
	if err != nil {
		t.Fatal(err)
	}
	return SavedServer{
		ID: "1E21EFD0-BB80-49F4-998A-C24B4CCE2179", DisplayName: "Mini", InstallationID: testRemoteInstallation,
		Network: &SavedNetwork{Key: paired.Key, Port: uint16(number), Addresses: []hostapi.NetworkAddress{{Address: host, Kind: "lan"}}},
	}, paired.Secret
}

// savedDirect writes a registry directory with one network server and its secret.
func savedDirect(t *testing.T, row SavedServer, secret string) string {
	t.Helper()
	dir := t.TempDir()
	if err := Save(filepath.Join(dir, "remote-servers.json"), []SavedServer{row}); err != nil {
		t.Fatal(err)
	}
	if err := saveKeys(filepath.Join(dir, keysName), map[string]string{row.InstallationID: secret}); err != nil {
		t.Fatal(err)
	}
	return dir
}

func directRegistry(t *testing.T, dir string, connect remoteServerConnect) *Registry {
	t.Helper()
	registry := newRegistry(dir, testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, connect, func() bool { return true })
	t.Cleanup(registry.Close)
	return registry
}

// waitForRow waits until the first row has this status and, unless code is "", this reason.
func waitForRow(t *testing.T, registry *Registry, status, code string) Row {
	t.Helper()
	var row Row
	eventually(t, func() bool {
		rows, _ := registry.List()
		if len(rows) == 0 {
			return false
		}
		row = rows[0]
		return row.Status == status && (code == "" || row.Reason != nil && row.Reason.Code == code)
	})
	return row
}

func openRemoteStream(t *testing.T, row Row) (*net.UnixConn, *bufio.Reader) {
	t.Helper()
	return dialTestFront(t, row.Endpoint.SocketPath, `{"op":"service","service":{"method":"changes.wait"}}`+"\n")
}

// reachFor opens a stream, which is what finds a lost link. A ready channel that was still on
// its way may have found it first, and then the socket is already gone.
func reachFor(t *testing.T, row Row) {
	t.Helper()
	conn, err := net.Dial("unix", row.Endpoint.SocketPath)
	if err != nil {
		return
	}
	t.Cleanup(func() { _ = conn.Close() })
	_, _ = io.WriteString(conn, `{"op":"service","service":{"method":"changes.wait"}}`+"\n")
}

// fakeSSHLink stands for an SSH connection that works and never ends.
func fakeSSHLink(installation string, closed func()) *Link {
	info := Probe{InstallationID: installation, Epoch: testRemoteEpoch}
	return &Link{
		Info: info, SocketPath: "/tmp/fake", Exited: make(chan struct{}),
		probe: func(context.Context) (Probe, string) { return info, "" }, Close: closed,
	}
}

func TestRemoteServersConnectOverTheNetwork(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	registry := directRegistry(t, savedDirect(t, saved, secret), nil)

	row := waitForRow(t, registry, "connected", "")
	if row.Route != "lan" || row.Hostname != "fixture" {
		t.Fatalf("row: %+v", row)
	}
	_, reader := openRemoteStream(t, row)
	expectLine(t, reader, "remote\n")
	rows, _ := registry.List()
	if data, err := json.Marshal(rows); err != nil || strings.Contains(string(data), secret) {
		t.Fatalf("list: %s, %v", data, err)
	}
}

func TestRemoteServersNoticeALostNetworkWhenAStreamOpens(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	registry := directRegistry(t, savedDirect(t, saved, secret), nil)
	row := waitForRow(t, registry, "connected", "")
	// With every ready channel up, nothing but the stream finds out.
	eventually(t, func() bool { return mac.serving.Load() >= 2*readyChannels })

	if err := mac.server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	reachFor(t, row)
	// Well before the next health check is due.
	waitForRow(t, registry, "offline", "connection_lost")
}

func TestRemoteServersStopWhenRemovedFromTheOtherMac(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	registry := directRegistry(t, savedDirect(t, saved, secret), nil)
	row := waitForRow(t, registry, "connected", "")

	if err := mac.server.RemoveDevice(testViewer.ID); err != nil {
		t.Fatal(err)
	}
	reachFor(t, row)
	waitForRow(t, registry, "offline", "not_paired")
}

func TestRemoteServersWaitForTheUserWhenNotPaired(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, _ := mac.pair(t)
	paired := mac.relay.accepted.Load()
	registry := newRegistry(savedDirect(t, saved, "an old secret"), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, func(r *Registry) { r.timing.firstRetry = 10 * time.Millisecond })
	t.Cleanup(registry.Close)
	waitForRow(t, registry, "offline", "not_paired")

	registry.Kick()
	// Longer than the wait before the first retry after any other failure.
	time.Sleep(50 * time.Millisecond)
	if got := mac.relay.accepted.Load() - paired; got != 1 {
		t.Fatalf("dials = %d, want 1", got)
	}
	if code := registry.Retry(saved.ID); code != "" {
		t.Fatal(code)
	}
	eventually(t, func() bool { return mac.relay.accepted.Load()-paired == 2 })
}

func TestRemoteServersRemoveDoesNotWaitForASilentNetwork(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	dir := savedDirect(t, saved, secret)
	registry := directRegistry(t, dir, nil)
	_, reader := openRemoteStream(t, waitForRow(t, registry, "connected", ""))
	expectLine(t, reader, "remote\n")

	mac.relay.silent.Store(true)
	started := time.Now()
	if code := registry.Remove(saved.ID); code != "" {
		t.Fatal(code)
	}
	if elapsed := time.Since(started); elapsed > time.Second {
		t.Fatalf("Remove took %s", elapsed)
	}
	if _, err := reader.ReadByte(); err != io.EOF {
		t.Fatalf("the open stream: %v", err)
	}
	if keys := loadKeys(filepath.Join(dir, keysName)); len(keys) != 0 {
		t.Fatalf("secrets left behind: %d", len(keys))
	}
}

// Not parallel: it counts the goroutines and open files of this process.
func TestRemoteServersNetworkLinkLeavesNothingBehind(t *testing.T) {
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	dir := savedDirect(t, saved, secret)
	count := func() (int, int) {
		files, err := os.ReadDir("/dev/fd")
		if err != nil {
			t.Fatal(err)
		}
		return runtime.NumGoroutine(), len(files)
	}
	eventually(t, func() bool { return mac.serving.Load() == 0 })
	goroutines, files := count()

	registry := directRegistry(t, dir, nil)
	row := waitForRow(t, registry, "connected", "")
	app, reader := openRemoteStream(t, row)
	expectLine(t, reader, "remote\n")
	// Every ready channel, and the open stream.
	eventually(t, func() bool { return mac.serving.Load() > 2*readyChannels })
	registry.Close()
	_ = app.Close()

	eventually(t, func() bool {
		goroutinesNow, filesNow := count()
		return mac.serving.Load() == 0 && goroutinesNow <= goroutines && filesNow <= files
	})
	if _, err := os.Stat(filepath.Dir(row.Endpoint.SocketPath)); !os.IsNotExist(err) {
		t.Fatalf("forward directory still exists: %v", err)
	}
}

func TestRemoteServersTryTheNetworkBeforeSSH(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	saved.ProfileID = testRemoteProfileID
	var sshCalls atomic.Int32
	connect := func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		sshCalls.Add(1)
		return fakeSSHLink(testRemoteInstallation, func() {}), Failure{}
	}

	missing := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil,
		func(context.Context, string) (sshprofile.Profile, string) {
			return sshprofile.Profile{}, "profile_missing"
		},
		connect, func() bool { return true })
	t.Cleanup(missing.Close)
	if row := waitForRow(t, missing, "connected", ""); row.Route != "lan" || sshCalls.Load() != 0 {
		t.Fatalf("with the network up: %+v, %d SSH calls", row, sshCalls.Load())
	}
	missing.Close()

	if err := mac.server.SetEnabled(false); err != nil {
		t.Fatal(err)
	}
	registry := directRegistry(t, savedDirect(t, saved, secret), connect)
	if row := waitForRow(t, registry, "connected", ""); row.Route != "ssh" || row.ProfileLabel != "Mini" {
		t.Fatalf("with the network down: %+v", row)
	}
}

func TestRemoteServersSurviveABrokenKeysFile(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	overNetwork, _ := mac.pair(t)
	overSSH := SavedServer{
		ID: "2E21EFD0-BB80-49F4-998A-C24B4CCE2179", ProfileID: testRemoteProfileID,
		DisplayName: "Studio", InstallationID: strings.Repeat("3", 32),
	}
	dir := t.TempDir()
	if err := Save(filepath.Join(dir, "remote-servers.json"), []SavedServer{overNetwork, overSSH}); err != nil {
		t.Fatal(err)
	}
	keys := filepath.Join(dir, keysName)
	if err := os.WriteFile(keys, []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	paired := mac.relay.accepted.Load()
	registry := directRegistry(t, dir, func(context.Context, sshprofile.Profile, string) (*Link, Failure) {
		return fakeSSHLink(overSSH.InstallationID, func() {}), Failure{}
	})

	waitForRow(t, registry, "offline", "not_paired")
	eventually(t, func() bool {
		rows, _ := registry.List()
		return rows[1].Status == "connected"
	})
	if code := registry.Remove(overSSH.ID); code != "" {
		t.Fatal(code)
	}
	if data, err := os.ReadFile(keys); err != nil || string(data) != "{" || mac.relay.accepted.Load() != paired {
		t.Fatalf("keys file %q, %v; dials %d", data, err, mac.relay.accepted.Load()-paired)
	}
}

// Over the network the dial is the slow part, which a busy link can outlast.
func TestProbeLinkTakesASlowDialWhileDataArrivesAsAlive(t *testing.T) {
	t.Parallel()
	pinned := Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch}
	var received atomic.Uint64
	dial := func(ctx context.Context) (channelConn, error) {
		received.Add(1)
		<-ctx.Done()
		return nil, errors.New("no answer")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Millisecond)
	defer cancel()
	if info, code := probeLink(ctx, dial, func() string { return "" }, &received, pinned); code != "" || info != pinned {
		t.Fatalf("probe = %+v %q", info, code)
	}
}
