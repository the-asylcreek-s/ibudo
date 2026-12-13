package sshclient

import (
	"bufio"
	"bytes"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"unicode/utf8"

	"ibudo-remote/internal/protocol"
)

type Transport = protocol.Transport
type Channel = protocol.Channel
type Frame = protocol.Frame
type Capability = protocol.Capability

const (
	Primary           = protocol.Primary
	Filesystem        = protocol.Filesystem
	Git               = protocol.Git
	ControlChannel    = protocol.ControlChannel
	FilesystemChannel = protocol.FilesystemChannel
	GitChannel        = protocol.GitChannel
	RemoteToolChannel = protocol.RemoteToolChannel
)

var ErrProtocol = errors.New("helper protocol mismatch")
var ErrClosed = errors.New("helper transport closed")

// Reject duplicate, unknown and missing fields before decoding scalar defaults.
// The existing helper decoder is intentionally not the owner's client validator.
func strictObject(data []byte, value any, fields ...string) error {
	if !utf8.Valid(data) {
		return ErrProtocol
	}
	d := json.NewDecoder(bytes.NewReader(data))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return ErrProtocol
	}
	seen := map[string]bool{}
	for d.More() {
		token, err := d.Token()
		if err != nil {
			return ErrProtocol
		}
		key, ok := token.(string)
		if !ok || seen[key] {
			return ErrProtocol
		}
		seen[key] = true
		var raw json.RawMessage
		if d.Decode(&raw) != nil || bytes.Equal(bytes.TrimSpace(raw), []byte("null")) {
			return ErrProtocol
		}
	}
	if token, err := d.Token(); err != nil || token != json.Delim('}') {
		return ErrProtocol
	}
	if _, err := d.Token(); err != io.EOF {
		return ErrProtocol
	}
	if len(seen) != len(fields) {
		return ErrProtocol
	}
	for _, field := range fields {
		if !seen[field] {
			return ErrProtocol
		}
	}
	if json.Unmarshal(data, value) != nil {
		return ErrProtocol
	}
	return nil
}

func readLine(reader *bufio.Reader) ([]byte, error) {
	line, err := reader.ReadSlice('\n')
	if errors.Is(err, io.EOF) && len(line) == 0 {
		return nil, io.EOF
	}
	if err != nil || len(line) > protocol.MaximumFrameBytes {
		return nil, ErrProtocol
	}
	return line, nil
}

// decodeFrame parses and validates one line in a single pass. Every field must be present once,
// none may be null, and unknown fields are refused. The payload is base64 inside a JSON string.
func decodeFrame(line []byte, transport Transport) (Frame, error) {
	var frame Frame
	if len(line) == 0 || len(line) > protocol.MaximumFrameBytes || line[len(line)-1] != '\n' || !utf8.Valid(line) {
		return frame, ErrProtocol
	}
	d := json.NewDecoder(bytes.NewReader(line))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return frame, ErrProtocol
	}
	const fieldCount = 6
	var seen [fieldCount]bool
	for d.More() {
		token, err := d.Token()
		key, ok := token.(string)
		if err != nil || !ok {
			return frame, ErrProtocol
		}
		var field int
		switch key {
		case "protocolVersion":
			field = 0
		case "channel":
			field = 1
		case "requestID":
			field = 2
		case "sequence":
			field = 3
		case "messageKind":
			field = 4
		case "payload":
			field = 5
		default:
			return frame, ErrProtocol
		}
		if seen[field] {
			return frame, ErrProtocol
		}
		seen[field] = true
		var raw json.RawMessage
		if d.Decode(&raw) != nil || bytes.Equal(raw, []byte("null")) {
			return frame, ErrProtocol
		}
		switch field {
		case 0:
			err = json.Unmarshal(raw, &frame.ProtocolVersion)
		case 1:
			err = json.Unmarshal(raw, &frame.Channel)
		case 2:
			err = json.Unmarshal(raw, &frame.RequestID)
		case 3:
			err = json.Unmarshal(raw, &frame.Sequence)
		case 4:
			err = json.Unmarshal(raw, &frame.MessageKind)
		case 5:
			frame.Payload, err = decodePayload(raw)
		}
		if err != nil {
			return Frame{}, ErrProtocol
		}
	}
	if token, err := d.Token(); err != nil || token != json.Delim('}') {
		return Frame{}, ErrProtocol
	}
	if _, err := d.Token(); err != io.EOF {
		return Frame{}, ErrProtocol
	}
	for _, present := range seen {
		if !present {
			return Frame{}, ErrProtocol
		}
	}
	if protocol.ValidateIncomingFrame(frame, transport) != nil {
		return Frame{}, ErrProtocol
	}
	return frame, nil
}

