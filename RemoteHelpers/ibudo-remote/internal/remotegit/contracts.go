package remotegit

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
)

const ChunkBytes = 32 * 1024
const MaximumInputBytes = 64 * 1024 * 1024

type Request struct {
	Method        string            `json:"method"`
	CorrelationID string            `json:"correlationID,omitempty"`
	Marker        string            `json:"marker,omitempty"`
	CWD           string            `json:"cwd,omitempty"`
	Repository    string            `json:"repository,omitempty"`
	Root          string            `json:"root,omitempty"`
	Arguments     []string          `json:"arguments,omitempty"`
	Environment   map[string]string `json:"environment,omitempty"`
	InputBytes    int64             `json:"inputBytes,omitempty"`
	TimeoutMS     int64             `json:"timeoutMS,omitempty"`
	StdoutLimit   uint64            `json:"stdoutLimit,omitempty"`
	StderrLimit   uint64            `json:"stderrLimit,omitempty"`
	Path          string            `json:"path,omitempty"`
	Offset        int64             `json:"offset,omitempty"`
	MaxBytes      int               `json:"maxBytes,omitempty"`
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
	Repositories    []Repository `json:"repositories,omitempty"`
	ExitCode        int          `json:"exitCode"`
	DidStart        bool         `json:"didStart"`
	TimedOut        bool         `json:"timedOut"`
	Cancelled       bool         `json:"cancelled"`
	StdoutTruncated bool         `json:"stdoutTruncated"`
	StderrTruncated bool         `json:"stderrTruncated"`
	Code            string       `json:"code,omitempty"`
	Data            []byte       `json:"data,omitempty"`
	Size            int64        `json:"size,omitempty"`
	Kind            string       `json:"kind,omitempty"`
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
