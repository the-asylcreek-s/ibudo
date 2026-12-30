package remoteservers

import (
	"bufio"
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
	forgot   atomic.Int32 // how often forget was called
	muted    atomic.Int32 // how often mute was called
	accepted atomic.Int32
	open     atomic.Int32 // connections the client has not ended
	delay    atomic.Int64 // before passing on what arrives, in nanoseconds
	spoil    atomic.Int32 // what becomes of the next connection
	brief    atomic.Bool  // for twoWays: refuses as soon as a link through it has been made
	mu       sync.Mutex
	refusing bool
	conns    []net.Conn
}

const (
	spoilClosed = iota + 1
	spoilStalled
)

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

// forget ends each connection made so far once something is sent on it, as a Mac does with those
// it dropped while the other one slept.
func (r *testRelay) forget() { r.forgot.Add(1) }

// shut refuses each new connection and keeps those there are.
func (r *testRelay) shut() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.refusing = true
}

// mute drops everything on each connection made so far, its end too. New ones work.
func (r *testRelay) mute() { r.muted.Add(1) }

// settle waits until so many connections stay open, and returns how many do. Those of a check
// come and go.
func (r *testRelay) settle(t *testing.T, least, most int32) int32 {
	t.Helper()
	open, steady := int32(0), 0
	eventually(t, func() bool {
		now := r.open.Load()
		if steady++; now != open || now < least || now > most {
			open, steady = now, 0
		}
		return steady == 20
	})
	return open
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
	pass := func(to, from net.Conn, made, muted int32) {
		defer from.Close()
		defer func() {
			if relay.muted.Load() == muted {
				_ = to.Close()
			}
		}()
		buffer := make([]byte, 32<<10)
		for {
			n, err := from.Read(buffer)
			if err != nil || relay.forgot.Load() != made {
				return
			}
			time.Sleep(time.Duration(relay.delay.Load()))
			if !relay.silent.Load() && relay.muted.Load() == muted {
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
			relay.open.Add(1)
			relay.accepted.Add(1)
			server, err := net.Dial("tcp", target)
			if err != nil {
				_ = client.Close()
				relay.open.Add(-1)
				continue
			}
			if !relay.keep(client, server) {
				relay.open.Add(-1)
				continue
			}
			switch relay.spoil.Swap(0) {
			case spoilClosed:
				_ = client.Close()
			case spoilStalled:
				passing.Go(func() {
					_, _ = io.Copy(io.Discard, client)
					relay.open.Add(-1)
				})
				continue
			}
			made, muted := relay.forgot.Load(), relay.muted.Load()
			passing.Go(func() {
				pass(server, client, made, muted)
				relay.open.Add(-1)
			})
			passing.Go(func() { pass(client, server, made, muted) })
		}
	})
	return relay
}

// testMac is another Mac: a real network server that answers as a host server does.
type testMac struct {
	server  *network.Server
	relay   *testRelay
	frames  atomic.Pointer[remoteProbeFrames]
	serving atomic.Int32 // streams it has not finished with
	// Until it closes, the server reads nothing more on a terminal's stream.
	deaf atomic.Pointer[chan struct{}]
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
	status := mac.server.Status()
	if !status.Listening {
		t.Fatal(status)
	}
	mac.relay = startTestRelay(t, net.JoinHostPort("127.0.0.1", strconv.Itoa(status.Port)))
	return mac
}

func (m *testMac) serve(conn net.Conn) {
	m.serving.Add(1)
	defer m.serving.Add(-1)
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
	default:
		// Any other request stays open and is echoed until the other side ends it.
		_, _ = io.WriteString(conn, "remote\n")
		if deaf := m.deaf.Load(); deaf != nil && strings.Contains(line, `"attach"`) {
			<-*deaf
		}
		_, _ = io.Copy(conn, reader)
	}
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

func TestRemoteServersLabelAnAddressBehindAVPN(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	registry := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil, testRemoteProfile, nil,
		func() bool { return true }, func(r *Registry) { r.tunnelled = func(address string) bool { return address == "127.0.0.1" } })
	t.Cleanup(registry.Close)
	if row := waitForRow(t, registry, "connected", ""); row.Route != "vpn" {
		t.Fatalf("row: %+v", row)
	}
}

func TestRemoteServersNoticeALostNetworkWhenAStreamOpens(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	registry := directRegistry(t, savedDirect(t, saved, secret), nil)
	row := waitForRow(t, registry, "connected", "")
	// With the sentinel and every ready channel up, nothing but the stream finds out.
	eventually(t, func() bool { return mac.serving.Load() >= 2*fewChannels+1 })

	mac.relay.shut()
	reachFor(t, row)
	// Well before the next health check is due.
	waitForRow(t, registry, "offline", "connection_lost")
}

// shortRace brings the race and the check after unanswered input forward. A much shorter slowLAN
// could race the new link too on a loaded Mac.
func shortRace(r *Registry) {
	r.timing.slowLAN, r.timing.quiet, r.timing.firstRetry = 200*time.Millisecond, 50*time.Millisecond, 10*time.Millisecond
}