// decodePayload reads a JSON string of standard base64. Base64 never needs a JSON escape, so the
// common case decodes straight from the raw bytes; an escaped string takes the general path.
func decodePayload(raw json.RawMessage) ([]byte, error) {
	if len(raw) < 2 || raw[0] != '"' || raw[len(raw)-1] != '"' {
		return nil, ErrProtocol
	}
	body := raw[1 : len(raw)-1]
	if bytes.IndexByte(body, '\\') >= 0 {
		var payload []byte
		if err := json.Unmarshal(raw, &payload); err != nil {
			return nil, ErrProtocol
		}
		return payload, nil
	}
	payload := make([]byte, base64.StdEncoding.DecodedLen(len(body)))
	n, err := base64.StdEncoding.Decode(payload, body)
	if err != nil {
		return nil, ErrProtocol
	}
	return payload[:n], nil
}
func requiredCapabilities(transport Transport) []Capability {
	switch transport {
	case Primary:
		return []Capability{protocol.Control, protocol.RemoteToolIngress, protocol.TmuxNotifications}
	case Filesystem:
		return []Capability{protocol.FilesystemTransport}
	case Git:
		return []Capability{protocol.GitTransport}
	default:
		return nil
	}
}
func handshake(reader *bufio.Reader, writer io.Writer, transport Transport, artifact *Artifact) ([]Capability, error) {
	requested := requiredCapabilities(transport)
	if len(requested) == 0 {
		return nil, ErrProtocol
	}
	hello := protocol.ClientHello{MinimumProtocolVersion: 1, MaximumProtocolVersion: 1, RequestedCapabilities: requested, Challenge: make([]byte, 32), SessionSecret: make([]byte, 32)}
	defer clear(hello.SessionSecret)
	defer clear(hello.Challenge)
	if _, err := rand.Read(hello.Challenge); err != nil {
		return nil, err
	}
	if _, err := rand.Read(hello.SessionSecret); err != nil {
		return nil, err
	}
	encoded, err := json.Marshal(hello)
	if err != nil {
		return nil, err
	}
	encoded = append(encoded, '\n')
	_, err = writer.Write(encoded)
	clear(encoded)
	if err != nil {
		return nil, err
	}
	line, err := readLine(reader)
	if err != nil {
		return nil, err
	}
	var server protocol.ServerHello
	if strictObject(line, &server, "helperName", "helperVersion", "negotiatedProtocolVersion", "platform", "buildDigest", "supportedCapabilities", "challengeResponse") != nil {
		return nil, ErrProtocol
	}
	defer clear(line)
	if server.HelperName != protocol.HelperName || server.HelperVersion != protocol.HelperVersion || server.NegotiatedProtocolVersion != 1 || server.Platform != artifact.Platform || server.BuildDigest != artifact.SHA256 {
		return nil, ErrProtocol
	}
	seen := map[Capability]bool{}
	for _, capability := range server.SupportedCapabilities {
		if seen[capability] {
			return nil, ErrProtocol
		}
		known := false
		for _, expected := range artifact.Capabilities {
			if capability == expected {
				known = true
			}
		}
		if !known {
			return nil, ErrProtocol
		}
		seen[capability] = true
	}
	for _, capability := range requested {
		if !seen[capability] {
			return nil, ErrProtocol
		}
	}
	transcript := protocol.CanonicalTranscript(hello, server)
	mac := hmac.New(sha256.New, hello.SessionSecret)
	mac.Write(transcript)
	clear(transcript)
	if !hmac.Equal(mac.Sum(nil), server.ChallengeResponse) {
		return nil, ErrProtocol
	}
	return server.SupportedCapabilities, nil
}
