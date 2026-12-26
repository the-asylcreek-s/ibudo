package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"path"
	"strings"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/hostapi"
)

const (
	sshCopyReadSize = 64 << 10
	// The app copies up to 4 files at once, so 4 reads each leaves half of the transport's 32
	// request slots to everything else.
	sshCopyReadWindow = 4
	// A slower read means the link is full; reading ahead would queue chunks past their timeout.
	sshCopyQuickRead = 2 * time.Second
)

var errSSHCopySourceChanged = &sshclient.UploadError{Code: "source_changed"}
var errSSHCopySameFile = &sshclient.UploadError{Code: "same_file"}

type sshCopyChunk struct {
	read sshCopyRead
	took time.Duration
	err  error
}
type sshTransferSession struct {
	ConnectionID string `json:"connectionID"`
	Generation   string `json:"generation"`
	SessionID    string `json:"sessionID"`
}
type sshCopyRead struct {
	Kind       string `json:"kind"`
	Size       int64  `json:"size"`
	Offset     int64  `json:"offset"`
	Encoding   string `json:"encoding"`
	Data       []byte `json:"data"`
	Revision   string `json:"revision"`
	HasMore    bool   `json:"hasMore"`
	Executable bool   `json:"executable"`
}

func (h *hostServices) transferSession(ref sshTransferSession) (*sshConnection, *sshHelperSession, sshFileRequester, string) {
	if h.owner == nil {
		return nil, nil, nil, "unavailable"
	}
	s := h.owner
	s.mu.Lock()
	defer s.mu.Unlock()
	c := s.sshConnections[ref.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != ref.Generation {
		return nil, nil, nil, "stale_generation"
	}
	if c.snapshot.State != sshConnected || c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready" || c.snapshot.Helper.SessionID != ref.SessionID || c.helper == nil {
		return nil, nil, nil, "helper_unavailable"
	}
	helper := c.helper
	helper.mu.Lock()
	defer helper.mu.Unlock()
	if helper.closed || helper.filesystem == nil {
		return nil, nil, nil, "helper_unavailable"
	}
	return c, helper, helper.filesystem, ""
}
func readSSHCopyFile(ctx context.Context, client sshFileRequester, file, revision string, offset int64, count int) (sshCopyRead, error) {
	var result sshCopyRead
	request := map[string]any{"method": "fs.read", "root": "/", "path": file, "offset": offset, "max_bytes": count, "encoding": "base64", "executable": true}
	if revision != "" {
		request["expected_revision"] = revision
	}
	payload, _ := json.Marshal(request)
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	frame, err := client.Request(ctx, sshclient.FilesystemChannel, payload)
	if err != nil {
		return result, err
	}
	if frame.MessageKind == "error" {
		var failure struct {
			Code string `json:"code"`
		}
		if hostapi.Decode(frame.Payload, &failure) == nil {
			switch failure.Code {
			case "file_changed":
				return result, errSSHCopySourceChanged
			case "not_found", "permission_denied", "not_directory", "is_directory", "invalid_path":
				return result, &sshclient.UploadError{Code: failure.Code}
			}
		}
		return result, errors.New("filesystem read failed")
	}
	if frame.MessageKind != "response" || hostapi.Decode(frame.Payload, &result) != nil || result.Kind != "file" || result.Encoding != "base64" || result.Offset != offset || result.Size < 0 || len(result.Data) > count || result.Revision == "" {
		return result, errors.New("invalid filesystem read reply")
	}
	if revision != "" && result.Revision != revision {
		return result, errSSHCopySourceChanged
	}
	return result, nil
}

func validateSSHCopySource(ctx context.Context, reader sshFileRequester, path, revision string, size int64) (sshCopyRead, error) {
	read, err := readSSHCopyFile(ctx, reader, path, revision, 0, 1)
	if err != nil {
		return read, err
	}
	if read.Size != size {
		return read, errSSHCopySourceChanged
	}
	return read, nil
}

func (h *hostServices) beginSSHCopy(ctx context.Context, payload json.RawMessage) (any, string) {
	var request struct {
		Source          sshTransferSession `json:"source"`
		Destination     sshTransferSession `json:"destination"`
		Path            string             `json:"path"`
		Revision        string             `json:"revision"`
		Size            int64              `json:"size"`
		Directory       string             `json:"directory"`
		CollisionPolicy string             `json:"collisionPolicy"`
		Quiet           bool               `json:"quiet"`
	}
	if hostapi.Decode(payload, &request) != nil || request.Revision == "" || request.Size < 0 || !strings.HasPrefix(request.Path, "/") {
		return nil, "invalid_request"
	}
	source, sourceHelper, reader, code := h.transferSession(request.Source)
	if code != "" {
		return nil, code
	}
	destination, destinationHelper, target, code := h.transferSession(request.Destination)
	if code != "" {
		return nil, code
	}
	basename := path.Base(request.Path)
	executable := false
	validate := func(ctx context.Context) error {
		read, err := validateSSHCopySource(ctx, reader, request.Path, request.Revision, request.Size)
		if err != nil {
			return err
		}
		executable = read.Executable
		if request.CollisionPolicy != "replace" {
			return nil
		}
		targetPath := path.Join(request.Directory, basename)
		if source == destination && path.Clean(request.Path) == targetPath {
			return errSSHCopySameFile
		}
		other, err := readSSHCopyFile(ctx, target, targetPath, "", 0, 1)
		if err != nil {
			if errors.Is(err, errSSHCopySourceChanged) {
				return errors.New("copy destination changed during read")
			}
			var failure *sshclient.UploadError
			if errors.As(err, &failure) {
				switch failure.Code {
				case "not_found", "is_directory", "invalid_path", "permission_denied":
					return nil
				}
			}
			return err
		}
		if other.Revision == request.Revision {
			return errSSHCopySameFile
		}
		return nil
	}
	if err := validate(ctx); err != nil {
		var failure *sshclient.UploadError
		if errors.As(err, &failure) {
			return nil, failure.Code
		}
		return nil, "transfer_failed"
	}
	begin, _ := json.Marshal(map[string]any{"connectionID": request.Destination.ConnectionID, "generation": request.Destination.Generation, "sessionID": request.Destination.SessionID, "destination": request.Directory, "basename": basename, "expectedSize": request.Size, "collisionPolicy": request.CollisionPolicy, "executable": executable, "quiet": request.Quiet})
	value, code := h.beginSSHUpload(begin, source.profile.DisplayName+":"+request.Path)
	if code != "" {
		return nil, code
	}
	status := value.(sshUploadStatus)
	s := h.owner
	s.mu.Lock()
	j := destination.uploads[status.ID]
	s.mu.Unlock()
	j.mu.Lock()
	j.copy = true
	j.mu.Unlock()
	copyCtx, cancel := context.WithCancel(destinationHelper.context)
	stop := context.AfterFunc(sourceHelper.context, func() {
		cancel()
		j.cancel()
	})
	go func() {
		defer cancel()
		defer stop()
		j.runCopy(copyCtx, reader, request.Path, request.Revision, request.Size, validate)
	}()
	return status, ""
}

