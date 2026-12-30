package server

import (
	"bufio"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/network"
)

const (
	networkLaptop = "11111111111111111111111111111111"
	networkStudio = "22222222222222222222222222222222"
	networkSecret = "network secret"
)

// networkServer is an owning server with two paired devices, listening on a free loopback port.
func networkServer(t *testing.T, enabled bool) *server {
	t.Helper()
	s := testServer(t)
	h, err := newHostServices(s.dir, "network-epoch")
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	sum := sha256.Sum256([]byte(networkSecret))
	var devices []string
	for _, id := range []string{networkLaptop, networkStudio} {
		devices = append(devices, fmt.Sprintf(`{"id":%q,"name":"book","deviceKind":"laptop","secretHash":%q,"addedAt":"2026-12-30T01:02:03Z"}`, id, hex.EncodeToString(sum[:])))
	}
	saved := fmt.Sprintf(`{"version":1,"enabled":%t,"devices":[%s]}`, enabled, strings.Join(devices, ","))
	if err := os.WriteFile(filepath.Join(s.dir, "network-access.json"), []byte(saved), 0600); err != nil {
		t.Fatal(err)
	}
	h.localHostNameForTesting = "mini"
	h.startNetwork(s.dir, "127.0.0.1:0")
	t.Cleanup(h.network.Close)
	return s
}

func networkAddress(t *testing.T, s *server) string {
	t.Helper()
	status, err := s.host.network.Status()
	if err != nil || !status.Listening {
		t.Fatal(status, err)
	}
	return net.JoinHostPort("127.0.0.1", strconv.Itoa(status.Port))
}

func networkDial(t *testing.T, address, device string) (*websocket.Conn, context.Context, error) {
	t.Helper()
	return networkDialToken(t, address, device+"."+networkSecret)
}

func networkDialToken(t *testing.T, address, token string) (*websocket.Conn, context.Context, error) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	t.Cleanup(cancel)
	transport := &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	ws, _, err := websocket.Dial(ctx, "https://"+address+"/v1/stream", &websocket.DialOptions{
		HTTPClient: &http.Client{Transport: transport},
		HTTPHeader: http.Header{"Authorization": {"Bearer " + token}},
	})
	if err != nil {
		return nil, ctx, err
	}
	ws.SetReadLimit(-1)
	t.Cleanup(func() { ws.CloseNow() })
	return ws, ctx, nil
}

func networkConnect(t *testing.T, s *server, device string) *wireClient {
	t.Helper()
	ws, ctx, err := networkDial(t, networkAddress(t, s), device)
	if err != nil {
		t.Fatal(err)
	}
	conn := websocket.NetConn(ctx, ws, websocket.MessageBinary)
	return &wireClient{conn, json.NewEncoder(conn), json.NewDecoder(conn)}
}

func networkCall(s *server, owner bool, method, payload string) hostapi.Response {
	ctx := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: owner})
	return s.host.execute(ctx, hostapi.Request{Version: 1, ID: "fixture", Identity: &s.host.identity, Method: method, Payload: json.RawMessage(payload)})
}

// serviceCall spends c on one service request, as a peer that is not in this process sends it.
func serviceCall(t *testing.T, s *server, c *wireClient, method, payload string) hostapi.Response {
	t.Helper()
	c.send(t, request{Op: "service", Service: &hostapi.Request{Version: 1, ID: method, Identity: &s.host.identity, Method: method, Payload: json.RawMessage(payload)}})
	var reply struct{ Service hostapi.Response }
	if err := c.decoder.Decode(&reply); err != nil {
		t.Fatal(err)
	}
	if _, err := c.conn.Read(make([]byte, 1)); err != io.EOF {
		t.Fatal("the service stream did not end:", err)
	}
	return reply.Service
}

// expectCut fails unless the server ends the stream.
func expectCut(t *testing.T, c *wireClient) {
	t.Helper()
	c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var e event
	for {
		if err := c.decoder.Decode(&e); err != nil {
			// websocket.NetConn reports its deadline as a cancelled context.
			if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
				t.Fatal("the stream stayed open")
			}
			return
		}
	}
}

