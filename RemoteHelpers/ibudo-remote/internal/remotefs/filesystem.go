package remotefs

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"unicode"
	"unicode/utf8"
)

const MaximumEntries = 1024
const MaximumPayloadBytes = 512 * 1024
const MaximumReadBytes = 65536
const maximumHostReadBytes = 1 << 20
const maximumHostReadPayloadBytes = 2 << 20

type request struct {
	Method           string  `json:"method"`
	Root             string  `json:"root"`
	Path             string  `json:"path"`
	Offset           *int64  `json:"offset"`
	MaxBytes         *int    `json:"max_bytes"`
	Encoding         *string `json:"encoding"`
	ExpectedRevision *string `json:"expected_revision"`
	// Executable asks for ByteReadResult.Executable, which v0.5.0 viewers reject over SSH.
	Executable bool `json:"executable"`
}
type Metadata struct {
	Kind string `json:"kind"`
	Size int64  `json:"size"`
}
type Entry struct {
	Name string `json:"name"`
	Metadata
}
type ReadResult struct {
	Metadata
	Offset   int64   `json:"offset"`
	Text     *string `json:"text"`
	IsBinary bool    `json:"isBinary"`
	HasMore  bool    `json:"hasMore"`
}

type ByteReadResult struct {
	Metadata
	Offset   int64  `json:"offset"`
	Encoding string `json:"encoding"`
	Data     []byte `json:"data"`
	Revision string `json:"revision"`
	HasMore  bool   `json:"hasMore"`
	// Executable is the owner-execute bit, the only permission a copy keeps.
	Executable bool `json:"executable,omitempty"`
}

func ExecuteContext(ctx context.Context, payload []byte) ([]byte, string) {
	return execute(ctx, payload, false)
}

func execute(ctx context.Context, payload []byte, host bool) ([]byte, string) {
	var req request
	if !decodeRequest(payload, &req) || req.Method == "" {
		return nil, "invalid_path"
	}
	if req.Method != "fs.list" && req.Method != "fs.stat" && req.Method != "fs.read" && req.Method != "fs.resolve" && req.Method != "fs.mkdir" {
		return nil, "unsupported_method"
	}
	if !validPath(req.Root) || !validPath(req.Path) {
		return nil, "invalid_path"
	}
	if req.Method == "fs.resolve" {
		return resolve(req.Path)
	}
	if req.Method == "fs.mkdir" {
		return Mkdir(req.Path)
	}
	if req.Path != req.Root && !strings.HasPrefix(req.Path, strings.TrimSuffix(req.Root, "/")+"/") {
		return nil, "invalid_path"
	}
	readLimit, payloadLimit := MaximumReadBytes, MaximumPayloadBytes
	if host && req.Method == "fs.read" && req.Encoding != nil && *req.Encoding == "base64" {
		readLimit, payloadLimit = maximumHostReadBytes, maximumHostReadPayloadBytes
	}
	if req.Method == "fs.read" && (req.Offset == nil || *req.Offset < 0 || req.MaxBytes == nil || *req.MaxBytes < 1 || *req.MaxBytes > readLimit || *req.Offset > math.MaxInt64-int64(*req.MaxBytes)) {
		return nil, "invalid_path"
	}
	root, err := os.OpenRoot(req.Root)
	if err != nil {
		return nil, errorCode(err)
	}
	defer root.Close()
	name := strings.TrimPrefix(strings.TrimPrefix(req.Path, req.Root), "/")
	if name == "" {
		name = "."
	}
	var value any
	switch req.Method {
	case "fs.stat":
		info, err := root.Lstat(name)
		if err != nil {
			return nil, errorCode(err)
		}
		value = metadata(info)
	case "fs.list":
		value, err = list(root, name, req.Path)
	case "fs.read":
		value, err = read(root, name, *req.Offset, *req.MaxBytes, req.Encoding, req.ExpectedRevision, host || req.Executable)
	}
	if err != nil {
		return nil, errorCode(err)
	}
	encoded, err := json.Marshal(value)
	if err != nil {
		return nil, "internal_error"
	}
	if len(encoded) > payloadLimit {
		return nil, "too_large"
	}
	return encoded, ""
}

// resolve follows every symlink of a path the user clicked or opened, wherever it leads, so a
// preview can be rooted at the target. It returns metadata only and has no root to stay inside:
// `root` just names the session the request came through.
func resolve(path string) ([]byte, string) {
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		// A link loop surfaces as a plain "too many links" error.
		if code := errorCode(err); code != "internal_error" {
			return nil, code
		}
		return nil, "invalid_path"
	}
	info, err := os.Stat(resolved)
	if err != nil {
		return nil, errorCode(err)
	}
	kind := "other"
	switch {
	case info.Mode().IsRegular():
		kind = "file"
	case info.IsDir():
		kind = "directory"
	}
	if !validPath(resolved) {
		return nil, "invalid_path"
	}
	encoded, err := json.Marshal(struct {
		Path string `json:"path"`
		Kind string `json:"kind"`
	}{resolved, kind})
	if err != nil {
		return nil, "internal_error"
	}
	return encoded, ""
}

