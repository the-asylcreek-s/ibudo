package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"sync"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

type sshUploadStatus struct {
	ID           string                 `json:"id"`
	State        string                 `json:"state"`
	Received     int64                  `json:"received"`
	ExpectedSize int64                  `json:"expectedSize"`
	Result       *sshclient.UploadReply `json:"result,omitempty"`
	Error        string                 `json:"error,omitempty"`
}
type sshUploadJob struct {
	recordOwnerEvent                 func(activity.Event)
	activity                         *activity.Event
	activityStarted                  time.Time
	activityFinal, activityCancelled bool
	copy                             bool
	mu                               sync.Mutex
	status                           sshUploadStatus
	sessionID                        string
	upload                           *sshclient.Upload
	started                          chan struct{} // closed once the upload process has started or failed
	cancel                           context.CancelFunc
	idle                             *time.Timer
	lastOffset                       int64
	lastData                         []byte
}

func (j *sshUploadJob) terminal() bool {
	return j.status.State == "completed" || j.status.State == "failed" || j.status.State == "cancelled" || j.status.State == "unconfirmed"
}
func (j *sshUploadJob) failLocked(err error) {
	if j.terminal() {
		return
	}
	var uploadError *sshclient.UploadError
	if errors.As(err, &uploadError) {
		j.status.Error = uploadError.Code
	} else {
		j.status.Error = "transfer_failed"
	}
	if j.status.State == "finalizing" && (uploadError == nil || uploadError.Unconfirmed) {
		j.status.State, j.status.Error = "unconfirmed", "unconfirmed"
	} else {
		j.status.State = "failed"
	}
	j.recordOwnerOutcomeLocked()
	j.lastData = nil
	if j.idle != nil {
		j.idle.Stop()
	}
	j.cancel()
	if j.upload != nil {
		j.upload.Close()
	}
}

func (h *hostServices) beginSSHUpload(payload json.RawMessage, copySources ...string) (any, string) {
	var request struct {
		ConnectionID    string `json:"connectionID"`
		Generation      string `json:"generation"`
		SessionID       string `json:"sessionID"`
		Destination     string `json:"destination"`
		Basename        string `json:"basename"`
		ExpectedSize    *int64 `json:"expectedSize"`
		CollisionPolicy string `json:"collisionPolicy"`
		Executable      bool   `json:"executable"`
		// Quiet leaves out the Activity events of one upload among a folder's many.
		Quiet bool `json:"quiet"`
	}
	if hostapi.Decode(payload, &request) != nil {
		return nil, "invalid_request"
	}
	id, err := hostapi.NewUUID()
	if err != nil {
		return nil, "unavailable"
	}
	header := sshclient.UploadHeader{OperationID: id, Destination: request.Destination, Basename: request.Basename, ExpectedSize: request.ExpectedSize, CollisionPolicy: request.CollisionPolicy, Executable: request.Executable}
	if !sshclient.ValidUploadHeader(header) {
		return nil, "invalid_request"
	}
	if h.owner == nil {
		return nil, "unavailable"
	}
	s := h.owner
	s.mu.Lock()
	defer s.mu.Unlock()
	c := s.sshConnections[request.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != request.Generation {
		return nil, "stale_generation"
	}
	if c.snapshot.State != sshConnected || c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready" || c.snapshot.Helper.SessionID != request.SessionID || c.helper == nil {
		return nil, "helper_unavailable"
	}
	if len(c.uploads) >= maxOpenTransfers {
		return nil, "busy"
	}
	helper := c.helper
	helper.mu.Lock()
	installation, closed, sessionCtx, start := helper.installation, helper.closed, helper.context, helper.startUpload
	helper.mu.Unlock()
	if closed || installation == nil {
		return nil, "helper_unavailable"
	}
	ctx, cancel := context.WithCancel(sessionCtx)
	j := &sshUploadJob{status: sshUploadStatus{ID: id, State: "starting", ExpectedSize: *request.ExpectedSize}, sessionID: request.SessionID, cancel: cancel, started: make(chan struct{})}
	j.idle = time.AfterFunc(30*time.Second, cancel)
	if c.uploads == nil {
		c.uploads = map[string]*sshUploadJob{}
	}
	c.uploads[id] = j
	if !request.Quiet {
		event := activity.OwnerEvent(activity.OwnerEventID("transfer", request.ConnectionID, request.Generation, id), id, "ssh", "ssh.transfer", "started", map[string]any{"operation": "transfer", "transport": "ssh"})
		event.Context = sshActivityContext(c)
		event.Context.CWD = activity.Text(request.Destination)
		event.Metadata["display_name"] = request.Basename
		event.Metadata["destination_name"] = request.Destination
		if len(copySources) == 1 {
			event.Metadata["operation"] = "copy"
			event.Metadata["source_name"] = copySources[0]
		}
		j.recordOwnerEvent, j.activity, j.activityStarted = h.recordOwnerEvent, &event, time.Now()
		h.recordOwnerEvent(event)
	}
	directory := c.directory
	accepted := j.status
	go func() {
		defer close(j.started)
		var process *sshHelperProcess
		var err error
		if start != nil {
			process, err = start(ctx)
		} else {
			process, err = startSSHHelper(ctx, c.profile, directory, installation.UploadCommand())
		}
		var upload *sshclient.Upload
		if err == nil {
			upload, err = sshclient.NewUpload(process, header)
		}
		j.mu.Lock()
		if err != nil || ctx.Err() != nil {
			if err == nil {
				err = ctx.Err()
			}
			j.failLocked(err)
			if process != nil {
				process.Close()
			}
		} else {
			j.upload = upload
			j.status.State = "receiving"
			j.idle.Reset(30 * time.Second)
		}
		j.mu.Unlock()
	}()
	go func() {
		<-ctx.Done()
		j.mu.Lock()
		if !j.terminal() {
			j.failLocked(ctx.Err())
		}
		j.mu.Unlock()
		time.AfterFunc(sshExchangeLifetime, func() {
			s.mu.Lock()
			if c.uploads[id] == j {
				delete(c.uploads, id)
			}
			s.mu.Unlock()
		})
	}()
	return accepted, ""
}

