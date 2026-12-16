package remotetool

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"path"
	"strings"
	"unicode"
	"unicode/utf8"
)

const MaximumBytes = 32768

// MaximumSnapshotBytes is the largest tool.snapshot the service publishes and Decode accepts.
const MaximumSnapshotBytes = 60 * 1024
const MaximumCommentBytes = 512 * 1024
const CommentMethod = "tool.nvim.comment"
const OpenInIbudoMethod = "tool.nvim.open_in_ibudo"

func IsEditorRequest(method string) bool {
	return method == CommentMethod || method == OpenInIbudoMethod
}

type SessionAddress struct {
	RemoteCapabilitySessionID string `json:"remoteCapabilitySessionID"`
	PaneContentID             string `json:"paneContentID"`
	ConnectionGeneration      string `json:"connectionGeneration"`
}
type Address struct {
	SessionAddress
	ToolKind       string `json:"toolKind"`
	ToolInstanceID string `json:"toolInstanceID"`
	ToolGeneration uint64 `json:"toolGeneration"`
}
type Target struct {
	Kind     string `json:"kind"`
	ID       string `json:"id"`
	Name     string `json:"name"`
	Subtitle string `json:"subtitle,omitempty"`
}
type Tmux struct {
	ServerID  string   `json:"serverID"`
	SessionID string   `json:"sessionID"`
	WindowID  string   `json:"windowID"`
	PaneID    string   `json:"paneID"`
	Targets   []Target `json:"targets"`
}
type Registration struct {
	IsCurrent              bool     `json:"isCurrent"`
	TmuxPaneID             string   `json:"tmuxPaneID,omitempty"`
	Address                Address  `json:"address"`
	RegistrationID         string   `json:"registrationID"`
	RegistrationGeneration uint64   `json:"registrationGeneration"`
	CapabilityID           string   `json:"capabilityID"`
	CWD                    *string  `json:"cwd"`
	CurrentFile            *string  `json:"currentFile"`
	Buffers                []string `json:"buffers"`
	Tmux                   *Tmux    `json:"tmux,omitempty"`
	Capabilities           []string `json:"capabilities"`
}
type Snapshot struct {
	Method        string         `json:"method"`
	Address       SessionAddress `json:"address"`
	Revision      uint64         `json:"revision"`
	Registrations []Registration `json:"registrations"`
}
type Configuration struct {
	Method  string         `json:"method"`
	Address SessionAddress `json:"address"`
	Channel string         `json:"channel"`
	// NvimDiscovery and TmuxDiscovery false ask the helper not to look for that unconfigured
	// tool; absent means on.
	NvimDiscovery *bool `json:"nvimDiscovery,omitempty"`
	TmuxDiscovery *bool `json:"tmuxDiscovery,omitempty"`
}

// NvimDiscoveryEnabled reports whether the helper should discover unconfigured nvim.
func (c Configuration) NvimDiscoveryEnabled() bool { return c.NvimDiscovery == nil || *c.NvimDiscovery }

// TmuxDiscoveryEnabled reports whether the helper should discover unconfigured tmux.
func (c Configuration) TmuxDiscoveryEnabled() bool { return c.TmuxDiscovery == nil || *c.TmuxDiscovery }

type Comment struct {
	CommentID    string `json:"comment_id"`
	Path         string `json:"path"`
	StartLine    int    `json:"start_line"`
	EndLine      int    `json:"end_line"`
	SelectedText string `json:"selected_text"`
	CommentText  string `json:"comment_text"`
}

type Request struct {
	Comment                *Comment `json:"comment,omitempty"`
	ForegroundProcessID    int      `json:"foregroundProcessID,omitempty"`
	ProcessID              int      `json:"processID,omitempty"`
	TmuxPaneID             string   `json:"tmuxPaneID,omitempty"`
	Method                 string   `json:"method"`
	Address                Address  `json:"address"`
	RegistrationID         string   `json:"registrationID,omitempty"`
	RegistrationGeneration uint64   `json:"registrationGeneration,omitempty"`
	CapabilityID           string   `json:"capabilityID,omitempty"`
	Sequence               uint64   `json:"sequence,omitempty"`
	CWD                    *string  `json:"cwd,omitempty"`
	CurrentFile            *string  `json:"currentFile,omitempty"`
	Buffers                []string `json:"buffers,omitempty"`
	Tmux                   *Tmux    `json:"tmux,omitempty"`
	SocketPath             string   `json:"socketPath,omitempty"`
	ClientID               string   `json:"clientID,omitempty"`
	RPCPath                string   `json:"rpcPath,omitempty"`
	OpenMode               string   `json:"openMode,omitempty"`
	TargetKind             string   `json:"targetKind,omitempty"`
	TargetID               string   `json:"targetID,omitempty"`
	AbsoluteRemotePath     string   `json:"absoluteRemotePath,omitempty"`
}

func Decode(data []byte, value any) error {
	return decode(data, value, false)
}

// DecodeForwardedEditorRequest accepts cwd metadata captured by the helper.
func DecodeForwardedEditorRequest(data []byte, request *Request) error {
	return decode(data, request, true)
}