func TestNetworkMethods(t *testing.T) {
	t.Parallel()
	s := networkServer(t, false)
	methods := []string{"network.read", "network.setEnabled", "network.removeDevice", "network.startPairing", "network.cancelPairing"}
	for _, method := range methods {
		if got := networkCall(s, false, method, `{}`); got.Error == nil || got.Error.Code != "local_owner_required" {
			t.Fatal(method, got.Error)
		}
	}
	// Only a real connection is marked as a Unix socket, so anything else is refused.
	if got := networkCall(s, true, "network.provision", `{}`); got.Error == nil || got.Error.Code != "unix_socket_required" {
		t.Fatal(got.Error)
	}
	for _, test := range [][2]string{
		{"network.read", `null`}, {"network.read", `{"extra":1}`}, {"network.setEnabled", `{}`},
		{"network.removeDevice", `{}`}, {"network.removeDevice", `{"id":"short"}`},
		{"network.startPairing", `{"extra":1}`}, {"network.cancelPairing", `null`},
	} {
		if got := networkCall(s, true, test[0], test[1]); got.Error == nil || got.Error.Code != "invalid_request" {
			t.Fatal(test, got.Error)
		}
	}
	var info hostapi.Info
	if err := json.Unmarshal(networkCall(s, true, "server.info", `{}`).Result, &info); err != nil {
		t.Fatal(err)
	}
	for _, method := range methods {
		if !slices.Contains(info.Methods, method) {
			t.Fatal("not advertised:", method)
		}
	}
	read := func() string {
		t.Helper()
		got := networkCall(s, true, "network.read", `{}`)
		if got.Error != nil {
			t.Fatal(got.Error)
		}
		return string(got.Result)
	}
	device := func(id string) string {
		return `{"id":"` + id + `","name":"book","deviceKind":"laptop","addedAt":"2026-12-30T01:02:03Z","connected":false}`
	}
	want := `{"enabled":false,"listening":false,"port":0,"addresses":[],"devices":[` + device(networkLaptop) + `,` + device(networkStudio) + `]}`
	if got := read(); got != want {
		t.Fatal(got)
	}

	if got := networkCall(s, true, "network.startPairing", `{}`); got.Error == nil || got.Error.Code != "network_off" {
		t.Fatal(got.Error)
	}

	changes := func(after uint64) {
		t.Helper()
		payload := fmt.Sprintf(`{"after":%d,"domains":["network"]}`, after)
		if got := networkCall(s, true, "changes.wait", payload); got.Error != nil || got.Revision <= after {
			t.Fatal(got.Revision, got.Error)
		}
	}
	before := s.host.currentRevision()
	if got := networkCall(s, true, "network.setEnabled", `{"enabled":true}`); got.Error != nil || got.Revision <= before {
		t.Fatal(got.Revision, got.Error)
	}
	changes(before)
	before = s.host.currentRevision()
	if got := networkCall(s, true, "network.removeDevice", `{"id":"`+networkStudio+`"}`); got.Error != nil || got.Revision <= before {
		t.Fatal(got.Revision, got.Error)
	}
	changes(before)
	if got := read(); !strings.Contains(got, `"listening":true`) || !strings.Contains(got, `"key":"`) || strings.Contains(got, networkStudio) || strings.Contains(got, "secret") {
		t.Fatal(got)
	}

	address := s.host.network.ActiveAddress()
	if address == "" {
		address = "mini.local"
	}
	start := func() (code, expiresAt string) {
		t.Helper()
		before := s.host.currentRevision()
		got := networkCall(s, true, "network.startPairing", `{}`)
		var reply struct{ Code, Address, ExpiresAt string }
		if got.Error != nil || got.Revision <= before || json.Unmarshal(got.Result, &reply) != nil {
			t.Fatal(got.Revision, got.Error)
		}
		if len(reply.Code) != 12 || reply.Address != address {
			t.Fatal(len(reply.Code), reply.Address)
		}
		return reply.Code, reply.ExpiresAt
	}
	_, expiresAt := start()
	if got := read(); !strings.Contains(got, `"pairing":{"expiresAt":"`+expiresAt+`"}`) {
		t.Fatal(got)
	}
	before = s.host.currentRevision()
	if got := networkCall(s, true, "network.cancelPairing", `{}`); got.Error != nil || got.Revision <= before {
		t.Fatal(got.Revision, got.Error)
	}
	if got := read(); strings.Contains(got, "pairing") {
		t.Fatal(got)
	}

	code, _ := start()
	conn, err := net.Dial("tcp", networkAddress(t, s))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	before = s.host.currentRevision()
	paired, err := network.Pair(ctx, conn, code, network.Peer{ID: networkStudio, Name: "studio", DeviceKind: "desktop"})
	if err != nil {
		t.Fatal(err)
	}
	changes(before)
	if want := (network.Peer{ID: s.host.identity.ServerID, Name: info.Hostname, DeviceKind: info.DeviceKind}); paired.Server != want {
		t.Fatal(paired.Server, want)
	}
}

