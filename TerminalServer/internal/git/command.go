package git

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"ibudo-remote/gitrepository"
	"os"
	"time"

	"ibudo-terminal-server/internal/activity"
)

type hostGitJob struct {
	id                   string
	activity             *activity.Event
	started              time.Time
	done                 chan struct{}
	acknowledged         bool
	sizes                [3]int
	owner                string
	request              gitrepository.Request
	fingerprint          []byte
	lease                *hostGitLease
	state                string
	didStart             bool
	dispatched           bool
	result               *gitrepository.Result
	stdout, stderr, data []byte
	reserved             int
	cancel               context.CancelFunc
	completed            time.Time
}
type Status struct {
	Dispatched  bool                  `json:"dispatched"`
	State       string                `json:"state"`
	DidStart    bool                  `json:"didStart"`
	Result      *gitrepository.Result `json:"result,omitempty"`
	StdoutBytes int                   `json:"stdoutBytes"`
	StderrBytes int                   `json:"stderrBytes"`
	DataBytes   int                   `json:"dataBytes"`
}

func (job *hostGitJob) snapshot() Status {
	return Status{job.dispatched, job.state, job.didStart, job.result, job.sizes[0], job.sizes[1], job.sizes[2]}
}

// InlineStatus is a completed Status that also carries its output, so one
// git.command.start round trip replaces start, status, page and ack.
type InlineStatus struct {
	Status
	Inline bool   `json:"inline"`
	Stdout []byte `json:"stdout"`
	Stderr []byte `json:"stderr"`
	Data   []byte `json:"data"`
}

// inlineLocked waits briefly for a started job. A finished lease-free read whose
// output fits the inline budget is returned whole and released. Anything else
// keeps the status/page/ack protocol, so a lost reply can still be recovered
// for mutations and large outputs.
func (g *Service) inlineLocked(ctx context.Context, r Request, reply any) (any, string) {
	job := g.jobs[r.ID]
	if job == nil || job.owner != r.Owner {
		return reply, ""
	}
	if job.state != "completed" {
		wait := g.InlineWait
		if wait <= 0 {
			wait = gitInlineWait
		}
		done := job.done
		g.mu.Unlock()
		timer := time.NewTimer(wait)
		select {
		case <-done:
		case <-ctx.Done():
		case <-timer.C:
		}
		timer.Stop()
		g.mu.Lock()
		if g.jobs[r.ID] != job {
			return reply, ""
		}
	}
	if job.state != "completed" || job.acknowledged || job.lease != nil || gitRequiresLease(job.request) || len(job.stdout)+len(job.stderr)+len(job.data) > gitInlineBytes {
		return job.snapshot(), ""
	}
	inline := InlineStatus{
		Status: job.snapshot(),
		Inline: true,
		Stdout: nonNilBytes(job.stdout),
		Stderr: nonNilBytes(job.stderr),
		Data:   nonNilBytes(job.data),
	}
	job.stdout, job.stderr, job.data = nil, nil, nil
	job.reserved = 0
	job.acknowledged = true
	return inline, ""
}

// nonNilBytes keeps empty inline streams as JSON "" rather than null.
func nonNilBytes(b []byte) []byte {
	if b == nil {
		return []byte{}
	}
	return b
}