// Mkdir creates one folder and returns its fs.stat metadata. Like an upload it follows symlinks on
// the way to the parent, so it has no root to stay inside.
func Mkdir(path string) ([]byte, string) {
	if !validPath(path) || path == "/" {
		return nil, "invalid_path"
	}
	// The trailing slash makes a file in the parent's place fail with ENOTDIR; OpenRoot's own check
	// returns an error that errorCode cannot tell apart.
	root, err := os.OpenRoot(filepath.Dir(path) + "/")
	if err != nil {
		return nil, errorCode(err)
	}
	defer root.Close()
	name := filepath.Base(path)
	mkdirErr := root.Mkdir(name, 0777)
	if mkdirErr != nil && !errors.Is(mkdirErr, os.ErrExist) {
		return nil, errorCode(mkdirErr)
	}
	info, err := root.Lstat(name)
	if err != nil {
		return nil, errorCode(err)
	}
	if mkdirErr != nil {
		if info.IsDir() {
			return nil, "exists"
		}
		return nil, "not_directory"
	}
	encoded, err := json.Marshal(metadata(info))
	if err != nil {
		return nil, "internal_error"
	}
	return encoded, ""
}

func decodeRequest(payload []byte, req *request) bool {
	if !utf8.Valid(payload) {
		return false
	}
	decoder := json.NewDecoder(bytes.NewReader(payload))
	token, err := decoder.Token()
	if err != nil || token != json.Delim('{') {
		return false
	}
	seen := map[string]bool{}
	for decoder.More() {
		token, err := decoder.Token()
		key, ok := token.(string)
		if err != nil || !ok || seen[key] {
			return false
		}
		seen[key] = true
		var destination any
		switch key {
		case "method":
			destination = &req.Method
		case "root":
			destination = &req.Root
		case "path":
			destination = &req.Path
		case "offset":
			destination = &req.Offset
		case "max_bytes":
			destination = &req.MaxBytes
		case "encoding":
			destination = &req.Encoding
		case "expected_revision":
			destination = &req.ExpectedRevision
		case "executable":
			destination = &req.Executable
		default:
			return false
		}
		if decoder.Decode(destination) != nil {
			return false
		}
	}
	if _, err := decoder.Token(); err != nil {
		return false
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return false
	}
	if seen["encoding"] && (req.Encoding == nil || *req.Encoding != "base64") {
		return false
	}
	if seen["expected_revision"] && (req.ExpectedRevision == nil || !validRevision(*req.ExpectedRevision) || req.Encoding == nil) {
		return false
	}
	if seen["executable"] && req.Encoding == nil {
		return false
	}
	if req.Encoding != nil && req.Offset != nil && *req.Offset > 0 && req.ExpectedRevision == nil {
		return false
	}
	return req.Method == "fs.read" || (!seen["offset"] && !seen["max_bytes"] && !seen["encoding"] && !seen["expected_revision"] && !seen["executable"])
}

func validRevision(value string) bool {
	if len(value) != 64 {
		return false
	}
	decoded, err := hex.DecodeString(value)
	return err == nil && hex.EncodeToString(decoded) == value
}

func validPath(value string) bool {
	if value == "" || len(value) > 4096 || !utf8.ValidString(value) || !strings.HasPrefix(value, "/") || path.Clean(value) != value {
		return false
	}
	for _, char := range value {
		if unicode.IsControl(char) {
			return false
		}
	}
	return true
}

func metadata(info os.FileInfo) Metadata {
	kind := "other"
	switch {
	case info.Mode().IsRegular():
		kind = "file"
	case info.IsDir():
		kind = "directory"
	case info.Mode()&os.ModeSymlink != 0:
		kind = "symlink"
	}
	return Metadata{Kind: kind, Size: max(0, info.Size())}
}

var errTooLarge = errors.New("too_large")
var errInvalidPath = errors.New("invalid_path")
var errFileChanged = errors.New("file_changed")
var errUnsupportedEncoding = errors.New("unsupported_encoding")

// maximumListedEntries matches the file tree's row limit, so a large folder shows its first rows
// instead of an error. maximumListScan bounds how many names one listing reads to pick them.
const maximumListedEntries = 2000
const maximumListScan = 32000

// listedBudgetBytes keeps the encoded listing inside MaximumPayloadBytes, whatever the names are.
const listedBudgetBytes = MaximumPayloadBytes - 16*1024

type listedEntry struct {
	Entry
	Modified float64 `json:"modified"`
}

