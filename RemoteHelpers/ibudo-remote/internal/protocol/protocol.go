package protocol

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
)

const (
	ProtocolVersion                      = 1
	HelperName                           = "ibudo-remote"
	HelperVersion                        = "0.3.0"
	HandshakeBytes                       = 32
	MaximumFrameBytes                    = 1024 * 1024
	MaximumTextFieldBytes                = 256
	MaximumUndecodedInputBytes           = 2 * 1024 * 1024
	MaximumOutstandingRequestsPerChannel = 32
	MaximumTrackedRequestIDs             = 4096
	MaximumControlTrackedRequestIDs      = 1024
	MaximumRemoteToolTrackedRequestIDs   = 3072
	MaximumFilesystemTrackedRequestIDs   = 4096
)

type Capability string

const (
	GitHubHTTP          Capability = "github.http"
	GitTransport        Capability = "git.transport"
	Control             Capability = "control"
	FilesystemTransport Capability = "filesystem.transport"
	RemoteToolIngress   Capability = "remote_tool.ingress"
	TmuxNotifications   Capability = "terminal.tmux_notifications"
)

type Transport string

const (
	Git        Transport = "git"
	Primary    Transport = "primary"
	Filesystem Transport = "filesystem"
)

type Channel string

const (
	GitChannel        Channel = "git"
	ControlChannel    Channel = "control"
	FilesystemChannel Channel = "filesystem"
	RemoteToolChannel Channel = "remote_tool"
)

type MessageKind string

const (
	RequestKind      MessageKind = "request"
	ResponseKind     MessageKind = "response"
	EventKind        MessageKind = "event"
	ErrorKind        MessageKind = "error"
	CancellationKind MessageKind = "cancellation"
)

type ClientHello struct {
	MinimumProtocolVersion uint16       `json:"minimumProtocolVersion"`
	MaximumProtocolVersion uint16       `json:"maximumProtocolVersion"`
	RequestedCapabilities  []Capability `json:"requestedCapabilities"`
	Challenge              []byte       `json:"challenge"`
	SessionSecret          []byte       `json:"sessionSecret"`
}

func (h ClientHello) Validate() error {
	if h.MinimumProtocolVersion == 0 || h.MinimumProtocolVersion > h.MaximumProtocolVersion || h.MinimumProtocolVersion > ProtocolVersion || h.MaximumProtocolVersion < ProtocolVersion {
		return errors.New("invalid protocol range")
	}
	if len(h.Challenge) != HandshakeBytes {
		return errors.New("invalid challenge length")
	}
	if len(h.SessionSecret) != HandshakeBytes {
		return errors.New("invalid secret length")
	}
	if len(h.RequestedCapabilities) == 0 {
		return errors.New("missing capabilities")
	}
	seen := map[Capability]bool{}
	for _, capability := range h.RequestedCapabilities {
		if !validCapability(capability) || seen[capability] {
			return errors.New("invalid capabilities")
		}
		seen[capability] = true
	}
	return nil
}

type ServerHello struct {
	HelperName                string       `json:"helperName"`
	HelperVersion             string       `json:"helperVersion"`
	NegotiatedProtocolVersion uint16       `json:"negotiatedProtocolVersion"`
	Platform                  string       `json:"platform"`
	BuildDigest               string       `json:"buildDigest"`
	SupportedCapabilities     []Capability `json:"supportedCapabilities"`
	ChallengeResponse         []byte       `json:"challengeResponse"`
}

func MakeServerHello(client ClientHello, platform, digest string, capabilities []Capability) (ServerHello, error) {
	if err := client.Validate(); err != nil {
		return ServerHello{}, err
	}
	if len(platform) == 0 || len(platform) > MaximumTextFieldBytes || !isLowerSHA256(digest) {
		return ServerHello{}, errors.New("invalid server identity")
	}
	hello := ServerHello{HelperName: HelperName, HelperVersion: HelperVersion, NegotiatedProtocolVersion: ProtocolVersion, Platform: platform, BuildDigest: digest, SupportedCapabilities: capabilities}
	mac := hmac.New(sha256.New, client.SessionSecret)
	_, _ = mac.Write(CanonicalTranscript(client, hello))
	hello.ChallengeResponse = mac.Sum(nil)
	return hello, nil
}

