package network

import (
	"bufio"
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"slices"
	"strings"
	"time"
	"unicode"
)

const (
	codeAlphabet    = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ" // no 0, 1, I or O
	codeLength      = 12
	pairingLifetime = 5 * time.Minute
	pairingTries    = 5
	secretBytes     = 32
	requestLimit    = 4 << 10
	replyLimit      = 64 << 10
	exporterLabel   = "EXPORTER-ibudo-pair-v1"

	// A server that does not know the code can search for it with the proof it was sent. It has
	// this long to pass for the right one, and pairingLifetime to use the code there itself.
	pairLimit = 10 * time.Second
)

// Why pairing did not happen. The texts are the codes that replies and callers use.
var (
	ErrOff             = errors.New("network_off")
	ErrWrongCode       = errors.New("wrong_code")
	ErrCodeExpired     = errors.New("code_expired")
	ErrDuplicateServer = errors.New("duplicate_server")
	ErrInvalidRequest  = errors.New("invalid_request")
	ErrUnreachable     = errors.New("network_unreachable")
)

// Peer is a Mac as it describes itself when pairing.
type Peer struct {
	ID         string `json:"id"` // its installation ID
	Name       string `json:"name"`
	DeviceKind string `json:"deviceKind"`
}

// Paired is what the typing side saves.
type Paired struct {
	InstallationID string // of the other Mac
	Name           string // "" if it gave none that can be used
	Secret         string
	Key            string // as in Status
}

type pairRequest struct {
	Peer
	Proof []byte `json:"proof"`
}

type pairReply struct {
	InstallationID string `json:"installationID"`
	Name           string `json:"name"`
	Secret         string `json:"secret"`
	Proof          []byte `json:"proof"`
}

// pairing is the active code.
type pairing struct {
	code      string // without dashes
	expiresAt time.Time
	wrong     int
	timer     *time.Timer
}

// StartPairing makes a new code, which replaces any earlier one.
func (s *Server) StartPairing() (code string, expiresAt time.Time, err error) {
	s.mu.Lock()
	switch {
	case s.closed:
		err = ErrUnavailable
	case !s.access.Enabled:
		err = ErrOff
	case s.listener == nil:
		err = errors.New(s.problem)
	}
	if err != nil {
		s.mu.Unlock()
		return "", time.Time{}, err
	}
	s.endPairingLocked()
	random := make([]byte, codeLength)
	rand.Read(random)
	for i, b := range random {
		random[i] = codeAlphabet[int(b)%len(codeAlphabet)] // even, as 256 is a multiple of 32
	}
	// Truncate also drops the monotonic reading, so expiry is judged by the wall clock. The
	// timer stands still while the Mac sleeps.
	p := &pairing{code: string(random), expiresAt: s.now().UTC().Truncate(time.Second).Add(pairingLifetime)}
	p.timer = time.AfterFunc(p.expiresAt.Sub(s.now()), func() { s.expire(p) })
	s.pairing = p
	s.mu.Unlock()
	s.changed()
	return p.code, p.expiresAt, nil
}

// CancelPairing ends the active code, if there is one.
func (s *Server) CancelPairing() error {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return ErrUnavailable
	}
	active := s.pairing != nil
	s.endPairingLocked()
	s.mu.Unlock()
	if active {
		s.changed()
	}
	return nil
}

// expire is what the timer of p runs. p may have been replaced by then.
func (s *Server) expire(p *pairing) {
	s.mu.Lock()
	current := s.pairing == p
	if current {
		s.endPairingLocked()
	}
	s.mu.Unlock()
	if current {
		s.changed()
	}
}

func (s *Server) endPairingLocked() {
	if s.pairing != nil {
		s.pairing.timer.Stop()
		s.pairing = nil
	}
}

func (s *Server) pairingActiveLocked() bool {
	return s.pairing != nil && s.now().Before(s.pairing.expiresAt)
}

func (s *Server) pair(w http.ResponseWriter, r *http.Request) {
	var request pairRequest
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, requestLimit))
	if err != nil || json.Unmarshal(body, &request) != nil || !request.tidy() {
		refuse(w, http.StatusBadRequest, ErrInvalidRequest.Error())
		return
	}
	exported, err := r.TLS.ExportKeyingMaterial(exporterLabel, nil, sha256.Size)
	if err != nil {
		refuse(w, http.StatusInternalServerError, ErrUnavailable.Error())
		return
	}
	s.mu.Lock()
	before := s.pairing
	reply, replaced, err := s.redeemLocked(request, exported)
	ended := s.pairing != before
	s.mu.Unlock()
	abortAll(replaced)
	if ended {
		s.changed()
	}
	switch {
	case errors.Is(err, ErrUnavailable):
		refuse(w, http.StatusInternalServerError, err.Error())
	case err != nil:
		refuse(w, http.StatusForbidden, err.Error())
	default:
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(reply)
	}
}

// redeemLocked spends the code on a device that proves it knows it. All of it happens under one
// lock, so one code cannot serve two devices.
func (s *Server) redeemLocked(request pairRequest, exported []byte) (pairReply, map[*Conn]struct{}, error) {
	if !s.pairingActiveLocked() {
		s.endPairingLocked()
		return pairReply{}, nil, ErrCodeExpired
	}
	p := s.pairing
	if !hmac.Equal(request.Proof, proof(p.code, "client", exported, request.ID)) {
		if p.wrong++; p.wrong == pairingTries {
			s.endPairingLocked()
		}
		return pairReply{}, nil, ErrWrongCode
	}
	// The code stays usable, as this was not a wrong guess.
	if request.ID == s.self.ID {
		return pairReply{}, nil, ErrDuplicateServer
	}
	secret, replaced, err := s.addDeviceLocked(request.Peer)
	if err != nil {
		return pairReply{}, nil, ErrUnavailable
	}
	s.endPairingLocked()
	return pairReply{s.self.ID, s.self.Name, secret, proof(p.code, "server", exported, s.self.ID, secret)}, replaced, nil
}

