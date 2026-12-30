package network

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/coder/websocket"

	"ibudo-terminal-server/internal/hostapi"
)

// Port is where a server listens for other Macs.
const Port = 2704

// defaultRequestTimeout is how long a client may take for TLS, and then for its request.
const defaultRequestTimeout = 5 * time.Second

// ErrUnavailable means that the saved access could not be read or written.
var ErrUnavailable = errors.New("network_unavailable")

// ErrDeviceRemoved means that the owner removed the device, so only a code lets it back in.
var ErrDeviceRemoved = errors.New("device_removed")

// Status is the reply to network.read.
type Status struct {
	Enabled   bool                     `json:"enabled"`
	Listening bool                     `json:"listening"`
	Port      int                      `json:"port"`
	Error     string                   `json:"error,omitempty"` // port_in_use or listen_failed
	Key       string                   `json:"key,omitempty"`
	Addresses []hostapi.NetworkAddress `json:"addresses"` // empty unless listening
	Pairing   *PairingStatus           `json:"pairing,omitempty"`
	Devices   []Device                 `json:"devices"`
}

// PairingStatus is what Status says about an active code.
type PairingStatus struct {
	ExpiresAt time.Time `json:"expiresAt"`
}

// Server lets paired devices open streams while the setting is on.
type Server struct {
	dir, address   string
	self           Peer
	serve          func(net.Conn)
	changed        func()
	now            func() time.Time
	interfaces     func() []netInterface
	requestTimeout time.Duration

	// mu guards everything below. Nothing that can block on a peer or call back runs under it.
	mu       sync.Mutex
	access   accessFile
	broken   bool // the access file is unusable, so it is never written
	closed   bool
	identity *identity
	listener net.Listener
	server   *http.Server
	problem  string
	streams  map[string]map[*Conn]struct{} // by device ID; no empty sets
	pairing  *pairing                      // nil when there is no code
}

// Open loads the saved state from dir. self is what a pairing device is told about this server.
// serve gets each signed-in stream, and changed runs whenever Status would answer differently,
// except for addresses, which it reads when asked. Start begins listening.
func Open(dir, address string, self Peer, serve func(net.Conn), changed func()) *Server {
	s := &Server{dir: dir, address: address, self: self, serve: serve, changed: changed, now: time.Now, interfaces: systemInterfaces, requestTimeout: defaultRequestTimeout, streams: map[string]map[*Conn]struct{}{}}
	access, err := loadAccess(filepath.Join(dir, accessName))
	s.access, s.broken = access, err != nil
	// A missing or broken key is dealt with when listening.
	s.identity, _ = loadIdentity(filepath.Join(dir, keyName), false)
	return s
}

// Start listens if the setting is on.
func (s *Server) Start() {
	s.mu.Lock()
	enabled := s.access.Enabled
	if enabled {
		s.listenLocked()
	}
	s.mu.Unlock()
	if enabled {
		s.changed()
	}
}

func (s *Server) Status() (Status, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.broken {
		return Status{}, ErrUnavailable
	}
	status := Status{Enabled: s.access.Enabled, Listening: s.listener != nil, Error: s.problem, Addresses: []hostapi.NetworkAddress{}, Devices: []Device{}}
	var interfaces []netInterface
	if s.listener != nil {
		status.Port = s.listener.Addr().(*net.TCPAddr).Port
		interfaces = s.interfaces()
		status.Addresses = listedAddresses(interfaces)
	} else {
		_, port, _ := net.SplitHostPort(s.address)
		status.Port, _ = strconv.Atoi(port)
	}
	if s.identity != nil {
		status.Key = s.identity.fingerprint
	}
	if s.pairingActiveLocked() {
		status.Pairing = &PairingStatus{s.pairing.expiresAt}
	}
	for _, device := range s.access.Devices {
		var locals []netip.Addr
		for conn := range s.streams[device.ID] {
			locals = append(locals, conn.LocalAddr().(*net.TCPAddr).AddrPort().Addr())
		}
		status.Devices = append(status.Devices, Device{device.deviceRecord, s.streams[device.ID] != nil, route(interfaces, locals)})
	}
	return status, nil
}

// ActiveAddress is the address to tell another device, or "" if this Mac has none to list.
func (s *Server) ActiveAddress() string {
	return activeAddress(s.interfaces(), defaultInterface())
}

// SetEnabled saves the setting. Turning it on again retries a failed listen, and turning it off
// cancels the code and cuts every stream. A listen failure shows in Status.
func (s *Server) SetEnabled(enabled bool) error {
	s.mu.Lock()
	if s.broken || s.closed {
		s.mu.Unlock()
		return ErrUnavailable
	}
	if enabled == s.access.Enabled && enabled == (s.listener != nil) {
		s.mu.Unlock()
		return nil
	}
	next := s.access
	next.Enabled = enabled
	if s.saveLocked(next) != nil {
		s.mu.Unlock()
		return ErrUnavailable
	}
	var server *http.Server
	var cut map[string]map[*Conn]struct{}
	if enabled {
		s.listenLocked()
	} else {
		s.seenLocked(s.connectedLocked)
		s.endPairingLocked()
		server, s.problem = s.stopLocked(), ""
		cut, s.streams = s.streams, map[string]map[*Conn]struct{}{}
	}
	s.mu.Unlock()
	if server != nil {
		server.Close()
	}
	for _, streams := range cut {
		abortAll(streams)
	}
	s.changed()
	return nil
}