type listing struct {
	Entries []listedEntry `json:"entries"`
	// Truncated says the folder holds more than Entries shows; Total counts the names read,
	// at most maximumListScan.
	Truncated bool `json:"truncated"`
	Total     int  `json:"total"`
	// Omitted names children whose path no request could carry, such as Finder's `Icon\r`.
	Omitted []string `json:"omitted,omitempty"`
}

func list(root *os.Root, name, absolute string) (any, error) {
	file, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if !info.IsDir() {
		return nil, syscall.ENOTDIR
	}
	children, err := file.ReadDir(maximumListScan + 1)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, err
	}
	total, truncated := len(children), false
	if total > maximumListScan {
		total, truncated = maximumListScan, true
	}
	// Order by name before any per-entry stat, so only the rows that are kept cost one.
	sort.Slice(children, func(i, j int) bool {
		a, b := children[i], children[j]
		if a.IsDir() != b.IsDir() {
			return a.IsDir()
		}
		x, y := strings.ToLower(a.Name()), strings.ToLower(b.Name())
		if x != y {
			return x < y
		}
		return a.Name() < b.Name()
	})
	entries := make([]listedEntry, 0, min(len(children), maximumListedEntries))
	var omitted []string
	budget := 0
	for _, child := range children {
		if len(entries) == maximumListedEntries {
			truncated = true
			break
		}
		// Conservative JSON escape bound: each byte can expand up to 6 bytes (\u00XX).
		if budget += len(child.Name())*6 + 96; budget > listedBudgetBytes {
			truncated = true
			break
		}
		if !validPath(path.Join(absolute, child.Name())) {
			omitted = append(omitted, child.Name())
			continue
		}
		info, err := child.Info()
		if err != nil {
			return nil, err
		}
		entries = append(entries, listedEntry{Entry{Name: child.Name(), Metadata: metadata(info)}, float64(info.ModTime().UnixNano()) / 1e9})
	}
	return listing{Entries: entries, Truncated: truncated, Total: total, Omitted: omitted}, nil
}

func read(root *os.Root, name string, offset int64, count int, encoding, expectedRevision *string, reportExecutable bool) (any, error) {
	info, err := root.Lstat(name)
	if err != nil {
		return nil, err
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return nil, errInvalidPath
	}
	file, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err = file.Stat()
	if err != nil {
		return nil, err
	}
	if info.IsDir() {
		return nil, syscall.EISDIR
	}
	if !info.Mode().IsRegular() {
		return nil, errInvalidPath
	}
	revision, err := fileRevision(info)
	if err != nil {
		return nil, err
	}
	if expectedRevision != nil && *expectedRevision != revision {
		return nil, errFileChanged
	}
	result := ReadResult{Metadata: metadata(info), Offset: offset}
	data := make([]byte, count)
	n, err := file.ReadAt(data, offset)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, err
	}
	data = data[:n]
	current, err := file.Stat()
	if err != nil {
		return nil, err
	}
	currentRevision, err := fileRevision(current)
	if err != nil {
		return nil, err
	}
	if currentRevision != revision || int64(n) != min(int64(count), max(int64(0), current.Size()-offset)) {
		return nil, errFileChanged
	}
	result.HasMore = offset < info.Size() && int64(n) < info.Size()-offset
	if encoding != nil {
		return ByteReadResult{Metadata: metadata(info), Offset: offset, Encoding: "base64", Data: data, Revision: revision, HasMore: result.HasMore, Executable: reportExecutable && info.Mode()&0100 != 0}, nil
	}
	if result.HasMore && !utf8.Valid(data) {
		for trim := 1; trim <= 3 && trim <= len(data); trim++ {
			prefix, suffix := data[:len(data)-trim], data[len(data)-trim:]
			if utf8.Valid(prefix) && !utf8.FullRune(suffix) {
				if len(prefix) == 0 {
					return nil, errUnsupportedEncoding
				}
				data = prefix
				break
			}
		}
	}
	result.IsBinary = !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0
	if !result.IsBinary {
		text := string(data)
		result.Text = &text
	}
	return result, nil
}

func errorCode(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "not_found"
	case errors.Is(err, os.ErrPermission):
		return "permission_denied"
	case errors.Is(err, syscall.ENOTDIR):
		return "not_directory"
	case errors.Is(err, syscall.EISDIR):
		return "is_directory"
	case errors.Is(err, errFileChanged):
		return "file_changed"
	case errors.Is(err, errTooLarge):
		return "too_large"
	case errors.Is(err, errInvalidPath), errors.Is(err, syscall.ELOOP), errors.Is(err, syscall.EXDEV):
		return "invalid_path"
	}
	if errors.Is(err, errUnsupportedEncoding) {
		return "unsupported_encoding"
	}
	for cause := err; cause != nil; cause = errors.Unwrap(cause) {
		if cause.Error() == "path escapes from parent" {
			return "invalid_path"
		}
	}
	return "internal_error"
}