func TestNetworkMethodsWithABrokenAccessFile(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	h, err := newHostServices(s.dir, "network-epoch")
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	if err := os.WriteFile(filepath.Join(s.dir, "network-access.json"), []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	h.startNetwork(s.dir, "127.0.0.1:0")
	h.localHostNameForTesting = "mini"
	for method, payload := range map[string]string{"network.read": `{}`, "network.setEnabled": `{"enabled":true}`, "network.removeDevice": `{"id":"` + networkLaptop + `"}`, "network.startPairing": `{}`, "network.cancelPairing": `{}`} {
		if got := networkCall(s, true, method, payload); got.Error == nil || got.Error.Code != "network_unavailable" {
			t.Fatal(method, got.Error)
		}
	}
}

func TestNetworkPeerIsAGuest(t *testing.T) {
	t.Parallel()
	s := networkServer(t, true)
	call := func(method string) hostapi.Response {
		t.Helper()
		return serviceCall(t, s, networkConnect(t, s, networkLaptop), method, `{}`)
	}
	if got := call("terminal.policy.set"); got.Error == nil || got.Error.Code != "local_owner_required" {
		t.Fatal(got.Error)
	}
	var info hostapi.Info
	if got := call("server.info"); got.Error != nil || json.Unmarshal(got.Result, &info) != nil || info.DirectOwnerGUI || info.Hostname == "" {
		t.Fatal(got.Error, info)
	}
}

func TestNetworkProvisionNeedsAUnixSocket(t *testing.T) {
	t.Parallel()
	s := networkServer(t, true)
	const studio = `{"id":"33333333333333333333333333333333","name":"studio","deviceKind":"desktop"}`
	saved := func() string {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(s.dir, "network-access.json"))
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	before := saved()
	got := serviceCall(t, s, networkConnect(t, s, networkLaptop), "network.provision", studio)
	if got.Error == nil || got.Error.Code != "unix_socket_required" {
		t.Fatal(got.Error)
	}
	// Seeing the device connect may have saved lastSeenAt, but nothing else.
	if after := saved(); strings.Count(after, `"secretHash"`) != strings.Count(before, `"secretHash"`) || strings.Contains(after, "333333") {
		t.Fatal(after)
	}

	socket := filepath.Join(serverProcessTestDir(t), "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go s.handle(conn)
		}
	}()
	call := func(method, payload string) hostapi.Response {
		t.Helper()
		conn, err := net.Dial("unix", socket)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.Close() })
		conn.SetDeadline(time.Now().Add(15 * time.Second))
		return serviceCall(t, s, &wireClient{conn, json.NewEncoder(conn), json.NewDecoder(conn)}, method, payload)
	}
	var info hostapi.Info
	if got := call("server.info", `{}`); got.Error != nil || json.Unmarshal(got.Result, &info) != nil || info.DirectOwnerGUI || !slices.Contains(info.Methods, "network.provision") {
		t.Fatal(got.Error, info.DirectOwnerGUI, info.Methods)
	}
	if got := call("network.read", `{}`); got.Error == nil || got.Error.Code != "local_owner_required" {
		t.Fatal(got.Error)
	}
	for _, payload := range []string{`null`, `{}`, `{"id":"33333333333333333333333333333333","name":"studio","extra":1}`} {
		if got := call("network.provision", payload); got.Error == nil || got.Error.Code != "invalid_request" {
			t.Fatal(payload, got.Error)
		}
	}

	revision := s.host.currentRevision()
	got = call("network.provision", studio)
	var reply network.Provisioned
	if got.Error != nil || got.Revision <= revision || json.Unmarshal(got.Result, &reply) != nil {
		t.Fatal(got.Revision, got.Error)
	}
	ws, _, err := networkDialToken(t, networkAddress(t, s), "33333333333333333333333333333333."+reply.Secret)
	if err != nil {
		t.Fatal(err)
	}
	ws.CloseNow()
}

func TestNetworkAttachedTerminal(t *testing.T) {
	t.Parallel()
	s := networkServer(t, true)
	c := networkConnect(t, s, networkLaptop)
	env := map[string]string{"HOME": filepath.Join(s.dir, "shell-home"), "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "ready> "}
	c.send(t, request{Op: "hello"})
	c.kind(t, "hello")
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "network-pane", Cols: 80, Rows: 24, CWD: s.dir, Environment: env})
	c.kind(t, "snapshot")
	c.send(t, request{Op: "input", Data: []byte("printf 'OVER:%s\\n' network\r")})
	c.output(t, "OVER:network")
}