func (g *Service) startLocked(r Request) (any, string) {
	request := r.Request
	if r.ID == "" || len(r.ID) > 128 || request.InputBytes < 0 || request.InputBytes > gitrepository.MaximumInputBytes || request.StdoutLimit > 64*1024*1024 || request.StderrLimit > 64*1024*1024 || request.ResponseLimit > 64*1024*1024 || request.ResponseLimit < 0 {
		return nil, "invalid_request"
	}
	if request.Method != "git.discover" && !g.Executor.ValidateBinding(request.Repository, request.Root) {
		return nil, "invalid_repository"
	}
	fingerprint, _ := json.Marshal(struct {
		Request gitrepository.Request
		Lease   string
	}{request, r.Lease})
	if existing := g.jobs[r.ID]; existing != nil {
		if existing.owner != r.Owner || !bytes.Equal(existing.fingerprint, fingerprint) {
			return nil, "operation_exists"
		}
		return existing.snapshot(), ""
	}
	var lease *hostGitLease
	if r.Lease != "" || gitRequiresLease(request) {
		lease = g.leases[request.Root]
		if lease == nil || lease.revoked || lease.owner != r.Owner || lease.token != r.Lease {
			return nil, "lease_lost"
		}
	}
	input := g.inputs[r.ID]
	if request.InputBytes > 0 {
		if input == nil || input.owner != r.Owner || input.repository != request.Repository || input.root != request.Root || int64(len(input.data)) != request.InputBytes {
			return nil, "incomplete_input"
		}
	} else if input != nil {
		return nil, "incomplete_input"
	}
	dataLimit := gitrepository.ChunkBytes
	if request.Method == "git.conflictRead" || request.Method == "git.replace" || request.Method == "git.conflictStage" {
		dataLimit = 64 * 1024 * 1024
	}
	reserve := int(request.StdoutLimit+request.StderrLimit) + int(request.ResponseLimit) + dataLimit
	unacknowledged := 0
	for _, existing := range g.jobs {
		if !existing.acknowledged {
			unacknowledged++
		}
	}
	// Consumed receipts remain for replay protection, not as outstanding work.
	if unacknowledged >= 128 || g.bytesLocked()+reserve+2*len(fingerprint)+1024 > gitAggregateBytes {
		return nil, "busy"
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Hour)
	job := &hostGitJob{id: r.ID, done: make(chan struct{}), owner: r.Owner, request: request, fingerprint: fingerprint, lease: lease, state: "queued", reserved: reserve + int(request.InputBytes), cancel: cancel}
	g.jobs[r.ID] = job
	if g.RecordOwnerEvent != nil && gitOwnerMutation(request) {
		operationID := r.OperationID
		if operationID == "" {
			operationID = r.ID
		}
		event := activity.OwnerEvent(activity.OwnerEventID("git", g.ActivityScope, r.Owner, r.ID), operationID, "git", "git.operation", "started", map[string]any{"operation": activity.GitOperation(request), "transport": "local"})
		if g.ActivityScope != "" {
			event.Metadata["transport"] = "ssh"
		}
		event.Context = g.ActivityContext
		event.Context.RepoPath = activity.Text(request.Root)
		event.Context.ScopeType = activity.Text("repo")
		event.Context.ScopeID = activity.Text(request.Root)
		event.Context.CWD = activity.Text(request.CWD)
		job.activity, job.started = &event, time.Now()
		g.RecordOwnerEvent(event)
	}
	delete(g.inputs, r.ID)
	if lease != nil {
		lease.active++
		g.touchLeaseLocked(request.Root, lease)
	}
	go g.run(ctx, job, input, dataLimit)
	return job.snapshot(), ""
}
func (g *Service) run(ctx context.Context, job *hostGitJob, input *hostGitInput, dataLimit int) {
	defer job.cancel()
	var file *os.File
	var result gitrepository.Result
	if input != nil {
		var err error
		file, err = os.CreateTemp("", "ibudo-git-input-*")
		if err == nil {
			err = os.Remove(file.Name())
		}
		if err == nil {
			_, err = file.Write(input.data)
		}
		if err == nil {
			_, err = file.Seek(0, 0)
		}
		if err != nil {
			if file != nil {
				file.Close()
			}
			g.complete(job, gitrepository.Result{ExitCode: 1, Code: "input_failed"}, dataLimit)
			return
		}
		defer file.Close()
	}
	if ctx.Err() != nil {
		result = gitrepository.Result{ExitCode: 1, Cancelled: true}
	} else {
		result = g.Executor.Execute(ctx, job.request, file, func(event gitrepository.Event) error {
			g.mu.Lock()
			defer g.mu.Unlock()
			switch event.Kind {
			case "dispatched":
				job.dispatched = true
			case "started":
				job.didStart = true
				job.state = "running"
			case "stdout", "body":
				limit := int(job.request.StdoutLimit)
				if job.request.ResponseLimit > 0 {
					limit = int(job.request.ResponseLimit)
				}
				if len(job.stdout)+len(event.Data) > limit {
					return errors.New("too_large")
				}
				job.stdout = append(job.stdout, event.Data...)
			case "stderr":
				if len(job.stderr)+len(event.Data) > int(job.request.StderrLimit) {
					return errors.New("too_large")
				}
				job.stderr = append(job.stderr, event.Data...)
			}
			return nil
		})
	}
	g.complete(job, result, dataLimit)
}
func (g *Service) complete(job *hostGitJob, result gitrepository.Result, dataLimit int) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if len(result.Data) > dataLimit {
		result = gitrepository.Result{ExitCode: 1, Code: "too_large", DidStart: result.DidStart}
	}
	job.data = result.Data
	result.Data = nil
	job.result = &result
	job.didStart = job.didStart || result.DidStart
	job.state = "completed"
	close(job.done)
	job.completed = time.Now()
	// A disconnected owner may never send another request to trigger lazy cleanup.
	// Preserve recoverable receipts for the same TTL, then release their output.
	id, done := job.id, job.done
	time.AfterFunc(g.receiptLifetime(), func() {
		g.mu.Lock()
		defer g.mu.Unlock()
		if current := g.jobs[id]; current != nil && current.done == done {
			delete(g.jobs, id)
		}
	})
	if job.activity != nil && g.RecordOwnerEvent != nil {
		event := *job.activity
		event.Status = "succeeded"
		if result.ExitCode != 0 || result.Code != "" || result.Cancelled || result.TimedOut || result.Failure != "" {
			event.Status, event.Severity = "failed", "warning"
			event.DiagnosticCode = "git_failed"
		}
		if result.Cancelled {
			event.DiagnosticCode = "cancelled"
		}
		if result.TimedOut {
			event.DiagnosticCode = "timed_out"
		}
		if result.StatusCode >= 400 && result.Failure == "" {
			event.Status, event.Severity, event.DiagnosticCode = "failed", "warning", "http_status"
		}
		// Dispatch can precede a lost final reply even after a started frame.
		// Neither receipt loss nor helper loss proves the mutation failed.
		uncertain := result.Outcome == "uncertain" || job.dispatched && (result.Code == "interrupted" || (!job.didStart && (result.Cancelled || result.TimedOut)))
		if uncertain {
			event.Status, event.Severity, event.DiagnosticCode = "blocked", "warning", "unconfirmed"
		}
		duration := time.Since(job.started).Milliseconds()
		event.DurationMS = &duration
		event.Metadata = map[string]any{"operation": job.activity.Metadata["operation"], "transport": job.activity.Metadata["transport"], "exit_code": result.ExitCode, "did_start": job.didStart, "dispatched": job.dispatched, "cancelled": result.Cancelled, "timed_out": result.TimedOut, "uncertain": uncertain}
		event.Metadata["git_method"] = job.request.Method
		event.Metadata["git_code"] = result.Code
		event.Metadata["github_failure"] = result.Failure
		event.Metadata["github_outcome"] = result.Outcome
		event.Metadata["http_status"] = result.StatusCode
		if uncertain {
			event.Metadata["outcome"] = "unconfirmed"
		}
		g.RecordOwnerEvent(event)
	}
	job.sizes = [3]int{len(job.stdout), len(job.stderr), len(job.data)}
	job.reserved = len(job.stdout) + len(job.stderr) + len(job.data)
	if job.lease != nil {
		job.lease.active--
		if job.lease.revoked && job.lease.active == 0 && g.leases[job.request.Root] == job.lease {
			delete(g.leases, job.request.Root)
		}
	}
}

func gitOwnerMutation(request gitrepository.Request) bool {
	// A remote GitHub context also accompanies reads; lease ownership alone does
	// not turn discovery, inspection or status traffic into a mutation.
	request.GitHubContext = ""
	return gitRequiresLease(request)
}
