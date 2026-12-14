package remotegit

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
)

const ChunkBytes = 32 * 1024
const MaximumInputBytes = 64 * 1024 * 1024

type GitHubRepository struct {
	Host          string `json:"host"`
	NameWithOwner string `json:"nameWithOwner"`
}

type Request struct {
	Context                 string             `json:"context,omitempty"`
	Host                    string             `json:"host,omitempty"`
	HTTPMethod              string             `json:"httpMethod,omitempty"`
	Semantics               string             `json:"semantics,omitempty"`
	ResponseLimit           int64              `json:"responseLimit,omitempty"`
	ResolveSSH              bool               `json:"resolveSSH,omitempty"`
	SSHUser                 string             `json:"sshUser,omitempty"`
	SSHPort                 int                `json:"sshPort,omitempty"`
	GitHubContext           string             `json:"githubContext,omitempty"`
	GitHubFetchRepositories []GitHubRepository `json:"githubFetchRepositories,omitempty"`
	Snapshot                map[string]string  `json:"-"`
	Method                  string             `json:"method"`
	CorrelationID           string             `json:"correlationID,omitempty"`
	Marker                  string             `json:"marker,omitempty"`
	Markers                 []string           `json:"markers,omitempty"`
	CWD                     string             `json:"cwd,omitempty"`
	Repository              string             `json:"repository,omitempty"`
	Root                    string             `json:"root,omitempty"`
	Arguments               []string           `json:"arguments,omitempty"`
	Environment             map[string]string  `json:"environment,omitempty"`
	InputBytes              int64              `json:"inputBytes,omitempty"`
	TimeoutMS               int64              `json:"timeoutMS,omitempty"`
	StdoutLimit             uint64             `json:"stdoutLimit,omitempty"`
	StderrLimit             uint64             `json:"stderrLimit,omitempty"`
	Path                    string             `json:"path,omitempty"`
	Offset                  int64              `json:"offset,omitempty"`
	MaxBytes                int                `json:"maxBytes,omitempty"`
}

type Event struct {
	Kind string `json:"kind"`
	Data []byte `json:"data,omitempty"`
}

type Repository struct {
	Root  string `json:"root"`
	Token string `json:"token"`
}

type Result struct {
	Context         string            `json:"context,omitempty"`
	StatusCode      int               `json:"statusCode,omitempty"`
	Headers         map[string]string `json:"headers,omitempty"`
	Outcome         string            `json:"outcome,omitempty"`
	Failure         string            `json:"failure,omitempty"`
	Hostname        string            `json:"hostname,omitempty"`
	HasStoredLogin  *bool             `json:"hasStoredLogin,omitempty"`
	ConfiguredHost  string            `json:"configuredHost,omitempty"`
	Repositories    []Repository      `json:"repositories,omitempty"`
	ExitCode        int               `json:"exitCode"`
	DidStart        bool              `json:"didStart"`
	TimedOut        bool              `json:"timedOut"`
	Cancelled       bool              `json:"cancelled"`
	StdoutTruncated bool              `json:"stdoutTruncated"`
	StderrTruncated bool              `json:"stderrTruncated"`
	Code            string            `json:"code,omitempty"`
	Data            []byte            `json:"data,omitempty"`
	Size            int64             `json:"size,omitempty"`
	Kind            string            `json:"kind,omitempty"`
	ModTimeNS       int64             `json:"modTimeNS,omitempty"`
	Markers         []MarkerStat      `json:"markers,omitempty"`
}

// MarkerStat is one answer of git.markersStat.
type MarkerStat struct {
	Marker    string `json:"marker"`
	Kind      string `json:"kind"`
	Size      int64  `json:"size,omitempty"`
	ModTimeNS int64  `json:"modTimeNS,omitempty"`
}

func Decode(data []byte, value any) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		return errors.New("invalid_request")
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return errors.New("invalid_request")
	}
	return nil
}
