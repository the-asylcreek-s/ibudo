package sshclient

import (
	"bufio"
	"bytes"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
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
func decodeFrame(line []byte, transport Transport) (Frame, error) {
	var frame Frame
	if strictObject(line, &frame, "protocolVersion", "channel", "requestID", "sequence", "messageKind", "payload") != nil {
		return frame, ErrProtocol
	}
	return protocol.DecodeFrameLine(line, transport)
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