// addDeviceLocked saves device with a new secret, in place of an entry with the same ID. The
// caller aborts the returned streams of that entry after unlocking.
func (s *Server) addDeviceLocked(device Peer) (secret string, replaced map[*Conn]struct{}, err error) {
	random := make([]byte, secretBytes)
	rand.Read(random)
	secret = base64.RawURLEncoding.EncodeToString(random)
	next := s.access
	next.Devices = slices.DeleteFunc(slices.Clone(next.Devices), func(saved savedDevice) bool { return saved.ID == device.ID })
	next.Devices = append(next.Devices, savedDevice{
		deviceRecord: deviceRecord{ID: device.ID, Name: device.Name, DeviceKind: device.DeviceKind, AddedAt: s.now().UTC().Truncate(time.Second)},
		SecretHash:   secretHash(secret),
	})
	if err := s.saveLocked(next); err != nil {
		return "", nil, err
	}
	replaced = s.streams[device.ID]
	delete(s.streams, device.ID)
	return secret, replaced, nil
}

// Pair spends code on the Mac at the other end of conn, an open TCP connection that it closes.
// self describes this Mac. It returns nothing unless the other Mac proves that it knows the
// code too.
func Pair(ctx context.Context, conn net.Conn, code string, self Peer) (Paired, error) {
	defer conn.Close()
	code, ok := parseCode(code)
	if !ok {
		return Paired{}, ErrWrongCode
	}
	ctx, cancel := context.WithTimeout(ctx, pairLimit)
	defer cancel()
	defer context.AfterFunc(ctx, func() { conn.Close() })()
	// The other Mac's key is not known yet. The proofs say who it is, not the certificate.
	secured := tls.Client(conn, &tls.Config{InsecureSkipVerify: true, MinVersion: tls.VersionTLS13})
	if err := secured.HandshakeContext(ctx); err != nil {
		return Paired{}, unanswered(ctx, err)
	}
	state := secured.ConnectionState()
	exported, err := state.ExportKeyingMaterial(exporterLabel, nil, sha256.Size)
	if err != nil {
		return Paired{}, ErrUnreachable
	}
	body, _ := json.Marshal(pairRequest{self, proof(code, "client", exported, self.ID)})
	request, _ := http.NewRequest(http.MethodPost, "https://ibudo/v1/pair", bytes.NewReader(body))
	if err := request.Write(secured); err != nil {
		return Paired{}, unanswered(ctx, err)
	}
	response, err := http.ReadResponse(bufio.NewReader(io.LimitReader(secured, replyLimit)), request)
	if err != nil {
		return Paired{}, unanswered(ctx, err)
	}
	// Read before decoding, so that an answer cut short is not taken for another program's.
	answer, err := io.ReadAll(response.Body)
	if err != nil {
		return Paired{}, unanswered(ctx, err)
	}
	var reply struct {
		pairReply
		Code string `json:"code"`
	}
	if json.Unmarshal(answer, &reply) != nil {
		return Paired{}, ErrNotIbudo
	}
	if response.StatusCode != http.StatusOK {
		for _, known := range []error{ErrWrongCode, ErrCodeExpired, ErrDuplicateServer, ErrInvalidRequest, ErrUnavailable} {
			if reply.Code == known.Error() {
				return Paired{}, known
			}
		}
		return Paired{}, ErrNotIbudo
	}
	if !hmac.Equal(reply.Proof, proof(code, "server", exported, reply.InstallationID, reply.Secret)) {
		return Paired{}, ErrWrongCode
	}
	// The proof joins the ID to the secret, which is only unambiguous for an ID of the right length.
	// The secret is saved in one file with those of other Macs, so its size matters too.
	_, err = base64.RawURLEncoding.DecodeString(reply.Secret)
	if !ValidDeviceID(reply.InstallationID) || err != nil || len(reply.Secret) != base64.RawURLEncoding.EncodedLen(secretBytes) {
		return Paired{}, ErrUnreachable
	}
	other := Peer{ID: reply.InstallationID, Name: reply.Name}
	if !other.tidy() {
		other.Name = ""
	}
	return Paired{
		InstallationID: reply.InstallationID,
		Name:           other.Name,
		Secret:         reply.Secret,
		Key:            keyFingerprint(state.PeerCertificates[0].RawSubjectPublicKeyInfo),
	}, nil
}

// parseCode turns a code as typed into the form that both sides sign with.
func parseCode(typed string) (string, bool) {
	code := strings.ToUpper(strings.Map(func(r rune) rune {
		if r == '-' || unicode.IsSpace(r) {
			return -1
		}
		return r
	}, typed))
	return code, len(code) == codeLength && strings.Trim(code, codeAlphabet) == ""
}

// proof shows knowledge of the code on the one TLS connection that exported stands for. All
// parts but the last have a fixed length.
func proof(code, side string, exported []byte, parts ...string) []byte {
	mac := hmac.New(sha256.New, []byte(code))
	io.WriteString(mac, side)
	mac.Write(exported)
	for _, part := range parts {
		io.WriteString(mac, part)
	}
	return mac.Sum(nil)
}

// tidy trims the name and reports whether the description can be saved.
func (p *Peer) tidy() bool {
	p.Name = strings.TrimSpace(p.Name)
	plain := func(value string, limit int) bool {
		return len(value) <= limit && !strings.ContainsFunc(value, unicode.IsControl)
	}
	return ValidDeviceID(p.ID) && p.Name != "" && plain(p.Name, 255) && plain(p.DeviceKind, 32)
}