// sshUploadChunkSize matches host uploads: one request per MiB keeps forwarded uploads off the
// per-request round trip.
const sshUploadChunkSize = 1 << 20

func (h *hostServices) executeSSHUpload(method string, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string `json:"connectionID"`
		Generation   string `json:"generation"`
		SessionID    string `json:"sessionID"`
		ID           string `json:"id"`
		Offset       int64  `json:"offset,omitempty"`
		Data         []byte `json:"data,omitempty"`
		SHA256       string `json:"sha256,omitempty"`
	}
	if hostapi.Decode(payload, &request) != nil || len(request.Data) > sshUploadChunkSize {
		return nil, "invalid_request"
	}
	if h.owner == nil {
		return nil, "unavailable"
	}
	s := h.owner
	s.mu.Lock()
	c := s.sshConnections[request.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != request.Generation {
		s.mu.Unlock()
		return nil, "stale_generation"
	}
	j := c.uploads[request.ID]
	s.mu.Unlock()
	if j == nil || j.sessionID != request.SessionID {
		return nil, "missing_operation"
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	switch method {
	case "ssh.upload.status":
	case "ssh.upload.release":
		if !j.terminal() {
			return nil, "invalid_request"
		}
		s.mu.Lock()
		if c.uploads[request.ID] == j {
			delete(c.uploads, request.ID)
		}
		s.mu.Unlock()
	case "ssh.upload.cancel":
		if !j.terminal() {
			// The app asked for it. An idle upload or a lost connection only ends the context.
			j.activityCancelled = true
			j.failLocked(context.Canceled)
		}
	case "ssh.upload.append":
		if j.copy {
			return nil, "invalid_request"
		}
		if j.status.State != "receiving" || len(request.Data) == 0 || request.Offset < 0 {
			return nil, "invalid_request"
		}
		if request.Offset == j.lastOffset && bytes.Equal(request.Data, j.lastData) {
			return j.status, ""
		}
		if request.Offset != j.status.Received || int64(len(request.Data)) > j.status.ExpectedSize-j.status.Received {
			return nil, "invalid_request"
		}
		j.idle.Reset(30 * time.Second)
		if err := j.upload.Append(request.Data); err != nil {
			j.failLocked(err)
		} else {
			j.lastOffset = request.Offset
			j.lastData = append(j.lastData[:0], request.Data...)
			j.status.Received += int64(len(request.Data))
			j.idle.Reset(30 * time.Second)
		}
	case "ssh.upload.commit":
		if j.copy {
			return nil, "invalid_request"
		}
		if j.status.State == "finalizing" || j.terminal() {
			return j.status, ""
		}
		if j.status.State != "receiving" || j.status.Received != j.status.ExpectedSize || len(request.SHA256) != 64 {
			return nil, "invalid_request"
		}
		j.status.State = "finalizing"
		j.lastData = nil
		j.idle.Reset(30 * time.Second)
		go func() {
			result, err := j.upload.Commit(request.SHA256)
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
		}()
	default:
		return nil, "unsupported_method"
	}
	return j.status, ""
}