// RemoveDevice forgets a device and cuts its streams, and Provision refuses it from then on. An
// unknown ID succeeds.
func (s *Server) RemoveDevice(id string) error {
	s.mu.Lock()
	if s.broken || s.closed {
		s.mu.Unlock()
		return ErrUnavailable
	}
	index := slices.IndexFunc(s.access.Devices, func(device savedDevice) bool { return device.ID == id })
	if index < 0 {
		s.mu.Unlock()
		return nil
	}
	next := s.access
	next.Devices = slices.Delete(slices.Clone(next.Devices), index, index+1)
	next.Removed = append(slices.Clone(next.Removed), id)
	if s.saveLocked(next) != nil {
		s.mu.Unlock()
		return ErrUnavailable
	}
	cut := s.streams[id]
	delete(s.streams, id)
	s.mu.Unlock()
	abortAll(cut)
	s.changed()
	return nil
}

// Provisioned is the reply to network.provision.
type Provisioned struct {
	Secret    string                   `json:"secret"`
	Key       string                   `json:"key"`
	Port      int                      `json:"port"`
	Addresses []hostapi.NetworkAddress `json:"addresses"`
}

// Provision adds device without a code, so the caller must know that whoever asks already has
// the run of this account.
func (s *Server) Provision(device Peer) (Provisioned, error) {
	if !device.tidy() {
		return Provisioned{}, ErrInvalidRequest
	}
	s.mu.Lock()
	reply, replaced, err := s.provisionLocked(device)
	s.mu.Unlock()
	if err != nil {
		return Provisioned{}, err
	}
	abortAll(replaced)
	s.changed()
	return reply, nil
}

func (s *Server) provisionLocked(device Peer) (Provisioned, map[*Conn]struct{}, error) {
	if err := s.admittingLocked(); err != nil {
		return Provisioned{}, nil, err
	}
	if device.ID == s.self.ID {
		return Provisioned{}, nil, ErrDuplicateServer
	}
	if slices.Contains(s.access.Removed, device.ID) {
		return Provisioned{}, nil, ErrDeviceRemoved
	}
	secret, replaced, err := s.addDeviceLocked(device)
	if err != nil {
		return Provisioned{}, nil, ErrUnavailable
	}
	port := s.listener.Addr().(*net.TCPAddr).Port
	return Provisioned{secret, s.identity.fingerprint, port, listedAddresses(s.interfaces())}, replaced, nil
}

// Close stops listening and cancels the code. It leaves open streams to the caller, which closes
// every connection. Nothing is written after it returns.
func (s *Server) Close() {
	s.mu.Lock()
	s.seenLocked(s.connectedLocked)
	s.closed, s.streams = true, nil
	s.endPairingLocked()
	server := s.stopLocked()
	s.mu.Unlock()
	if server != nil {
		server.Close()
	}
}

func abortAll(streams map[*Conn]struct{}) {
	for conn := range streams {
		conn.Abort()
	}
}

// saveLocked writes next, and keeps it only if that worked.
func (s *Server) saveLocked(next accessFile) error {
	data, err := json.Marshal(next)
	if err == nil {
		err = writePrivate(filepath.Join(s.dir, accessName), data)
	}
	if err == nil {
		s.access = next
	}
	return err
}

// seenLocked saves the present time as lastSeenAt of the devices pick accepts, and reports
// whether it saved any.
func (s *Server) seenLocked(pick func(savedDevice) bool) bool {
	// Swift's ISO 8601 decoding rejects fractions of a second.
	now := s.now().UTC().Truncate(time.Second)
	next := s.access
	next.Devices = slices.Clone(next.Devices)
	found := false
	for i := range next.Devices {
		if pick(next.Devices[i]) {
			next.Devices[i].LastSeenAt, found = &now, true
		}
	}
	return found && s.saveLocked(next) == nil
}

func (s *Server) connectedLocked(device savedDevice) bool { return s.streams[device.ID] != nil }

func (s *Server) listenLocked() {
	s.problem = ""
	if s.identity == nil {
		identity, err := loadIdentity(filepath.Join(s.dir, keyName), true)
		if err != nil {
			s.problem = "listen_failed"
			return
		}
		s.identity = identity
	}
	inner, err := net.Listen("tcp", s.address)
	if err != nil {
		s.problem = "listen_failed"
		if errors.Is(err, syscall.EADDRINUSE) {
			s.problem = "port_in_use"
		}
		return
	}
	limited := limit(inner)
	s.listener, s.server = limited, s.httpServer(limited)
	go s.server.Serve(tls.NewListener(limited, &tls.Config{
		Certificates: []tls.Certificate{s.identity.certificate},
		MinVersion:   tls.VersionTLS13,
		NextProtos:   []string{"http/1.1"},
	}))
}