func TestServerInfoSaysWhereToConnect(t *testing.T) {
	t.Parallel()
	s := networkServer(t, true)
	read := func() *hostapi.NetworkInfo {
		t.Helper()
		got := networkCall(s, false, "server.info", `{}`)
		var info hostapi.Info
		if got.Error != nil || json.Unmarshal(got.Result, &info) != nil {
			t.Fatal(got.Error, string(got.Result))
		}
		return info.Network
	}
	status, err := s.host.network.Status()
	if err != nil {
		t.Fatal(err)
	}
	// The addresses are this machine's own, so only the name at their end is checked.
	s.host.localHostNameForTesting = "mini"
	got := read()
	if got == nil || got.Port != status.Port || got.Key != status.Key || got.Key == "" || len(got.Addresses) == 0 ||
		got.Addresses[len(got.Addresses)-1] != (hostapi.NetworkAddress{Address: "mini.local", Kind: "lan"}) {
		t.Fatalf("%+v", got)
	}
	if reply := networkCall(s, true, "network.read", `{}`); strings.Contains(string(reply.Result), "mini.local") {
		t.Fatal(string(reply.Result))
	}
	if got := networkCall(s, true, "network.setEnabled", `{"enabled":false}`); got.Error != nil {
		t.Fatal(got.Error)
	}
	if got := read(); got != nil {
		t.Fatalf("%+v", got)
	}
}

// networkInput reads messages up to the empty one, which ends the sender's input.
func networkInput(t *testing.T, ctx context.Context, ws *websocket.Conn) string {
	t.Helper()
	var input []byte
	for {
		_, message, err := ws.Read(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if len(message) == 0 {
			return string(input)
		}
		input = append(input, message...)
	}
}

func TestNetworkRelayHalfCloses(t *testing.T) {
	t.Parallel()
	s := networkServer(t, true)
	relay := func(t *testing.T, backend func(*net.TCPConn)) (*websocket.Conn, context.Context) {
		t.Helper()
		listener, port := loopbackListener(t)
		go func() {
			conn, err := listener.AcceptTCP()
			if err != nil {
				return
			}
			defer conn.Close()
			conn.SetDeadline(time.Now().Add(15 * time.Second))
			backend(conn)
		}()
		ws, ctx, err := networkDial(t, networkAddress(t, s), networkLaptop)
		if err != nil {
			t.Fatal(err)
		}
		line, err := json.Marshal(relayRequest("127.0.0.1", port))
		if err != nil {
			t.Fatal(err)
		}
		if err := ws.Write(ctx, websocket.MessageBinary, append(line, '\n')); err != nil {
			t.Fatal(err)
		}
		_, reply, err := ws.Read(ctx)
		if err != nil || !strings.Contains(string(reply), `"type":"relay"`) {
			t.Fatal(string(reply), err)
		}
		return ws, ctx
	}

	t.Run("client first", func(t *testing.T) {
		ws, ctx := relay(t, func(conn *net.TCPConn) {
			input, _ := io.ReadAll(conn)
			fmt.Fprintf(conn, "got %s", input)
		})
		for _, message := range []string{"question", ""} {
			if err := ws.Write(ctx, websocket.MessageBinary, []byte(message)); err != nil {
				t.Fatal(err)
			}
		}
		if got := networkInput(t, ctx, ws); got != "got question" {
			t.Fatal(got)
		}
	})

	t.Run("server first", func(t *testing.T) {
		later := make(chan string, 1)
		ws, ctx := relay(t, func(conn *net.TCPConn) {
			conn.Write([]byte("greeting"))
			conn.CloseWrite()
			input := bufio.NewReader(conn)
			line, _ := input.ReadString('\n')
			later <- line
		})
		if got := networkInput(t, ctx, ws); got != "greeting" {
			t.Fatal(got)
		}
		if err := ws.Write(ctx, websocket.MessageBinary, []byte("still here\n")); err != nil {
			t.Fatal(err)
		}
		select {
		case got := <-later:
			if got != "still here\n" {
				t.Fatal(got)
			}
		case <-ctx.Done():
			t.Fatal("nothing arrived after the server's end of input")
		}
	})
}

func TestNetworkRemovalAndTurningOff(t *testing.T) {
	t.Parallel()
	s := networkServer(t, true)
	connect := func(device string) *wireClient {
		t.Helper()
		c := networkConnect(t, s, device)
		c.send(t, request{Op: "hello"})
		c.kind(t, "hello")
		return c
	}
	laptop, studio := connect(networkLaptop), connect(networkStudio)
	if got := networkCall(s, true, "network.removeDevice", `{"id":"`+networkLaptop+`"}`); got.Error != nil {
		t.Fatal(got.Error)
	}
	expectCut(t, laptop)
	studio.send(t, request{Op: "list"})
	studio.kind(t, "list")
	address := networkAddress(t, s)
	if _, _, err := networkDial(t, address, networkLaptop); err == nil {
		t.Fatal("a removed device got in")
	}

	if got := networkCall(s, true, "network.setEnabled", `{"enabled":false}`); got.Error != nil {
		t.Fatal(got.Error)
	}
	expectCut(t, studio)
	if _, _, err := networkDial(t, address, networkStudio); err == nil {
		t.Fatal("still listening")
	}
}
