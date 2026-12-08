package github

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
	"ibudo-terminal-server/internal/trace"
)

var MutationMethods = []string{
	"github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
	"github.mutation.listUnfinished", "github.mutation.recover",
}

type Mutator interface {
	ValidateCheckoutBinding(context.Context, string, string) bool
	OpenGitHubMutationCheckout(context.Context, string, string) (*gitrepository.GitHubMutationCheckout, string)
}

type Service struct {
	storage    *storage.Store
	git        *git.Service
	trace      *trace.Trace
	invalidate func()
	runners    sync.Map
}

func NewService(store *storage.Store, g *git.Service, t *trace.Trace, invalidate func()) *Service {
	return &Service{storage: store, git: g, trace: t, invalidate: invalidate}
}

// Mutator is nil when Git or storage is missing.
func (s *Service) Mutator() Mutator {
	if s.git == nil || s.storage == nil {
		return nil
	}
	service, _ := s.git.Executor.(Mutator)
	return service
}

type Scope struct {
	Root        string `json:"root"`
	Repository  string `json:"repository"` // Owner Git binding token.
	OperationID string `json:"operationID,omitempty"`
}

type Input struct {
	Kind               string       `json:"kind"`
	ExpectedHost       string       `json:"expectedHost"`
	ExpectedRepository string       `json:"expectedRepository"`
	Number             int          `json:"number,omitempty"`
	Close              *CloseInput  `json:"close,omitempty"`
	Create             *CreateInput `json:"create,omitempty"`
	Merge              *MergeInput  `json:"merge,omitempty"`
}

type CloseInput struct {
	BaseRef        string `json:"baseRef"`
	Head           Ref    `json:"head"`
	HeadRepository string `json:"headRepository"`
}

type CreateInput struct {
	BaseRef        string         `json:"baseRef"`
	HeadRepository string         `json:"headRepository"`
	HeadRemote     string         `json:"headRemote,omitempty"`
	Head           Ref            `json:"head"`
	LocalRef       string         `json:"localRef"`
	SourceRef      string         `json:"sourceRef,omitempty"`
	Title          string         `json:"title"`
	Body           string         `json:"body,omitempty"`
	Draft          bool           `json:"draft,omitempty"`
	Metadata       CreateMetadata `json:"metadata,omitzero"`
	Publish        CreatePublish  `json:"publish"`
}

type CreatePublish struct {
	Plan               string  `json:"plan"`
	ExpectedRemoteHead *string `json:"expectedRemoteHead"`
}

func (p CreatePublish) valid() bool {
	if p.ExpectedRemoteHead == nil {
		return false
	}
	switch p.Plan {
	case "publish":
		return *p.ExpectedRemoteHead == ""
	case "none", "push":
		return githubJournalObjectID(*p.ExpectedRemoteHead)
	}
	return false
}

type CreateMetadata struct {
	Assignees []string `json:"assignees,omitempty"`
	Labels    []string `json:"labels,omitempty"`
	Reviewers []string `json:"reviewers,omitempty"`
}

type MergeInput struct {
	BaseRef          string `json:"baseRef"`
	Head             Ref    `json:"head"`
	HeadRepository   string `json:"headRepository"`
	Mode             string `json:"mode"`
	Method           string `json:"method"`
	SwitchTarget     Ref    `json:"switchTarget,omitzero"`
	SwitchRemote     string `json:"switchRemote,omitempty"`
	SwitchRemoteRef  string `json:"switchRemoteRef,omitempty"`
	DeleteLocalHead  Ref    `json:"deleteLocalHead,omitzero"`
	DeleteRemoteHead bool   `json:"deleteRemoteHead,omitempty"`
}

