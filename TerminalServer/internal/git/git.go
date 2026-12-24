package git

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"ibudo-remote/gitrepository"
	"os"
	"strings"
	"sync"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/files"
)

const gitPageBytes = 512 * 1024
const gitAggregateBytes = 256 * 1024 * 1024
const gitReceiptTTL = 5 * time.Minute
const gitInlineWait = time.Second
const gitInlineBytes = gitPageBytes
const gitMaxPendingChunks = 16
const gitLeaseIdle = 45 * time.Second

type Request struct {
	Owner       string                `json:"owner"`
	ID          string                `json:"id"`
	OperationID string                `json:"operationID"`
	Repository  string                `json:"repository"`
	Root        string                `json:"root"`
	Lease       string                `json:"lease"`
	Request     gitrepository.Request `json:"request"`
	Offset      int                   `json:"offset"`
	Data        []byte                `json:"data"`
	Stream      string                `json:"stream"`
	Page        int                   `json:"page"`
	After       []uint64              `json:"after"`
	// Scope is git.watch's "all" (the default) or "metadata", which leaves the
	// working tree out.
	Scope string `json:"scope"`
	// Noise names what git.watch's helper leaves out of an SSH repository; a local watch ignores it.
	Noise []string `json:"noise"`
	// Inline asks git.command.start to wait briefly and return a finished, small,
	// lease-free result in the same reply. Older servers ignore it.
	Inline bool `json:"inline"`
}
type Executor interface {
	ValidateBinding(string, string) bool
	Execute(context.Context, gitrepository.Request, *os.File, func(gitrepository.Event) error) gitrepository.Result
	Close()
}

type Service struct {
	RecordOwnerEvent func(activity.Event)
	ActivityScope    string
	ActivityContext  activity.Context
	LeaseIdle        time.Duration
	ReceiptTTL       time.Duration
	InlineWait       time.Duration // zero uses gitInlineWait
	mu               sync.Mutex
	Executor         Executor
	leases           map[string]*hostGitLease
	jobs             map[string]*hostGitJob
	inputs           map[string]*hostGitInput

	// Test seams for git.watch; zero values use files.WaitEvents and watchPollBound.
	waitEvents func(context.Context, string, uint64) (files.WatchResult, string)
	pollBound  time.Duration

	// RemoteWatch, when set, says the repositories live behind a helper: git.watch asks it for the
	// changes under a root (paths relative to it) instead of watching this machine's disk, and finds
	// the git directories through git alone.
	RemoteWatch func(ctx context.Context, root string, after uint64, noise []string) (RemoteChanges, string)
	// RemoteLayoutTTL overrides how long remote git directories are remembered; zero uses the default.
	RemoteLayoutTTL time.Duration
	layouts         remoteLayouts
}
type hostGitInput struct {
	owner, repository, root string
	data                    []byte
	pending                 map[int][]byte
	touched                 time.Time
}

// size counts buffered chunks that are not contiguous yet.
func (i *hostGitInput) size() int {
	total := len(i.data)
	for _, chunk := range i.pending {
		total += len(chunk)
	}
	return total
}

type hostGitLease struct {
	timer                     *time.Timer
	owner, token, operationID string
	touched                   time.Time
	revoked                   bool
	ownerWorkflow             bool
	active                    int
}

