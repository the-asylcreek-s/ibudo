// Package upload implements one explicitly committed file upload per process.
package upload

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"

	"ibudo-remote/internal/remotefs"
)

const MaxFrameBytes = 8192
const maxNameBytes = 255
const maxPathBytes = 4096

var uuid = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

type Header struct {
	OperationID     string `json:"operationID"`
	Destination     string `json:"destination"`
	Basename        string `json:"basename"`
	ExpectedSize    *int64 `json:"expectedSize"`
	CollisionPolicy string `json:"collisionPolicy"`
	Executable      bool   `json:"executable,omitempty"`
}

type Commit struct {
	Type        string `json:"type"`
	OperationID string `json:"operationID"`
	SHA256      string `json:"sha256"`
}

type Reply struct {
	Type        string `json:"type"`
	OperationID string `json:"operationID,omitempty"`
	Outcome     string `json:"outcome,omitempty"`
	Basename    string `json:"basename,omitempty"`
	Path        string `json:"path,omitempty"`
	Bytes       int64  `json:"bytes"`
	Code        string `json:"code,omitempty"`
}

func validPath(path string) bool {
	return utf8.ValidString(path) && len(path) <= maxPathBytes && filepath.IsAbs(path) && !strings.ContainsRune(path, 0)
}

func validName(name string) bool {
	if name == "" || name == "." || name == ".." || len(name) > maxNameBytes || !utf8.ValidString(name) || strings.Contains(name, "/") {
		return false
	}
	for _, c := range name {
		if unicode.IsControl(c) {
			return false
		}
	}
	return true
}

func readFrame(reader *bufio.Reader, value any) error {
	line, err := reader.ReadSlice('\n')
	if err != nil || len(line) > MaxFrameBytes || !utf8.Valid(line) {
		return errors.New("invalid_frame")
	}
	decoder := json.NewDecoder(bytes.NewReader(line))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(value); err != nil {
		return errors.New("invalid_frame")
	}
	if decoder.Decode(new(any)) != io.EOF {
		return errors.New("invalid_frame")
	}
	return nil
}

func writeReply(output io.Writer, reply Reply) error {
	data, err := json.Marshal(reply)
	if err != nil || len(data)+1 > MaxFrameBytes {
		return errors.New("response_failed")
	}
	_, err = output.Write(append(data, '\n'))
	if err != nil {
		return errors.New("response_failed")
	}
	return nil
}

// Run requires input to be closed by the caller when ctx is cancelled.
func Run(ctx context.Context, input io.Reader, output io.Writer) error {
	reader := bufio.NewReaderSize(input, MaxFrameBytes)
	var header Header
	fail := func(code string) error {
		id := header.OperationID
		if !uuid.MatchString(id) {
			id = ""
		}
		_ = writeReply(output, Reply{Type: "error", OperationID: id, Code: code})
		return errors.New(code)
	}
	if readFrame(reader, &header) != nil {
		return fail("invalid_header")
	}
	if !uuid.MatchString(header.OperationID) || !validPath(header.Destination) || filepath.Clean(header.Destination) != header.Destination || !validName(header.Basename) || header.ExpectedSize == nil || *header.ExpectedSize < 0 {
		return fail("invalid_header")
	}
	if header.CollisionPolicy != "keepBoth" && header.CollisionPolicy != "replace" && header.CollisionPolicy != "skip" {
		return fail("invalid_header")
	}
	// Bound even JSON-escaped response paths before creating anything.
	probe, _ := json.Marshal(Reply{Type: "result", OperationID: header.OperationID, Outcome: "uploaded", Basename: header.Basename, Path: filepath.Join(header.Destination, header.Basename), Bytes: *header.ExpectedSize})
	if len(probe)+64 > MaxFrameBytes {
		return fail("invalid_header")
	}
	root, err := os.OpenRoot(header.Destination)
	if err != nil {
		return fail("destination_unavailable")
	}
	defer root.Close()
	partial := ".ibudo-upload-" + rand.Text() + ".partial"
	mode := os.FileMode(0600)
	if header.Executable {
		mode = 0700
	}
	file, err := root.OpenFile(partial, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return fail("create_failed")
	}
	defer root.Remove(partial)
	defer file.Close()
	if ctx.Err() != nil {
		return fail("cancelled")
	}
	if err := writeReply(output, Reply{Type: "ready", OperationID: header.OperationID}); err != nil {
		return err
	}
	digest := sha256.New()
	copied, err := io.CopyBuffer(io.MultiWriter(file, digest), io.LimitReader(reader, *header.ExpectedSize), make([]byte, 64*1024))
	if ctx.Err() != nil {
		return fail("cancelled")
	}
	if err != nil || copied != *header.ExpectedSize {
		return fail("transfer_failed")
	}
	var commit Commit
	if readFrame(reader, &commit) != nil || commit.Type != "commit" || commit.OperationID != header.OperationID {
		return fail("invalid_commit")
	}
	if commit.SHA256 != hex.EncodeToString(digest.Sum(nil)) {
		return fail("checksum_mismatch")
	}
	if err := file.Sync(); err != nil {
		return fail("write_failed")
	}
	if err := file.Close(); err != nil {
		return fail("write_failed")
	}
	if ctx.Err() != nil {
		return fail("cancelled")
	}
	name, outcome, code := publish(root, partial, header.Basename, header.CollisionPolicy)
	if code != "" {
		return fail(code)
	}
	// Remove the private link before acknowledging publication.
	_ = root.Remove(partial)
	return writeReply(output, Reply{Type: "result", OperationID: header.OperationID, Outcome: outcome, Basename: name, Path: filepath.Join(header.Destination, name), Bytes: copied})
}

func publish(root *os.Root, partial, name, policy string) (string, string, string) {
	if policy == "replace" {
		info, err := root.Lstat(name)
		if err == nil && info.IsDir() {
			return "", "", "destination_is_directory"
		}
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return "", "", "publish_failed"
		}
		// Rename replaces a symlink entry itself and atomically refuses directories.
		if err := root.Rename(partial, name); err != nil {
			return "", "", "publish_failed"
		}
		return name, "uploaded", ""
	}
	for attempt := 0; attempt < 10000; attempt++ {
		candidate := name
		if attempt > 0 {
			candidate = numberedName(name, attempt)
		}
		err := remotefs.PublishFree(root, partial, candidate)
		if err == nil {
			return candidate, "uploaded", ""
		}
		if !errors.Is(err, os.ErrExist) {
			return "", "", "publish_failed"
		}
		if policy == "skip" {
			return name, "skipped", ""
		}
	}
	return "", "", "collision_limit"
}

func numberedName(name string, number int) string {
	suffix := fmt.Sprintf(" (%d)", number)
	extension := filepath.Ext(name)
	stem := strings.TrimSuffix(name, extension)
	// Very long extensions are treated as part of the stem.
	if len(extension) > 64 {
		stem, extension = name, ""
	}
	limit := maxNameBytes - len(suffix) - len(extension)
	for len(stem) > limit {
		_, size := utf8.DecodeLastRuneInString(stem)
		stem = stem[:len(stem)-size]
	}
	return stem + suffix + extension
}

func Home(output io.Writer, home string) error {
	if !validPath(home) {
		return errors.New("home_unavailable")
	}
	data, err := json.Marshal(struct {
		Home string `json:"home"`
	}{home})
	if err != nil || len(data)+1 > MaxFrameBytes {
		return errors.New("home_unavailable")
	}
	if _, err = output.Write(append(data, '\n')); err != nil {
		return errors.New("response_failed")
	}
	return nil
}