func (p Input) valid() bool {
	if _, _, ok := normalizeGitHubJournalRepository(p.ExpectedHost, p.ExpectedRepository); !ok {
		return false
	}
	if p.Number < 0 || p.Number > math.MaxInt32 {
		return false
	}
	switch p.Kind {
	case "close":
		if p.Number == 0 || p.Create != nil || p.Merge != nil || p.Close == nil {
			return false
		}
		_, _, ok := normalizeGitHubJournalRepository(p.ExpectedHost, p.Close.HeadRepository)
		return (p.Close.HeadRepository == "" || ok) && githubJournalBranch(p.Close.BaseRef) && p.Close.Head.valid()
	case "create":
		c := p.Create
		if p.Number != 0 || p.Close != nil || p.Merge != nil || c == nil || !githubJournalBranch(c.BaseRef) ||
			!githubJournalBranch(c.LocalRef) || !c.Head.valid() || !c.validSource() || !c.Publish.valid() ||
			c.HeadRemote != "" && !githubMutationRemoteName(c.HeadRemote) ||
			strings.TrimSpace(c.Title) == "" || len(c.Title) > 1024 || len(c.Body) > gitrepository.GitHubMutationInputLimit ||
			strings.ContainsRune(c.Title, 0) || strings.ContainsRune(c.Body, 0) {
			return false
		}
		if _, _, ok := normalizeGitHubJournalRepository(p.ExpectedHost, c.HeadRepository); !ok {
			return false
		}
		for _, values := range [][]string{c.Metadata.Assignees, c.Metadata.Labels, c.Metadata.Reviewers} {
			if len(values) > 100 {
				return false
			}
			for _, value := range values {
				if strings.TrimSpace(value) == "" || len(value) > 256 || strings.ContainsRune(value, 0) {
					return false
				}
			}
		}
		return true
	case "merge":
		m := p.Merge
		if p.Number == 0 || p.Close != nil || p.Create != nil || m == nil || !m.Head.valid() || !githubJournalBranch(m.BaseRef) ||
			(m.Method != "merge" && m.Method != "squash" && m.Method != "rebase") {
			return false
		}
		if _, _, ok := normalizeGitHubJournalRepository(p.ExpectedHost, m.HeadRepository); !ok {
			return false
		}
		c := m.cleanup()
		if m.Mode == "deferred" {
			return c == (Cleanup{})
		}
		return m.Mode == "immediate" && c.valid() &&
			(c.SwitchRemote == "" || githubMutationRemoteName(c.SwitchRemote)) &&
			(c.LocalHead == (Ref{}) || c.LocalHead.FullRef == m.Head.FullRef && strings.EqualFold(c.LocalHead.ObjectID, m.Head.ObjectID))
	default:
		return false
	}
}

func (c CreateInput) trackingRef(remote string) string {
	return "refs/remotes/" + remote + "/" + shortGitHubRef(c.Head.FullRef)
}

func (c CreateInput) validSource() bool {
	return c.SourceRef == "" || githubMutationRemoteName(c.HeadRemote) &&
		(c.SourceRef == c.LocalRef || c.SourceRef == c.trackingRef(c.HeadRemote))
}

func (m MergeInput) cleanup() Cleanup {
	return Cleanup{SwitchTarget: m.SwitchTarget, SwitchRemote: m.SwitchRemote,
		SwitchRemoteRef: m.SwitchRemoteRef, LocalHead: m.DeleteLocalHead, DeleteRemoteHead: m.DeleteRemoteHead}
}

func githubMutationRemoteName(name string) bool {
	return len(name) <= 256 && !strings.HasPrefix(name, "-") && githubJournalBranch("refs/heads/"+name)
}

type Status struct {
	OperationID      string                     `json:"operationID"`
	Kind             string                     `json:"kind"`
	Phase            string                     `json:"phase"`
	Revision         int64                      `json:"revision"`
	Running          bool                       `json:"running"`
	Published        bool                       `json:"published"`
	CleanupCompleted githubMutationCleanupSteps `json:"cleanupCompleted"`
	Result           *githubMutationResult      `json:"result,omitempty"`
}