// stopLocked frees the port at once. The caller closes the returned server after unlocking.
func (s *Server) stopLocked() *http.Server {
	if s.listener == nil {
		return nil
	}
	s.listener.Close()
	server := s.server
	s.listener, s.server = nil, nil
	return server
}

type socketKey struct{}

func (s *Server) httpServer(limited *listener) *http.Server {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/stream", s.stream)
	mux.HandleFunc("POST /v1/pair", s.pair)
	protocols := new(http.Protocols)
	protocols.SetHTTP1(true)
	server := &http.Server{
		// Native clients send no Origin, and a web page must not reach this port.
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if _, browser := r.Header["Origin"]; browser {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			mux.ServeHTTP(w, r)
		}),
		// Go would answer "OPTIONS *" before the handler sees it.
		DisableGeneralOptionsHandler: true,

		Protocols:      protocols,
		ReadTimeout:    s.requestTimeout,
		WriteTimeout:   s.requestTimeout,
		MaxHeaderBytes: 4 << 10, // Go adds 4 KB, so this allows 8 KB.
		ConnState:      limited.connState,
		ConnContext: func(ctx context.Context, conn net.Conn) context.Context {
			return context.WithValue(ctx, socketKey{}, conn.(*tls.Conn).NetConn())
		},
		// Every scanner that finds the port would write lines to server.log.
		ErrorLog: log.New(io.Discard, "", 0),
	}
	server.SetKeepAlivesEnabled(false)
	return server
}

func (s *Server) stream(w http.ResponseWriter, r *http.Request) {
	token, bearer := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	id, secret, _ := strings.Cut(token, ".")
	s.mu.Lock()
	off := s.closed || !s.access.Enabled
	paired := bearer && s.pairedLocked(id, secret)
	s.mu.Unlock()
	// A device takes 401 to mean that it was removed, and stops trying.
	if off {
		refuse(w, http.StatusServiceUnavailable, "network_off")
		return
	}
	if !paired {
		refuse(w, http.StatusUnauthorized, "not_paired")
		return
	}
	ws, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	conn := newConn(ws, r.Context().Value(socketKey{}).(net.Conn))
	// The device can be removed, or the setting turned off, during the upgrade.
	if !s.attach(id, secret, conn) {
		conn.Abort()
		return
	}
	defer s.detach(id, conn)
	defer conn.Close()
	s.serve(conn)
}

func refuse(w http.ResponseWriter, status int, code string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	io.WriteString(w, `{"code":"`+code+`"}`)
}

func secretHash(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(sum[:])
}

func (s *Server) pairedLocked(id, secret string) bool {
	hash := []byte(secretHash(secret))
	return s.access.Enabled && !s.closed && slices.ContainsFunc(s.access.Devices, func(device savedDevice) bool {
		return device.ID == id && subtle.ConstantTimeCompare([]byte(device.SecretHash), hash) == 1
	})
}

// attach records conn as a stream of the device, unless the device may no longer open one.
func (s *Server) attach(id, secret string, conn *Conn) bool {
	s.mu.Lock()
	if !s.pairedLocked(id, secret) {
		s.mu.Unlock()
		return false
	}
	arrived := !s.cameInLocked(id, conn.LocalAddr())
	if s.streams[id] == nil {
		s.streams[id] = map[*Conn]struct{}{}
	}
	s.streams[id][conn] = struct{}{}
	seen := s.seenLocked(func(device savedDevice) bool {
		return device.ID == id && (device.LastSeenAt == nil || s.now().Sub(*device.LastSeenAt) >= time.Minute)
	})
	s.mu.Unlock()
	if arrived || seen {
		s.changed()
	}
	return true
}

func (s *Server) detach(id string, conn *Conn) {
	s.mu.Lock()
	_, open := s.streams[id][conn] // not if it was cut
	delete(s.streams[id], conn)
	left := open && !s.cameInLocked(id, conn.LocalAddr())
	if open && len(s.streams[id]) == 0 {
		delete(s.streams, id)
		s.seenLocked(func(device savedDevice) bool { return device.ID == id })
	}
	s.mu.Unlock()
	if left {
		s.changed()
	}
}

// cameInLocked reports whether the device has a stream on the same local IP address, and so on
// the same route.
func (s *Server) cameInLocked(id string, local net.Addr) bool {
	for conn := range s.streams[id] {
		if conn.LocalAddr().(*net.TCPAddr).IP.Equal(local.(*net.TCPAddr).IP) {
			return true
		}
	}
	return false
}