func openAttachStream(t *testing.T, mac *testMac, row Row) (*net.UnixConn, *bufio.Reader) {
	t.Helper()
	app, reader := dialTestFront(t, row.Endpoint.SocketPath, helloLine)
	expectLine(t, reader, mac.frames.Load().hello)
	if _, err := io.WriteString(app, `{"op":"attach"}`+"\n"); err != nil {
		t.Fatal(err)
	}
	expectLine(t, reader, "remote\n")
	return app, reader
}

func TestRemoteServersReplaceConnectionsThatDied(t *testing.T) {
	t.Parallel()
	const forgotten = "forgotten, then a kick"
	type death func(*testing.T, *testMac, *Registry, Row, *net.UnixConn)
	for name, die := range map[string]death{
		// As after a sleep: the other Mac ends a connection once something is sent on it.
		forgotten: func(_ *testing.T, mac *testMac, registry *Registry, _ Row, _ *net.UnixConn) {
			mac.relay.forget()
			registry.Kick()
		},
		"silent, then a kick": func(_ *testing.T, mac *testMac, registry *Registry, _ Row, _ *net.UnixConn) {
			mac.relay.mute()
			registry.Kick()
		},
		"silent, then typing": func(_ *testing.T, mac *testMac, _ *Registry, _ Row, app *net.UnixConn) {
			mac.relay.mute()
			_, _ = io.WriteString(app, "typed\n")
		},
		// The app's requests use up the dead ready channels, and live ones replace them.
		"silent with new ready channels, then typing": func(t *testing.T, mac *testMac, _ *Registry, row Row, app *net.UnixConn) {
			mac.relay.mute()
			serving := mac.serving.Load()
			for range fewChannels {
				openRemoteStream(t, row)
			}
			eventually(t, func() bool { return mac.serving.Load() >= serving+fewChannels })
			_, _ = io.WriteString(app, "typed\n")
		},
		// What newer connections deliver says nothing of the old ones.
		"silent with new ready channels, then a request during the check": func(t *testing.T, mac *testMac, registry *Registry, row Row, _ *net.UnixConn) {
			mac.relay.mute()
			serving := mac.serving.Load()
			for range fewChannels {
				openRemoteStream(t, row)
			}
			eventually(t, func() bool { return mac.serving.Load() >= serving+fewChannels })
			accepted := mac.relay.accepted.Load()
			registry.Kick()
			eventually(t, func() bool { return mac.relay.accepted.Load() > accepted })
			_, reader := openRemoteStream(t, row)
			expectLine(t, reader, "remote\n")
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			mac := newTestMac(t)
			saved, secret := mac.pair(t)
			registry := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil,
				testRemoteProfile, nil, func() bool { return true }, shortRace, func(r *Registry) {
					if name == forgotten {
						// Only the failed check can then race, so it has to fail at once.
						r.timing.slowLAN = time.Hour
					}
				})
			t.Cleanup(registry.Close)
			before := waitForRow(t, registry, "connected", "")
			// The sentinel and every ready channel. A stream that found none would open its own.
			eventually(t, func() bool { return mac.serving.Load() >= 2*fewChannels+1 })
			app, attached := openAttachStream(t, mac, before)
			// A stream that has only greeted waits for its request.
			_, greeted := dialTestFront(t, before.Endpoint.SocketPath, helloLine)
			expectLine(t, greeted, mac.frames.Load().hello)
			// Both streams, the sentinel and every ready channel.
			eventually(t, func() bool { return mac.serving.Load() >= 2*fewChannels+3 })

			die(t, mac, registry, before, app)
			for stream, reader := range map[string]*bufio.Reader{"attached": attached, "greeted": greeted} {
				if _, err := reader.ReadByte(); err != io.EOF {
					t.Fatalf("the %s stream: %v", stream, err)
				}
			}
			row := waitForRow(t, registry, "connected", "")
			if *row.Endpoint != *before.Endpoint {
				t.Fatalf("the endpoint changed: %+v, %+v", before.Endpoint, row.Endpoint)
			}
			openAttachStream(t, mac, row)
			if registry.avoiding(registry.entries[0], "127.0.0.1") {
				t.Fatal("avoided the address that works")
			}
		})
	}
}

