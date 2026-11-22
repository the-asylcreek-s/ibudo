package sshclient

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"hash"
	"io"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"ibudo-remote/internal/upload"
)

type UploadHeader = upload.Header
type UploadReply = upload.Reply
type UploadError struct {
	Code        string
	Unconfirmed bool
}

func (e *UploadError) Error() string { return e.Code }

type Upload struct {
	stream    io.ReadWriteCloser
	reader    *bufio.Reader
	header    UploadHeader
	digest    hash.Hash
	received  int64
	committed bool
}

func ValidUploadHeader(header UploadHeader) bool {
	if header.ExpectedSize == nil || *header.ExpectedSize < 0 || !validUploadName(header.Basename) || !utf8.ValidString(header.Destination) || !strings.HasPrefix(header.Destination, "/") || len(header.Destination) > 4096 || strings.ContainsRune(header.Destination, 0) || filepath.Clean(header.Destination) != header.Destination {
		return false
	}
	if header.CollisionPolicy != "keepBoth" && header.CollisionPolicy != "replace" && header.CollisionPolicy != "skip" {
		return false
	}
	data, err := json.Marshal(header)
	return err == nil && len(data)+1 <= upload.MaxFrameBytes
}
func validUploadName(name string) bool {
	if name == "" || name == "." || name == ".." || len(name) > 255 || !utf8.ValidString(name) || strings.Contains(name, "/") {
		return false
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			return false
		}
	}
	return true
}
func NewUpload(stream io.ReadWriteCloser, header UploadHeader) (*Upload, error) {
	if !ValidUploadHeader(header) {
		return nil, &UploadError{Code: "invalid_header"}
	}
	u := &Upload{stream: stream, reader: bufio.NewReaderSize(stream, upload.MaxFrameBytes+1), header: header, digest: sha256.New()}
	if err := u.frame(header); err != nil {
		return nil, err
	}
	reply, err := u.reply()
	if err != nil {
		return nil, err
	}
	if reply.Type != "ready" || reply.Bytes != 0 {
		return nil, &UploadError{Code: "protocol_failure"}
	}
	return u, nil
}
func (u *Upload) Close() error { return u.stream.Close() }
func (u *Upload) Append(data []byte) error {
	if u.committed || int64(len(data)) > *u.header.ExpectedSize-u.received {
		return &UploadError{Code: "invalid_size"}
	}
	if err := writeAll(u.stream, data); err != nil {
		return &UploadError{Code: "transfer_failed"}
	}
	u.digest.Write(data)
	u.received += int64(len(data))
	return nil
}
func (u *Upload) Commit(expectedDigest string) (UploadReply, error) {
	if u.committed || u.received != *u.header.ExpectedSize || expectedDigest != hex.EncodeToString(u.digest.Sum(nil)) {
		return UploadReply{}, &UploadError{Code: "checksum_mismatch"}
	}
	u.committed = true
	if err := u.frame(upload.Commit{Type: "commit", OperationID: u.header.OperationID, SHA256: expectedDigest}); err != nil {
		return UploadReply{}, &UploadError{Code: "unconfirmed", Unconfirmed: true}
	}
	reply, err := u.reply()
	if err != nil {
		var remote *UploadError
		if errors.As(err, &remote) && strings.HasPrefix(remote.Code, "remote:") {
			return UploadReply{}, err
		}
		return UploadReply{}, &UploadError{Code: "unconfirmed", Unconfirmed: true}
	}
	if reply.Type != "result" || reply.Bytes != *u.header.ExpectedSize || (reply.Outcome != "uploaded" && reply.Outcome != "skipped") || (reply.Outcome == "skipped" && u.header.CollisionPolicy != "skip") || reply.Path != filepath.Join(u.header.Destination, reply.Basename) || !validUploadResultName(reply.Basename, u.header.Basename, u.header.CollisionPolicy) {
		return UploadReply{}, &UploadError{Code: "unconfirmed", Unconfirmed: true}
	}
	return reply, nil
}
func (u *Upload) frame(value any) error {
	data, err := json.Marshal(value)
	if err != nil || len(data)+1 > upload.MaxFrameBytes {
		return &UploadError{Code: "protocol_failure"}
	}
	return writeAll(u.stream, append(data, '\n'))
}
func writeAll(writer io.Writer, data []byte) error {
	for len(data) > 0 {
		n, err := writer.Write(data)
		if err != nil {
			return err
		}
		if n == 0 {
			return io.ErrShortWrite
		}
		data = data[n:]
	}
	return nil
}
func (u *Upload) reply() (UploadReply, error) {
	var reply UploadReply
	line, err := u.reader.ReadSlice('\n')
	if err != nil || len(line) > upload.MaxFrameBytes || json.Unmarshal(line, &reply) != nil {
		return reply, &UploadError{Code: "protocol_failure"}
	}
	fields := []string{"type", "operationID", "bytes"}
	switch reply.Type {
	case "ready":
	case "result":
		fields = append(fields, "outcome", "basename", "path")
	case "error":
		fields = append(fields, "code")
	default:
		return reply, &UploadError{Code: "protocol_failure"}
	}
	if strictObject(line, &reply, fields...) != nil || reply.OperationID != u.header.OperationID {
		return reply, &UploadError{Code: "protocol_failure"}
	}
	if reply.Type == "error" {
		if reply.Bytes != 0 {
			return reply, &UploadError{Code: "protocol_failure"}
		}
		switch reply.Code {
		case "invalid_header", "destination_unavailable", "create_failed", "cancelled", "transfer_failed", "invalid_commit", "checksum_mismatch", "write_failed", "destination_is_directory", "publish_failed", "collision_limit":
			return reply, &UploadError{Code: "remote:" + reply.Code}
		}
		return reply, &UploadError{Code: "protocol_failure"}
	}
	return reply, nil
}
func validUploadResultName(name, original, policy string) bool {
	if !validUploadName(name) {
		return false
	}
	if name == original {
		return true
	}
	if policy != "keepBoth" {
		return false
	}
	extension := filepath.Ext(original)
	if len(extension) > 64 {
		extension = ""
	}
	if !strings.HasSuffix(name, extension) {
		return false
	}
	stem := strings.TrimSuffix(name, extension)
	marker := strings.LastIndex(stem, " (")
	if marker < 0 || !strings.HasSuffix(stem, ")") {
		return false
	}
	number, err := strconv.Atoi(stem[marker+2 : len(stem)-1])
	if err != nil || number < 1 || number > 9999 {
		return false
	}
	suffix := " (" + strconv.Itoa(number) + ")"
	originalStem := strings.TrimSuffix(original, extension)
	limit := 255 - len(suffix) - len(extension)
	for len(originalStem) > limit {
		_, n := utf8.DecodeLastRuneInString(originalStem)
		originalStem = originalStem[:len(originalStem)-n]
	}
	return name == originalStem+suffix+extension
}

func (i *Installation) UploadCommand() string {
	return i.uploadCommand("internal-upload")
}
func (i *Installation) UploadHomeCommand() string {
	return i.uploadCommand("internal-upload-home")
}
func (i *Installation) uploadCommand(kind string) string {
	script, _ := scripts.ReadFile("scripts/transport.sh")
	command := strings.Replace(string(script), `serve --stdio --transport "$3"`, `"$3"`, 1)
	return strings.Join([]string{"sh", "-c", Quote(command), "sh", Quote(i.Catalog.AppVersion), Quote(i.Artifact.Platform), Quote(kind)}, " ")
}
