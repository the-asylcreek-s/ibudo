package hostapi

import "encoding/json"

const Version = 1

const PayloadLimit = 2 * 1024 * 1024

type Domain string

const (
	DomainSession        Domain = "session"
	DomainComposer       Domain = "composer"
	DomainSnippets       Domain = "snippets"
	DomainSSHProfiles    Domain = "sshProfiles"
	DomainSSHConnections Domain = "sshConnections"
	DomainServers        Domain = "servers"
	DomainActivity       Domain = "activity"
	DomainGitHub         Domain = "github"
	DomainStorage        Domain = "storage"
	// DomainTerminalPolicy wakes viewers when the owner publishes a new terminal policy.
	DomainTerminalPolicy Domain = "terminalPolicy"
	DomainNetwork        Domain = "network"
	// DomainTools is announced through Info.ChangeDomains. It has its own counter, not the host
	// revision: a tool context update must not advance the cursor every other waiter holds.
	DomainTools Domain = "tools"
)

type Request struct {
	Version  int             `json:"version"`
	ID       string          `json:"id"`
	Identity *Identity       `json:"identity,omitempty"`
	Method   string          `json:"method"`
	Payload  json.RawMessage `json:"payload"`
}

type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Phase   string `json:"phase,omitempty"`
}

type Response struct {
	Version  int             `json:"version"`
	ID       string          `json:"id"`
	Identity Identity        `json:"identity"`
	Revision uint64          `json:"revision"`
	Result   json.RawMessage `json:"result,omitempty"`
	Error    *Error          `json:"error,omitempty"`
}

type Program struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Command     string `json:"command"`
	Folder      string `json:"folder,omitempty"`
	OpenIn      string `json:"openIn"`
	CloseOnQuit bool   `json:"closeOnQuit"`
}

// NetworkAddress is one address a server can be reached at.
type NetworkAddress struct {
	Address string `json:"address"`
	Kind    string `json:"kind"` // lan or vpn
}

// NetworkInfo is how to reach a server without SSH.
type NetworkInfo struct {
	Port      int              `json:"port"`
	Key       string           `json:"key"`
	Addresses []NetworkAddress `json:"addresses"`
}

type Info struct {
	DeviceKind         string   `json:"deviceKind,omitempty"`
	Hostname           string   `json:"hostname"`
	Home               string   `json:"home"`
	OS                 string   `json:"os"`
	Methods            []string `json:"methods"`
	ServerOwnedStorage bool     `json:"serverOwnedStorage"`
	DirectOwnerGUI     bool     `json:"directOwnerGUI"`
	HostDefaults       bool     `json:"hostDefaults"`
	// ChangeDomains lists the domains announced for optional use (tools, terminalPolicy); clients poll for any
	// not listed. The host-revision domains, such as snippets and sshProfiles, are always accepted.
	ChangeDomains     []string `json:"changeDomains,omitempty"`
	SessionCleanup    bool     `json:"sessionLayoutCleanup,omitempty"`
	WhenLastPaneExits string   `json:"whenLastPaneExits"`

	InputAcknowledgements bool      `json:"inputAcknowledgements"`
	Programs              []Program `json:"programs"`
	// Network is present only while the server is listening.
	Network *NetworkInfo `json:"network,omitempty"`
}

const EnvelopeLimit = 2*1024*1024 + 4096

const RequestLimit = 64 * 1024

const hostUploadRequestLimit = 2 * 1024 * 1024

func RequestSizeLimit(method string) int {
	switch method {
	case "files.upload.append", "ssh.upload.append":
		return hostUploadRequestLimit
	case "composer.add":
		return 1 << 20
	default:
		return RequestLimit
	}
}

// Version 3 added the services every panel reads. A version 2 server runs terminals only,
// so it must read as incompatible, not as an outdated build the user may keep.
const TerminalProtocolVersion = 3

// MinimumTerminalProtocolVersion is the oldest terminal protocol this build still speaks.
// Raise it only when the older dialect is dropped.
const MinimumTerminalProtocolVersion = 3

const (
	ViewerVersionLower = "viewer_version_lower"
	RemoteVersionLower = "remote_version_lower"
)

// ProtocolRange is an inclusive range of terminal protocol versions.
type ProtocolRange struct{ Minimum, Current int }

// LocalTerminalProtocol is the range this build speaks.
var LocalTerminalProtocol = ProtocolRange{MinimumTerminalProtocolVersion, TerminalProtocolVersion}

// PeerTerminalProtocol normalises a range a peer advertised. A peer that sent no
// minimum (zero) predates ranges and speaks only its current version. A malformed range is not ok.
func PeerTerminalProtocol(minimum, current int) (ProtocolRange, bool) {
	if minimum == 0 {
		minimum = current
	}
	if minimum < 1 || minimum > current {
		return ProtocolRange{}, false
	}
	return ProtocolRange{minimum, current}, true
}

// TerminalProtocolMismatch compares the viewer's range with the remote's. It returns "" when
// they overlap, else the code naming the side whose highest version is too low.
func TerminalProtocolMismatch(viewer, remote ProtocolRange) string {
	switch {
	case viewer.Current < remote.Minimum:
		return ViewerVersionLower
	case remote.Current < viewer.Minimum:
		return RemoteVersionLower
	default:
		return ""
	}
}
