package remotegit

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const noFollowNonblock = syscall.O_NOFOLLOW | syscall.O_NONBLOCK

type conflictError string

func (e conflictError) Error() string { return "conflict_" + string(e) }

type conflictCapture struct {
	Data              []byte `json:"data"`
	FileIdentity      []byte `json:"fileIdentity"`
	IndexState        []byte `json:"indexState"`
	OperationIdentity []byte `json:"operationIdentity"`
	MarkerWidth       int    `json:"markerWidth"`
}
type conflictWriteRequest struct {
	Expected conflictCapture `json:"expected"`
	Data     *[]byte         `json:"data,omitempty"`
}

func sameConflict(a, b conflictCapture) bool {
	return a.MarkerWidth == b.MarkerWidth && bytes.Equal(a.Data, b.Data) && bytes.Equal(a.FileIdentity, b.FileIdentity) && bytes.Equal(a.IndexState, b.IndexState) && bytes.Equal(a.OperationIdentity, b.OperationIdentity)
}
func conflictFailure(err error) Result {
	code := "conflict_unavailable"
	var typed conflictError
	if errors.As(err, &typed) {
		code = typed.Error()
	}
	return Result{ExitCode: 1, Code: code}
}
func (s *Service) conflictCommand(ctx context.Context, root string, args ...string) ([]byte, error) {
	var out []byte
	result := s.run(ctx, root, Request{Arguments: args, TimeoutMS: 15000, StdoutLimit: 8 * 1024 * 1024}, nil, func(e Event) error {
		if e.Kind == "stdout" {
			out = append(out, e.Data...)
		}
		return nil
	})
	if result.ExitCode != 0 || result.StdoutTruncated || result.Cancelled || result.TimedOut {
		return nil, conflictError("unavailable")
	}
	return out, nil
}
func (s *Service) captureConflict(ctx context.Context, root, path string) (conflictCapture, string, error) {
	var capture conflictCapture
	file, err := openConflictFile(root, path)
	if err != nil {
		return capture, "", err
	}
	defer file.close()
	status, err := s.conflictCommand(ctx, root, "status", "--porcelain=v1", "-z", "--", ":(literal)"+path)
	if err != nil {
		return capture, "", err
	}
	if !bytes.HasPrefix(status, []byte("UU ")) && !bytes.HasPrefix(status, []byte("AA ")) {
		return capture, "", conflictError("unsupported")
	}
	index, err := s.conflictCommand(ctx, root, "ls-files", "--stage", "-z", "--", ":(literal)"+path)
	if err != nil {
		return capture, "", err
	}
	entries := bytes.Split(bytes.TrimSuffix(index, []byte{0}), []byte{0})
	stages := map[string]bool{}
	for _, entry := range entries {
		header, _, ok := strings.Cut(string(entry), "\t")
		fields := strings.Fields(header)
		if !ok || len(fields) != 3 || (fields[0] != "100644" && fields[0] != "100755") {
			return capture, "", conflictError("unsupported")
		}
		stages[fields[2]] = true
	}
	if len(entries) < 2 || len(entries) > 3 || !stages["2"] || !stages["3"] || stages["0"] {
		return capture, "", conflictError("unsupported")
	}
	attr, err := s.conflictCommand(ctx, root, "check-attr", "-z", "conflict-marker-size", "--", path)
	if err != nil {
		return capture, "", err
	}
	fields := bytes.Split(attr, []byte{0})
	if len(fields) != 4 {
		return capture, "", conflictError("unavailable")
	}
	width := 7
	switch string(fields[2]) {
	case "unspecified", "unset", "set":
	default:
		width, err = strconv.Atoi(string(fields[2]))
		if err != nil || width < 1 || width > 1024 {
			return capture, "", conflictError("unsupported")
		}
	}
	if !validConflictMarkers(file.data, width, false) {
		return capture, "", conflictError("unsupported")
	}
	var operation []byte
	gitDir := ""
	for _, arg := range []string{"--absolute-git-dir", "--git-common-dir"} {
		output, err := s.conflictCommand(ctx, root, "rev-parse", arg)
		if err != nil {
			return capture, "", err
		}
		dir := strings.TrimSuffix(string(output), "\n")
		if !filepath.IsAbs(dir) {
			dir = filepath.Join(root, dir)
		}
		if gitDir == "" {
			gitDir = dir
		}
		owned, identity, err := conflictDirectory(dir)
		if err != nil {
			return capture, "", err
		}
		operation = append(operation, []byte(dir+":"+identity+"\x00")...)
		for _, marker := range []string{"HEAD", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "ORIG_HEAD", "rebase-merge/head-name", "rebase-merge/onto", "rebase-merge/orig-head", "rebase-merge/done", "rebase-merge/git-rebase-todo", "rebase-apply/head-name", "rebase-apply/onto", "rebase-apply/orig-head", "rebase-apply/next", "sequencer/todo", "sequencer/head"} {
			data, err := readConflictMarker(dir, marker)
			if err != nil {
				owned.Close()
				return capture, "", err
			}
			encoded, _ := json.Marshal(struct {
				Name string
				Data []byte
			}{marker, data})
			operation = append(operation, encoded...)
		}
		owned.Close()
	}
	head, err := s.conflictCommand(ctx, root, "rev-parse", "--verify", "HEAD")
	if err != nil {
		return capture, "", err
	}
	operation = append(operation, head...)
	if len(operation) > 4*1024*1024 {
		return capture, "", conflictError("unsupported")
	}
	if err = file.validate(); err != nil {
		return capture, "", err
	}
	capture = conflictCapture{file.data, file.identity, index, operation, width}
	return capture, gitDir, nil
}
func readConflictMarker(dir, path string) ([]byte, error) {
	// Missing marker directories are normal. Existing paths must have no symlinks.
	full := filepath.Join(dir, path)
	if _, err := os.Lstat(full); os.IsNotExist(err) {
		return nil, nil
	}
	parent, _, err := conflictDirectory(filepath.Dir(full))
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	before, err := parent.Lstat(filepath.Base(path))
	if err != nil || !before.Mode().IsRegular() {
		return nil, conflictError("unsupported")
	}
	f, err := parent.OpenFile(filepath.Base(path), os.O_RDONLY|noFollowNonblock, 0)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !os.SameFile(before, info) || !info.Mode().IsRegular() || info.Size() > 1048576 {
		return nil, conflictError("unsupported")
	}
	data, err := io.ReadAll(io.LimitReader(f, 1048577))
	if len(data) > 1048576 {
		return nil, conflictError("unsupported")
	}
	return data, err
}
func (s *Service) conflict(ctx context.Context, root string, r Request, input *os.File, emit func(Event) error) (result Result) {
	started := false
	defer func() { result.DidStart = started }()
	start := func() error {
		if started {
			return nil
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		started = true
		return emit(Event{Kind: "started"})
	}
	if r.TimeoutMS < 1 || r.TimeoutMS > 3600000 || r.InputBytes < 0 || r.InputBytes > ConflictInputLimit {
		return conflictFailure(conflictError("unsupported"))
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(r.TimeoutMS)*time.Millisecond)
	defer cancel()
	var write conflictWriteRequest
	if r.Method != "git.conflictRead" {
		if input == nil {
			return conflictFailure(conflictError("unsupported"))
		}
		raw, err := io.ReadAll(io.LimitReader(input, ConflictInputLimit+1))
		if err != nil || int64(len(raw)) != r.InputBytes || Decode(raw, &write) != nil {
			return conflictFailure(conflictError("unsupported"))
		}
	} else if r.InputBytes != 0 {
		return conflictFailure(conflictError("unsupported"))
	}
	capture, gitDir, err := s.captureConflict(ctx, root, r.Path)
	if err != nil {
		return conflictFailure(err)
	}
	mutated := false
	if r.Method != "git.conflictRead" {
		if !sameConflict(capture, write.Expected) {
			return conflictFailure(conflictError("stale"))
		}
		if r.Method == "git.conflictStage" {
			if !validConflictMarkers(capture.Data, capture.MarkerWidth, true) {
				return conflictFailure(conflictError("unsupported"))
			}
			if err := ctx.Err(); err != nil {
				return conflictFailure(err)
			}
			if err := start(); err != nil {
				return conflictFailure(err)
			}
			result := s.run(ctx, root, Request{Arguments: []string{"add", "--", ":(literal)" + r.Path}, TimeoutMS: 15000}, nil, func(event Event) error {
				if event.Kind == "started" {
					return nil
				}
				return emit(event)
			})
			if result.ExitCode != 0 || result.TimedOut || result.Cancelled {
				if result.DidStart {
					result.Code = "conflict_uncertain"
				} else {
					result.Code = "conflict_unavailable"
				}
			}
			return result
		}
		if write.Data == nil || !validConflictMarkers(*write.Data, capture.MarkerWidth, false) {
			return conflictFailure(conflictError("unsupported"))
		}
		f, err := openConflictFile(root, r.Path)
		if err != nil {
			return conflictFailure(err)
		}
		defer f.close()
		if !bytes.Equal(f.identity, capture.FileIdentity) || !bytes.Equal(f.data, capture.Data) {
			return conflictFailure(conflictError("stale"))
		}
		if err := start(); err != nil {
			return conflictFailure(err)
		}
		err = f.replace(*write.Data, gitDir, r.Path, func() error {
			fresh, _, err := s.captureConflict(ctx, root, r.Path)
			if err != nil {
				return err
			}
			if !sameConflict(fresh, capture) {
				return conflictError("stale")
			}
			return ctx.Err()
		})
		if err != nil {
			return conflictFailure(err)
		}
		mutated = true
		if s.conflictAfterReplace != nil {
			s.conflictAfterReplace()
		}
		capture, _, err = s.captureConflict(ctx, root, r.Path)
		if err != nil || len(f.installedIdentity) == 0 || !bytes.Equal(capture.FileIdentity, f.installedIdentity) || !bytes.Equal(capture.Data, *write.Data) || !bytes.Equal(capture.IndexState, write.Expected.IndexState) || !bytes.Equal(capture.OperationIdentity, write.Expected.OperationIdentity) || capture.MarkerWidth != write.Expected.MarkerWidth {
			return conflictFailure(conflictError("uncertain"))
		}
	}
	data, err := json.Marshal(capture)
	if err != nil {
		return conflictFailure(err)
	}
	if uint64(len(data)) > r.StdoutLimit {
		if mutated {
			return conflictFailure(conflictError("uncertain"))
		}
		return Result{ExitCode: 1, Code: "conflict_unavailable", StdoutTruncated: true}
	}
	if err := start(); err != nil {
		return conflictFailure(err)
	}
	output := boundedOutput{limit: r.StdoutLimit, kind: "stdout", emit: emit}
	if _, err = output.Write(data); err != nil {
		if mutated {
			return conflictFailure(conflictError("uncertain"))
		}
		return conflictFailure(err)
	}
	return Result{DidStart: mutated}
}

// Accept only complete two-way or diff3 blocks, and refuse every marker when staging.
func validConflictMarkers(data []byte, width int, staging bool) bool {
	state := 0
	shortCandidates := map[int]bool{}
	for _, line := range bytes.Split(data, []byte{'\n'}) {
		line = bytes.TrimSuffix(line, []byte{'\r'})
		if len(line) == 0 {
			continue
		}
		c := line[0]
		if !bytes.ContainsRune([]byte("<|=>"), rune(c)) {
			continue
		}
		n := 0
		for n < len(line) && line[n] == c {
			n++
		}
		validSuffix := n == len(line) || (c != '=' && line[n] == ' ')
		if n < min(width, 7) {
			if validSuffix {
				switch c {
				case '<':
					shortCandidates[n] = false
				case '=':
					if _, ok := shortCandidates[n]; ok {
						shortCandidates[n] = true
					}
				case '>':
					if shortCandidates[n] {
						return false
					}
					delete(shortCandidates, n)
				}
			}
			continue
		}
		if staging || n != width || !validSuffix {
			return false
		}
		switch c {
		case '<':
			if state != 0 {
				return false
			}
			state = 1
		case '|':
			if state != 1 {
				return false
			}
			state = 2
		case '=':
			if (state != 1 && state != 2) || len(line) != width {
				return false
			}
			state = 3
		case '>':
			if state != 3 {
				return false
			}
			state = 0
		}
	}
	return state == 0
}