func New() *Service {
	return &Service{LeaseIdle: gitLeaseIdle, Executor: gitrepository.New(), leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
}

// NewRemote serves git over a remote executor.
func NewRemote(e Executor) *Service {
	return &Service{LeaseIdle: gitLeaseIdle, Executor: e, leases: map[string]*hostGitLease{}, jobs: map[string]*hostGitJob{}, inputs: map[string]*hostGitInput{}}
}

// Counts reports retained jobs, leases and job bytes. For tests.
func (g *Service) Counts() (jobs, leases, bytes int) {
	g.mu.Lock()
	defer g.mu.Unlock()
	return len(g.jobs), len(g.leases), g.bytesLocked()
}

func OpaqueToken() string {
	var value [32]byte
	if _, err := rand.Read(value[:]); err != nil {
		return ""
	}
	return hex.EncodeToString(value[:])
}
func (g *Service) receiptLifetime() time.Duration {
	if g.ReceiptTTL > 0 {
		return g.ReceiptTTL
	}
	return gitReceiptTTL
}
func (g *Service) cleanLocked() {
	now := time.Now()
	for key, input := range g.inputs {
		if now.Sub(input.touched) > time.Minute {
			delete(g.inputs, key)
		}
	}
	for key, job := range g.jobs {
		if job.state == "completed" && now.Sub(job.completed) > g.receiptLifetime() {
			delete(g.jobs, key)
		}
	}
	for root, lease := range g.leases {
		if !lease.ownerWorkflow && lease.active == 0 && now.Sub(lease.touched) > g.LeaseIdle {
			g.revokeLocked(root, lease)
		}
	}
}
func (g *Service) revokeLocked(root string, lease *hostGitLease) {
	lease.revoked = true
	if lease.timer != nil {
		lease.timer.Stop()
	}
	// Accepted commands finish, and keep the repository exclusive until they return.
	// Only git.command.cancel stops one: a release can come from a viewer that lost its connection.
	if lease.active == 0 && g.leases[root] == lease {
		delete(g.leases, root)
	}
}
func (g *Service) bytesLocked() int {
	total := 0
	for _, input := range g.inputs {
		total += input.size()
	}
	for _, job := range g.jobs {
		total += job.reserved
		// Account for both the decoded request and its replay fingerprint, plus
		// receipt/timer overhead even after acknowledgement releases the output.
		total += 2*len(job.fingerprint) + 1024
	}
	return total
}
func (g *Service) Execute(ctx context.Context, method string, payload json.RawMessage, forwardedHost bool) (any, string) {
	var request Request
	if json.Unmarshal(payload, &request) != nil {
		return nil, "invalid_request"
	}
	if forwardedHost && method == "git.command.start" &&
		(strings.HasPrefix(request.Request.Method, "github.") || request.Request.GitHubContext != "") {
		return nil, "local_owner_required"
	}
	if method == "git.watch" {
		return g.watch(ctx, request)
	}
	if request.Owner == "" || len(request.Owner) > 128 {
		return nil, "invalid_request"
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	g.cleanLocked()
	switch method {
	case "git.lease.acquire", "git.lease.renew", "git.lease.release":
		return g.leaseLocked(method, request)
	case "git.command.input":
		return g.inputLocked(request)
	case "git.command.start":
		reply, code := g.startLocked(request)
		if code != "" || !request.Inline {
			return reply, code
		}
		return g.inlineLocked(ctx, request, reply)
	case "git.command.status", "git.command.cancel", "git.command.page", "git.command.ack":
		job := g.jobs[request.ID]
		if job == nil || job.owner != request.Owner || job.request.Repository != request.Repository || job.request.Root != request.Root {
			return nil, "unknown_operation"
		}
		if method == "git.command.ack" {
			if job.state != "completed" {
				return nil, "invalid_request"
			}
			job.stdout = nil
			job.stderr = nil
			job.data = nil
			job.reserved = 0
			job.acknowledged = true
			return struct{}{}, ""
		}
		if method == "git.command.cancel" {
			job.cancel()
		}
		if method == "git.command.page" {
			if job.acknowledged {
				return nil, "unknown_operation"
			}
			if job.state != "completed" || request.Page < 0 {
				return nil, "invalid_request"
			}
			var data []byte
			switch request.Stream {
			case "stdout":
				data = job.stdout
			case "stderr":
				data = job.stderr
			case "data":
				data = job.data
			default:
				return nil, "invalid_request"
			}
			if request.Page > len(data)/gitPageBytes || request.Page*gitPageBytes >= len(data) {
				return nil, "invalid_request"
			}
			start := request.Page * gitPageBytes
			return struct {
				Data []byte `json:"data"`
			}{data[start:min(start+gitPageBytes, len(data))]}, ""
		}
		if method == "git.command.status" && job.state != "completed" {
			done := job.done
			g.mu.Unlock()
			timer := time.NewTimer(time.Second)
			select {
			case <-done:
			case <-ctx.Done():
			case <-timer.C:
			}
			timer.Stop()
			g.mu.Lock()
		}
		return job.snapshot(), ""
	}
	return nil, "unsupported_method"
}
func (g *Service) leaseLocked(method string, r Request) (any, string) {
	if !g.Executor.ValidateBinding(r.Repository, r.Root) {
		return nil, "invalid_repository"
	}
	lease := g.leases[r.Root]
	if lease != nil && lease.ownerWorkflow {
		return nil, "busy"
	}
	if method == "git.lease.acquire" {
		if r.OperationID == "" || len(r.OperationID) > 128 {
			return nil, "invalid_request"
		}
		// A retry after a lost reply gets the same lease instead of waiting out its idle expiry.
		if lease != nil && (lease.revoked || lease.owner != r.Owner || lease.operationID != r.OperationID) {
			return nil, "busy"
		}
		if lease == nil {
			token := OpaqueToken()
			if token == "" {
				return nil, "unavailable"
			}
			lease = &hostGitLease{owner: r.Owner, token: token, operationID: r.OperationID, touched: time.Now()}
			g.leases[r.Root] = lease
		}
		g.touchLeaseLocked(r.Root, lease)
	} else {
		if lease == nil || lease.owner != r.Owner || lease.token != r.Lease || lease.revoked {
			return nil, "lease_lost"
		}
		if method == "git.lease.release" {
			g.revokeLocked(r.Root, lease)
			return struct{}{}, ""
		}
		g.touchLeaseLocked(r.Root, lease)
	}
	return struct {
		Lease string `json:"lease"`
	}{lease.token}, ""
}
func (g *Service) inputLocked(r Request) (any, string) {
	if r.ID == "" || len(r.ID) > 128 || len(r.Data) == 0 || len(r.Data) > gitrepository.ChunkBytes || !g.Executor.ValidateBinding(r.Repository, r.Root) {
		return nil, "invalid_request"
	}
	if g.jobs[r.ID] != nil {
		return nil, "operation_exists"
	}
	input := g.inputs[r.ID]
	if input == nil {
		if r.Offset != 0 || len(g.inputs) >= 16 {
			return nil, "busy"
		}
		input = &hostGitInput{owner: r.Owner, repository: r.Repository, root: r.Root}
		g.inputs[r.ID] = input
		id := r.ID
		time.AfterFunc(time.Minute, func() { g.expireInput(id) })
	}
	// Clients pipeline chunks after the first, so later offsets may arrive early.
	// They wait in pending until the bytes before them have been appended.
	if input.owner != r.Owner || input.repository != r.Repository || input.root != r.Root || r.Offset < len(input.data) || input.pending[r.Offset] != nil {
		return nil, "invalid_request"
	}
	if input.size()+len(r.Data) > gitrepository.MaximumInputBytes || g.bytesLocked()+len(r.Data) > gitAggregateBytes {
		return nil, "too_large"
	}
	if r.Offset > len(input.data) {
		if len(input.pending) >= gitMaxPendingChunks {
			return nil, "busy"
		}
		if input.pending == nil {
			input.pending = map[int][]byte{}
		}
		input.pending[r.Offset] = r.Data
	} else {
		input.data = append(input.data, r.Data...)
		for next, ok := input.pending[len(input.data)]; ok; next, ok = input.pending[len(input.data)] {
			delete(input.pending, len(input.data))
			input.data = append(input.data, next...)
		}
	}
	input.touched = time.Now()
	return struct {
		Bytes int `json:"bytes"`
	}{Bytes: len(input.data)}, ""
}

func (g *Service) expireInput(id string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	input := g.inputs[id]
	if input == nil {
		return
	}
	// Chunks renew the existing idle lifetime. Capture only the ID so a
	// consumed input's bytes are not retained by an outstanding timer.
	if remaining := time.Until(input.touched.Add(time.Minute)); remaining > 0 {
		time.AfterFunc(remaining, func() { g.expireInput(id) })
		return
	}
	delete(g.inputs, id)
}

// Fail closed for new command shapes. Only known read commands bypass a workflow lease.
func gitRequiresLease(r gitrepository.Request) bool {
	if r.GitHubContext != "" {
		return true
	}
	switch r.Method {
	case "git.discover", "git.read", "git.stat", "git.markerStat", "git.conflictRead", "github.begin", "github.end", "github.inspect", "github.avatar":
		return false
	case "github.http":
		return r.Semantics != "read" && r.HTTPMethod != "GET" && r.HTTPMethod != "HEAD"
	case "git.run":
		args := r.Arguments
		if len(args) > 0 && args[0] == "--literal-pathspecs" {
			args = args[1:]
		}
		if len(args) == 0 {
			return true
		}
		switch args[0] {
		case "ls-files", "check-attr", "rev-parse", "status", "for-each-ref", "rev-list", "log", "diff", "cat-file", "show-ref", "check-ref-format", "merge-base", "ls-remote":
			return false
		case "remote":
			return !(len(args) == 1 || (len(args) == 2 && args[1] == "-v") || (len(args) > 1 && args[1] == "get-url"))
		case "hash-object":
			emptyTree := len(args) == 4 && args[1] == "-t" && args[2] == "tree" && args[3] == "/dev/null"
			fingerprint := len(args) >= 4 && args[1] == "--no-filters" && args[2] == "--"
			return !emptyTree && !fingerprint
		case "stash":
			return len(args) < 2 || (args[1] != "list" && args[1] != "show")
		case "symbolic-ref":
			if len(args) < 2 || strings.HasPrefix(args[len(args)-1], "-") {
				return true
			}
			for _, arg := range args[1 : len(args)-1] {
				if arg != "--quiet" && arg != "-q" && arg != "--short" {
					return true
				}
			}
			return false
		case "config":
			return false // The underlying validator only permits remote gh-resolved reads.
		}
	}
	return true
}

func (g *Service) touchLeaseLocked(root string, lease *hostGitLease) {
	lease.touched = time.Now()
	if lease.timer != nil {
		lease.timer.Reset(g.LeaseIdle)
		return
	}
	lease.timer = time.AfterFunc(g.LeaseIdle, func() {
		g.mu.Lock()
		defer g.mu.Unlock()
		if g.leases[root] != lease || lease.revoked {
			return
		}
		// The viewer may be gone; a running command finishes or hits its own timeout.
		if lease.active > 0 {
			lease.touched = time.Now()
		}
		remaining := g.LeaseIdle - time.Since(lease.touched)
		if remaining > 0 {
			lease.timer.Reset(remaining)
			return
		}
		g.revokeLocked(root, lease)
	})
}

// Held until the owner worker exits, including when the viewer disconnects.
func (g *Service) AcquireWorkflowLease(root string) (func(), bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.cleanLocked()
	if g.leases[root] != nil {
		return nil, false
	}
	lease := &hostGitLease{ownerWorkflow: true}
	g.leases[root] = lease
	return func() {
		g.mu.Lock()
		defer g.mu.Unlock()
		g.revokeLocked(root, lease)
	}, true
}
