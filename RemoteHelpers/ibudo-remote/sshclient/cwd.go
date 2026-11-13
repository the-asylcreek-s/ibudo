package sshclient

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"strings"
	"unicode/utf8"
)

type CWDChannel struct {
	secret  [32]byte
	locator [16]byte
}

func NewCWDChannel() (*CWDChannel, error) {
	c := &CWDChannel{}
	if _, err := rand.Read(c.secret[:]); err != nil {
		return nil, err
	}
	if _, err := rand.Read(c.locator[:]); err != nil {
		return nil, err
	}
	return c, nil
}
func (c *CWDChannel) Locator() string { return hex.EncodeToString(c.locator[:]) }
func (c *CWDChannel) Configuration() string {
	return "v1." + base64.RawURLEncoding.EncodeToString(c.secret[:]) + "." + base64.RawURLEncoding.EncodeToString(c.locator[:])
}
func (c *CWDChannel) Clear() { clear(c.secret[:]); clear(c.locator[:]) }

type CWDEvent struct {
	Method                  string `json:"method"`
	ConfigurationGeneration uint64 `json:"configurationGeneration"`
	ReporterID              string `json:"reporterInstanceID"`
	Sequence                uint64 `json:"reportSequence"`
	Shell                   string `json:"shell"`
	Path                    string `json:"path,omitempty"`
	InvalidCurrent          bool   `json:"invalidCurrent,omitempty"`
}

func DecodeCWDEvent(frame Frame) (CWDEvent, error) {
	var event CWDEvent
	if frame.Channel != RemoteToolChannel || frame.MessageKind != "event" || frame.Sequence != 0 || len(frame.RequestID) != 36 || !strings.HasPrefix(frame.RequestID, "cwd-") {
		return event, ErrProtocol
	}
	if _, err := hex.DecodeString(frame.RequestID[4:]); err != nil || frame.RequestID != strings.ToLower(frame.RequestID) {
		return event, ErrProtocol
	}
	fields := []string{"method", "configurationGeneration", "reporterInstanceID", "reportSequence", "shell", "path"}
	if strictObject(frame.Payload, &event, fields...) != nil {
		fields[5] = "invalidCurrent"
		if strictObject(frame.Payload, &event, fields...) != nil || !event.InvalidCurrent {
			return event, ErrProtocol
		}
	}
	if event.Method != "shell.cwd.report" || event.ConfigurationGeneration == 0 || (event.Shell != "bash" && event.Shell != "zsh") || len(event.ReporterID) == 0 || len(event.ReporterID) > 256 {
		return event, ErrProtocol
	}
	for _, r := range event.ReporterID {
		if !(r >= 'a' && r <= 'z') && !(r >= 'A' && r <= 'Z') && !(r >= '0' && r <= '9') && !strings.ContainsRune("._-", r) {
			return event, ErrProtocol
		}
	}
	if !event.InvalidCurrent && (!utf8.ValidString(event.Path) || len(event.Path) > 4096 || !strings.HasPrefix(event.Path, "/") || strings.ContainsRune(event.Path, 0)) {
		return event, ErrProtocol
	}
	return event, nil
}

// CWDState accepts only the configured authenticated helper generation. Its
// snapshot contains reported facts, never the private reporter channel secret.
type CWDState struct {
	Generation uint64
	Current    *CWDEvent
	active     string
	sequence   uint64
	retired    map[string]bool
}

func (s *CWDState) Accept(event CWDEvent) bool {
	if event.ConfigurationGeneration != s.Generation {
		return false
	}
	if event.ReporterID == s.active {
		if event.Sequence <= s.sequence {
			return false
		}
		s.sequence = event.Sequence
		if event.InvalidCurrent {
			s.Current = nil
		} else {
			s.Current = &event
		}
		return true
	}
	if s.retired[event.ReporterID] || event.Sequence != 0 {
		return false
	}
	if len(s.retired) >= 64 {
		s.Current = nil
		return true
	}
	if event.InvalidCurrent {
		return false
	}
	if s.retired == nil {
		s.retired = map[string]bool{}
	}
	if s.active != "" {
		s.retired[s.active] = true
	}
	s.active, s.sequence, s.Current = event.ReporterID, event.Sequence, &event
	return true
}