func (j *sshUploadJob) runCopy(copyCtx context.Context, reader sshFileRequester, sourcePath, revision string, size int64, validate func(context.Context) error) {
	fail := func(err error) { j.mu.Lock(); j.failLocked(err); j.mu.Unlock() }
	select {
	case <-j.started:
	case <-copyCtx.Done():
		fail(copyCtx.Err())
		return
	}
	j.mu.Lock()
	state := j.status.State
	j.mu.Unlock()
	if state != "receiving" {
		return
	}
	digest := sha256.New()
	readCtx, stopReads := context.WithCancel(copyCtx)
	defer stopReads()
	// Reads run ahead of the append that consumes them, in offset order.
	var window []chan sshCopyChunk
	var offset, requested int64
	ahead := 1
	for offset < size {
		for len(window) < ahead && requested < size {
			next := make(chan sshCopyChunk, 1)
			count := min(sshCopyReadSize, size-requested)
			go func(offset int64) {
				started := time.Now()
				read, err := readSSHCopyFile(readCtx, reader, sourcePath, revision, offset, int(count))
				next <- sshCopyChunk{read, time.Since(started), err}
			}(requested)
			window = append(window, next)
			requested += count
		}
		chunk := <-window[0]
		window = window[1:]
		read, err := chunk.read, chunk.err
		ahead = 1
		if chunk.took < sshCopyQuickRead {
			ahead = sshCopyReadWindow
		}
		if err != nil {
			fail(err)
			return
		}
		if read.Size != size {
			fail(errSSHCopySourceChanged)
			return
		}
		// The reads behind this one already assume its full length.
		if int64(len(read.Data)) != min(sshCopyReadSize, size-offset) {
			fail(errors.New("short filesystem read before end of file"))
			return
		}
		j.mu.Lock()
		if j.terminal() {
			j.mu.Unlock()
			return
		}
		j.idle.Reset(30 * time.Second)
		err = j.upload.Append(read.Data)
		if err == nil {
			offset += int64(len(read.Data))
			j.status.Received = offset
			j.idle.Reset(30 * time.Second)
		}
		j.mu.Unlock()
		if err != nil {
			fail(err)
			return
		}
		digest.Write(read.Data)
	}
	if err := validate(copyCtx); err != nil {
		fail(err)
		return
	}
	j.mu.Lock()
	if j.terminal() {
		j.mu.Unlock()
		return
	}
	j.status.State = "finalizing"
	j.idle.Reset(30 * time.Second)
	j.mu.Unlock()
	result, err := j.upload.Commit(hex.EncodeToString(digest.Sum(nil)))
	j.mu.Lock()
	defer j.mu.Unlock()
	if err != nil {
		j.failLocked(err)
		return
	}
	j.status.State, j.status.Result = "completed", &result
	j.recordOwnerOutcomeLocked()
	j.idle.Stop()
	j.cancel()
	j.upload.Close()
}

func (h *hostServices) sshUploadHome(ctx context.Context, payload json.RawMessage) (any, string) {
	var ref sshTransferSession
	if hostapi.Decode(payload, &ref) != nil {
		return nil, "invalid_request"
	}
	c, helper, _, code := h.transferSession(ref)
	if code != "" {
		return nil, code
	}
	helper.mu.Lock()
	installation := helper.installation
	helper.mu.Unlock()
	if installation == nil {
		return nil, "helper_unavailable"
	}
	s := h.owner
	s.mu.Lock()
	directory := c.directory
	s.mu.Unlock()
	data, err := runSSHHelper(ctx, c.profile, directory, installation.UploadHomeCommand(), nil)
	var result struct {
		Home string `json:"home"`
	}
	if err != nil || len(data) > 8192 || hostapi.Decode(data, &result) != nil || !strings.HasPrefix(result.Home, "/") || len(result.Home) > 4096 || strings.ContainsRune(result.Home, 0) {
		return nil, "helper_unavailable"
	}
	return result, ""
}