func decode(data []byte, value any, forwarded bool) error {
	if len(data) == 0 || len(data) > MaximumCommentBytes {
		return errors.New("invalid_tool_message")
	}
	if len(data) > MaximumBytes {
		var envelope struct {
			Method  string `json:"method"`
			Request *struct {
				Method string `json:"method"`
			} `json:"request"`
		}
		if json.Unmarshal(data, &envelope) != nil {
			return errors.New("invalid_tool_message")
		}
		comment := envelope.Method == CommentMethod || (envelope.Request != nil && envelope.Request.Method == CommentMethod)
		snapshot := envelope.Method == "tool.snapshot" && len(data) <= MaximumSnapshotBytes
		if !comment && !snapshot {
			return errors.New("invalid_tool_message")
		}
	}
	if err := uniqueJSON(data); err != nil {
		return err
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if decoder.Decode(value) != nil {
		return errors.New("invalid_tool_message")
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return errors.New("invalid_tool_message")
	}
	if request, ok := value.(*Request); ok {
		return validateKeys(data, request.Method, forwarded)
	}
	return nil
}
func validateKeys(data []byte, method string, forwarded bool) error {
	keys := map[string]json.RawMessage{}
	if json.Unmarshal(data, &keys) != nil {
		return errors.New("invalid_tool_message")
	}
	allowed := map[string]bool{"method": true, "address": true}
	add := func(names ...string) {
		for _, name := range names {
			allowed[name] = true
		}
	}
	switch method {
	case CommentMethod, OpenInIbudoMethod:
		add("registrationID", "registrationGeneration", "capabilityID", "sequence")
		if method == CommentMethod {
			add("comment")
		} else {
			add("absoluteRemotePath")
		}
		if forwarded {
			add("cwd")
		}
	case "tool.register":
		add("cwd", "tmux", "socketPath", "clientID", "rpcPath", "processID", "foregroundProcessID", "tmuxPaneID", "currentFile", "buffers")
	case "tool.context.update":
		add("registrationID", "registrationGeneration", "capabilityID", "sequence", "foregroundProcessID", "cwd", "tmux", "currentFile", "buffers")
	case "tool.heartbeat", "tool.unregister", "context.current":
		add("registrationID", "registrationGeneration", "capabilityID", "sequence")
	case "tool.tmux.select":
		add("registrationID", "registrationGeneration", "capabilityID", "targetKind", "targetID")
	case "tool.nvim.open":
		add("registrationID", "registrationGeneration", "capabilityID", "absoluteRemotePath", "openMode")
	default:
		return errors.New("unsupported_method")
	}
	for key := range keys {
		if !allowed[key] {
			return errors.New("invalid_tool_message")
		}
	}
	return nil
}
func text(value string) bool {
	return len(value) > 0 && len(value) <= 256 && utf8.ValidString(value) && !hasControls(value)
}
func validSession(a SessionAddress) bool {
	return text(a.RemoteCapabilitySessionID) && text(a.PaneContentID) && text(a.ConnectionGeneration)
}
func validAddress(a Address) bool {
	return validSession(a.SessionAddress) && text(a.ToolInstanceID) && a.ToolGeneration > 0 && (a.ToolKind == "tmux" || a.ToolKind == "nvim")
}

// ValidPath says whether value is a path a registration may carry: absolute, clean, bounded.
func ValidPath(value string) bool { return validPath(value) }

func validPath(value string) bool {
	return len(value) > 0 && len(value) <= 4096 && utf8.ValidString(value) && strings.HasPrefix(value, "/") && path.Clean(value) == value && !hasControls(value)
}
func validID(value string, prefix byte) bool {
	if len(value) < 2 || len(value) > 32 || value[0] != prefix {
		return false
	}
	for _, c := range value[1:] {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}
func validTmux(t *Tmux) bool {
	return t != nil && text(t.ServerID) && validID(t.SessionID, '$') && validID(t.WindowID, '@') && validID(t.PaneID, '%')
}

func hasControls(value string) bool {
	for _, r := range value {
		if unicode.IsControl(r) {
			return true
		}
	}
	return false
}
func uniqueJSON(data []byte) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	var consume func(int) error
	consume = func(depth int) error {
		if depth > 16 {
			return errors.New("invalid_tool_message")
		}
		token, err := decoder.Token()
		if err != nil {
			return err
		}
		delimiter, ok := token.(json.Delim)
		if !ok {
			return nil
		}
		if delimiter == '{' {
			seen := map[string]bool{}
			for decoder.More() {
				key, err := decoder.Token()
				if err != nil {
					return err
				}
				name, ok := key.(string)
				if !ok || seen[name] {
					return errors.New("invalid_tool_message")
				}
				seen[name] = true
				if err := consume(depth + 1); err != nil {
					return err
				}
			}
		} else if delimiter == '[' {
			for decoder.More() {
				if err := consume(depth + 1); err != nil {
					return err
				}
			}
		} else {
			return errors.New("invalid_tool_message")
		}
		_, err = decoder.Token()
		return err
	}
	if err := consume(0); err != nil {
		return errors.New("invalid_tool_message")
	}
	if _, err := decoder.Token(); !errors.Is(err, io.EOF) {
		return errors.New("invalid_tool_message")
	}
	return nil
}