func CanonicalTranscript(client ClientHello, server ServerHello) []byte {
	requested := make([]string, len(client.RequestedCapabilities))
	for index, value := range client.RequestedCapabilities {
		requested[index] = string(value)
	}
	supported := make([]string, len(server.SupportedCapabilities))
	for index, value := range server.SupportedCapabilities {
		supported[index] = string(value)
	}
	return []byte(strings.Join([]string{
		fmt.Sprint(client.MinimumProtocolVersion), fmt.Sprint(client.MaximumProtocolVersion), strings.Join(requested, ","),
		encodeBase64(client.Challenge), server.HelperName, server.HelperVersion, fmt.Sprint(server.NegotiatedProtocolVersion),
		server.Platform, server.BuildDigest, strings.Join(supported, ","),
	}, "\n"))
}

type Frame struct {
	ProtocolVersion uint16      `json:"protocolVersion"`
	Channel         Channel     `json:"channel"`
	RequestID       string      `json:"requestID"`
	Sequence        uint64      `json:"sequence"`
	MessageKind     MessageKind `json:"messageKind"`
	Payload         []byte      `json:"payload"`
}

func EncodeFrameLine(frame Frame) ([]byte, error) {
	if err := validateFrame(frame, Primary, false); err != nil {
		return nil, err
	}
	encoded, err := json.Marshal(map[string]any{
		"protocolVersion": frame.ProtocolVersion,
		"channel":         frame.Channel,
		"requestID":       frame.RequestID,
		"sequence":        frame.Sequence,
		"messageKind":     frame.MessageKind,
		"payload":         frame.Payload,
	})
	if err != nil {
		return nil, err
	}
	encoded = append(encoded, '\n')
	if len(encoded) > MaximumFrameBytes {
		return nil, errors.New("oversized frame")
	}
	return encoded, nil
}

func DecodeFrameLine(line []byte, transport Transport) (Frame, error) {
	if len(line) == 0 || len(line) > MaximumFrameBytes {
		return Frame{}, errors.New("invalid frame size")
	}
	if line[len(line)-1] != '\n' {
		return Frame{}, errors.New("missing frame delimiter")
	}
	var frame Frame
	decoder := json.NewDecoder(bytes.NewReader(line))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&frame); err != nil {
		return Frame{}, errors.New("malformed frame")
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return Frame{}, errors.New("malformed frame")
	}
	if err := validateFrame(frame, transport, true); err != nil {
		return Frame{}, err
	}
	return frame, nil
}

// ValidateIncomingFrame checks a decoded frame's fields and that its channel belongs to the transport.
func ValidateIncomingFrame(frame Frame, transport Transport) error {
	return validateFrame(frame, transport, true)
}

func validateFrame(frame Frame, transport Transport, enforceTransport bool) error {
	if frame.ProtocolVersion != ProtocolVersion {
		return errors.New("unsupported protocol version")
	}
	if !validText(frame.RequestID) {
		return errors.New("invalid request ID")
	}
	if frame.Channel != ControlChannel && frame.Channel != FilesystemChannel && frame.Channel != RemoteToolChannel && frame.Channel != GitChannel {
		return errors.New("unknown channel")
	}
	if frame.MessageKind != RequestKind && frame.MessageKind != ResponseKind && frame.MessageKind != EventKind && frame.MessageKind != ErrorKind && frame.MessageKind != CancellationKind {
		return errors.New("unknown message kind")
	}
	if enforceTransport && ((transport == Primary && frame.Channel != ControlChannel && frame.Channel != RemoteToolChannel) || (transport == Filesystem && frame.Channel != FilesystemChannel) || (transport == Git && frame.Channel != GitChannel)) {
		return errors.New("channel not allowed")
	}
	return nil
}

func NormalizePlatform(goos, goarch string) (string, error) {
	platform := goos + "-" + goarch
	switch platform {
	case "linux-amd64", "linux-arm64", "darwin-arm64":
		return platform, nil
	default:
		return "", fmt.Errorf("unsupported platform %s", platform)
	}
}

func validText(value string) bool {
	return len(value) > 0 && len(value) <= MaximumTextFieldBytes && !strings.ContainsAny(value, "\x00\n")
}
func validCapability(value Capability) bool {
	return value == Control || value == FilesystemTransport || value == RemoteToolIngress || value == TmuxNotifications || value == GitTransport || value == GitHubHTTP
}
func isLowerSHA256(value string) bool {
	if len(value) != 64 {
		return false
	}
	for _, ch := range value {
		if !(ch >= '0' && ch <= '9') && !(ch >= 'a' && ch <= 'f') {
			return false
		}
	}
	return true
}