// The sentinel answers, so the open connections are fine, whatever became of the new one.
func TestRemoteServersKeepALinkWhenOnlyTheCheckFails(t *testing.T) {
	t.Parallel()
	for name, spoil := range map[string]int32{"closed": spoilClosed, "stalled": spoilStalled} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			mac := newTestMac(t)
			saved, secret := mac.pair(t)
			registry := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil,
				testRemoteProfile, nil, func() bool { return true }, shortRace)
			t.Cleanup(registry.Close)
			app, reader := openAttachStream(t, mac, waitForRow(t, registry, "connected", ""))
			// The stream, the sentinel and every ready channel.
			open := mac.relay.settle(t, 2*fewChannels+2, 2*manyChannels)

			accepted := mac.relay.accepted.Load()
			// The answer comes after a closed connection has already failed the check.
			mac.relay.delay.Store(int64(20 * time.Millisecond))
			mac.relay.spoil.Store(spoil)
			registry.Kick()
			eventually(t, func() bool { return mac.relay.accepted.Load() >= accepted+2 })
			// Those of the check and of the race end.
			mac.relay.settle(t, open, open)
			echo(t, app, reader, "typed")
			waitForRow(t, registry, "connected", "")
		})
	}
}

// As during a large paste. The connection that types is not one to ask whether the link is alive.
func TestRemoteServersKeepAStreamThatIsNotBeingRead(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	resume := make(chan struct{})
	read := sync.OnceFunc(func() { close(resume) })
	t.Cleanup(read)
	mac.deaf.Store(&resume)
	saved, secret := mac.pair(t)
	registry := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil,
		testRemoteProfile, nil, func() bool { return true }, shortRace)
	t.Cleanup(registry.Close)
	row := waitForRow(t, registry, "connected", "")
	eventually(t, func() bool { return mac.serving.Load() >= 2*fewChannels+1 })
	app, reader := openAttachStream(t, mac, row)

	// The second check can only begin once the first has passed.
	for range 2 {
		checked := mac.relay.accepted.Load() + 2
		if _, err := io.WriteString(app, "typed\n"); err != nil {
			t.Fatal(err)
		}
		eventually(t, func() bool { return mac.relay.accepted.Load() >= checked })
	}
	read()
	expectLine(t, reader, "typed\n")
	expectLine(t, reader, "typed\n")
}

func TestRemoteServersStartAgainWhenARaceFindsAnotherRun(t *testing.T) {
	t.Parallel()
	mac := newTestMac(t)
	saved, secret := mac.pair(t)
	registry := newRegistry(savedDirect(t, saved, secret), testViewer.ID, func() uint64 { return 0 }, nil,
		testRemoteProfile, nil, func() bool { return true }, shortRace)
	t.Cleanup(registry.Close)
	before := waitForRow(t, registry, "connected", "")
	eventually(t, func() bool { return mac.serving.Load() >= 2*fewChannels })

	epoch := strings.Repeat("e", 32)
	frames := goodRemoteProbeFrames()
	frames.hello = strings.ReplaceAll(frames.hello, testRemoteEpoch, epoch)
	frames.info = strings.ReplaceAll(frames.info, testRemoteEpoch, epoch)
	mac.frames.Store(&frames)
	mac.relay.mute()
	registry.Kick()
	var row Row
	eventually(t, func() bool {
		row = waitForRow(t, registry, "connected", "")
		return row.Endpoint.Epoch == epoch
	})
	if row.Endpoint.SocketPath == before.Endpoint.SocketPath {
		t.Fatal("the app cannot tell that it has to reload")
	}
}

func TestRemoteServersStopWhenRemovedFromTheOtherMac(t *testing.T) {
	t.Parallel()
	// Nothing is opened or typed. Either the sentinel sees its connection end, or a kick finds out
	// without waiting for it to answer.
	for name, silent := range map[string]bool{"seen by the sentinel": false, "with the open connections silent": true} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			mac := newTestMac(t)
			saved, secret := mac.pair(t)
			registry := directRegistry(t, savedDirect(t, saved, secret), nil)
			waitForRow(t, registry, "connected", "")
			eventually(t, func() bool { return mac.serving.Load() >= 2*fewChannels+1 })

			if silent {
				mac.relay.mute()
			}
			started := time.Now()
			if err := mac.server.RemoveDevice(testViewer.ID); err != nil {
				t.Fatal(err)
			}
			if silent {
				registry.Kick()
			}
			waitForRow(t, registry, "offline", "not_paired")
			// The limit of a check is 5 s.
			if elapsed := time.Since(started); elapsed > 4*time.Second {
				t.Fatalf("took %s", elapsed)
			}
		})
	}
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
	// A busy disk can take a second or two to save. Waiting for the network takes 5 s.
	if elapsed := time.Since(started); elapsed > 4*time.Second {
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
	eventually(t, func() bool { return mac.serving.Load() > 2*fewChannels })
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
	alive := Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch}
	pinned := alive
	// These may be out of date by now, and must not be saved again.
	pinned.Network = &hostapi.NetworkInfo{}
	var received atomic.Uint64
	dial := func(ctx context.Context) (channelConn, error) {
		received.Add(1)
		<-ctx.Done()
		return nil, errors.New("no answer")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Millisecond)
	defer cancel()
	if info, code := probeLink(ctx, remoteProbeDeadline, dial, func() string { return "" }, &received, pinned, nil); code != "" || info != alive {
		t.Fatalf("probe = %+v %q", info, code)
	}
}