func (s *Service) githubStatus(record githubMutationRecord) Status {
	phases := [...]string{"admitted", "publish_dispatch", "publish_confirmed", "dispatch",
		"confirmed", "metadata_dispatch", "cleanup_pending", "finished"}
	phase := "unknown"
	if record.Phase >= 0 && int(record.Phase) < len(phases) {
		phase = phases[record.Phase]
	}
	_, running := s.runners.Load(record.OperationID)
	return Status{record.OperationID, record.Kind, phase, record.Revision,
		running && record.Result == nil, record.Published, record.CleanupCompleted, record.Result}
}

func githubMutationError(err error) string {
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return "unknown_operation"
	case errors.Is(err, errGitHubMutationInvalid):
		return "invalid_request"
	case errors.Is(err, errGitHubMutationIDConflict):
		return "operation_exists"
	case errors.Is(err, errGitHubMutationRepoBusy):
		return "busy"
	default:
		return storage.ErrorCode(err)
	}
}

func (s *Service) Execute(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	service := s.Mutator()
	if service == nil {
		return nil, "unavailable"
	}
	if err := s.storage.StartupFailure(); err != nil {
		return nil, githubMutationError(err)
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var scope Scope
	var input Input
	if len(payload) > hostapi.PayloadLimit || !utf8.Valid(payload) {
		return nil, "invalid_request"
	}
	if method == "github.mutation.begin" {
		var request struct {
			Scope
			Input
		}
		if hostapi.Decode(payload, &request) != nil || !request.Input.valid() {
			return nil, "invalid_request"
		}
		scope, input = request.Scope, request.Input
	} else if hostapi.Decode(payload, &scope) != nil {
		return nil, "invalid_request"
	}
	if (method != "github.mutation.listUnfinished" && !githubJournalName(scope.OperationID, 128)) ||
		(method == "github.mutation.listUnfinished" && scope.OperationID != "") {
		return nil, "invalid_request"
	}
	switch method {
	case "github.mutation.begin":
		return s.beginGitHubMutation(ctx, service, scope, input)
	case "github.mutation.progress", "github.mutation.complete":
		if !service.ValidateCheckoutBinding(ctx, scope.Repository, scope.Root) {
			return nil, "invalid_repository"
		}
		// The runner commits its receipt before it exits. Sampling it before the
		// row read means a stopped runner can't hide a receipt it just wrote.
		_, running := s.runners.Load(scope.OperationID)
		record, err := Receipt(ctx, s.storage, scope.OperationID)
		if err != nil {
			return nil, githubMutationError(err)
		}
		if record.CheckoutRoot != scope.Root {
			return nil, "unknown_operation"
		}
		status := s.githubStatus(record)
		status.Running = running && record.Result == nil
		return status, ""
	case "github.mutation.listUnfinished", "github.mutation.recover":
		checkout, code := service.OpenGitHubMutationCheckout(ctx, scope.Repository, scope.Root)
		if code != "" {
			return nil, code
		}
		if method == "github.mutation.recover" {
			record, err := Receipt(ctx, s.storage, scope.OperationID)
			if err != nil {
				return nil, githubMutationError(err)
			}
			if record.Host != checkout.Base.Host || record.Repository != checkout.Base.NameWithOwner {
				return nil, "unknown_operation"
			}
			s.scheduleGitHubRecovery(record, checkout, scope.Root)
			return s.githubStatus(record), ""
		}
		records, err := Unfinished(ctx, s.storage, checkout.Base.Host, checkout.Base.NameWithOwner)
		if err != nil {
			return nil, githubMutationError(err)
		}
		statuses := make([]Status, 0, len(records))
		for _, record := range records {
			statuses = append(statuses, s.githubStatus(record))
		}
		return struct {
			Operations []Status `json:"operations"`
		}{statuses}, ""
	}
	return nil, "unsupported_method"
}

func (s *Service) beginGitHubMutation(ctx context.Context, service Mutator, scope Scope, input Input) (_ any, replyCode string) {
	var stepsMS map[string]int64
	if s.trace != nil && input.Kind == "merge" && hostapi.ValidUUID(scope.OperationID) {
		stepsMS = make(map[string]int64, 6)
		defer func() {
			status := "succeeded"
			if replyCode != "" {
				status = "failed"
			}
			s.trace.Append(trace.Record{Name: "github.merge.begin_timing", Operation: scope.OperationID,
				Method: "github.mutation.begin", Status: status, Code: replyCode,
				Metadata: map[string]any{"stepsMS": stepsMS}})
		}()
	}
	startStep := func(name string) func() {
		if stepsMS == nil {
			return func() {}
		}
		start := time.Now()
		return func() { stepsMS[name] += time.Since(start).Milliseconds() }
	}

	encoded, _ := json.Marshal(input)
	request := Request{OperationID: scope.OperationID, CheckoutRoot: scope.Root,
		Host: input.ExpectedHost, Repository: input.ExpectedRepository, Kind: input.Kind, RequestDigest: sha256.Sum256(encoded)}
	if !request.normalize() {
		return nil, "invalid_request"
	}
	fingerprint := request.fingerprint()
	receipt := func() (any, string, bool) {
		_, running := s.runners.Load(scope.OperationID) // Before the row read; see complete.
		done := startStep("receipt_read")
		record, err := Receipt(ctx, s.storage, scope.OperationID)
		done()
		switch {
		case errors.Is(err, sql.ErrNoRows):
			return nil, "", false
		case err != nil:
			return nil, githubMutationError(err), true
		case !bytes.Equal(record.fingerprint, fingerprint[:]):
			return nil, "operation_exists", true
		default:
			status := s.githubStatus(record)
			status.Running = running && record.Result == nil
			return status, "", true
		}
	}
	result, code, found := receipt()
	done := startStep("validate_checkout_binding")
	valid := service.ValidateCheckoutBinding(ctx, scope.Repository, scope.Root)
	done()
	if !valid {
		return nil, "invalid_repository"
	}
	if found {
		return result, code
	}
	done = startStep("acquire_workflow_lease")
	release, ok := s.git.AcquireWorkflowLease(scope.Root)
	done()
	if !ok {
		if result, code, found := receipt(); found {
			return result, code
		}
		return nil, "busy"
	}
	started := false
	defer func() {
		if !started {
			release()
		}
	}()
	done = startStep("open_mutation_checkout")
	checkout, code := service.OpenGitHubMutationCheckout(ctx, scope.Repository, scope.Root)
	done()
	if code != "" {
		return nil, code
	}
	if request.Host != checkout.Base.Host || request.Repository != checkout.Base.NameWithOwner {
		return nil, "stale_context"
	}
	done = startStep("prepare_mutation")
	intent, code := prepareGitHubMutation(ctx, checkout, input)
	done()
	if code != "" {
		return nil, code
	}
	request.Intent = intent
	// Claim the runner before committing the visible row so recovery cannot
	// take over an admitted operation before its owner starts it.
	if _, loaded := s.runners.LoadOrStore(scope.OperationID, struct{}{}); loaded {
		if result, code, found := receipt(); found {
			return result, code
		}
		return nil, "busy"
	}
	done = startStep("journal_begin")
	record, admitted, err := Begin(ctx, s.storage, request)
	done()
	if !admitted {
		s.runners.Delete(scope.OperationID)
		if err != nil {
			return nil, githubMutationError(err)
		}
		return s.githubStatus(record), ""
	}
	started = true
	if input.Kind == "merge" && hostapi.ValidUUID(record.OperationID) {
		s.trace.Append(trace.Record{Name: "github.merge.journal_admitted", Operation: record.OperationID,
			Method: "github.mutation.begin", Status: "succeeded"})
	}
	s.invalidate()
	// Build the admission status while this call still holds the runner slot.
	status := s.githubStatus(record)
	go s.runGitHubWorker(record.OperationID, func(workerCtx context.Context) {
		defer release()
		s.applyGitHubMutation(workerCtx, checkout, record, input)
	})
	return status, ""
}
