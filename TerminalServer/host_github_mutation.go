package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"strings"
	"time"
	"unicode/utf8"

	"ibudo-remote/gitrepository"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
	"ibudo-terminal-server/internal/trace"
)

var hostGitHubMutationMethods = []string{
	"github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
	"github.mutation.listUnfinished", "github.mutation.recover",
}

type hostGitHubMutator interface {
	ValidateCheckoutBinding(context.Context, string, string) bool
	OpenGitHubMutationCheckout(context.Context, string, string) (*gitrepository.GitHubMutationCheckout, string)
}

func (h *hostServices) githubMutator() hostGitHubMutator {
	if h.git == nil || h.storage == nil {
		return nil
	}
	service, _ := h.git.service.(hostGitHubMutator)
	return service
}

type githubMutationScope struct {
	Root        string `json:"root"`
	Repository  string `json:"repository"` // Owner Git binding token.
	OperationID string `json:"operationID,omitempty"`
}

type githubMutationInput struct {
	Kind               string             `json:"kind"`
	ExpectedHost       string             `json:"expectedHost"`
	ExpectedRepository string             `json:"expectedRepository"`
	Number             int                `json:"number,omitempty"`
	Close              *githubCloseInput  `json:"close,omitempty"`
	Create             *githubCreateInput `json:"create,omitempty"`
	Merge              *githubMergeInput  `json:"merge,omitempty"`
}

type githubCloseInput struct {
	BaseRef        string            `json:"baseRef"`
	Head           githubMutationRef `json:"head"`
	HeadRepository string            `json:"headRepository"`
}

type githubCreateInput struct {
	BaseRef        string               `json:"baseRef"`
	HeadRepository string               `json:"headRepository"`
	HeadRemote     string               `json:"headRemote,omitempty"`
	Head           githubMutationRef    `json:"head"`
	LocalRef       string               `json:"localRef"`
	SourceRef      string               `json:"sourceRef,omitempty"`
	Title          string               `json:"title"`
	Body           string               `json:"body,omitempty"`
	Draft          bool                 `json:"draft,omitempty"`
	Metadata       githubCreateMetadata `json:"metadata,omitzero"`
	Publish        githubCreatePublish  `json:"publish"`
}

type githubCreatePublish struct {
	Plan               string  `json:"plan"`
	ExpectedRemoteHead *string `json:"expectedRemoteHead"`
}

func (p githubCreatePublish) valid() bool {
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

type githubCreateMetadata struct {
	Assignees []string `json:"assignees,omitempty"`
	Labels    []string `json:"labels,omitempty"`
	Reviewers []string `json:"reviewers,omitempty"`
}

type githubMergeInput struct {
	BaseRef          string            `json:"baseRef"`
	Head             githubMutationRef `json:"head"`
	HeadRepository   string            `json:"headRepository"`
	Mode             string            `json:"mode"`
	Method           string            `json:"method"`
	SwitchTarget     githubMutationRef `json:"switchTarget,omitzero"`
	SwitchRemote     string            `json:"switchRemote,omitempty"`
	SwitchRemoteRef  string            `json:"switchRemoteRef,omitempty"`
	DeleteLocalHead  githubMutationRef `json:"deleteLocalHead,omitzero"`
	DeleteRemoteHead bool              `json:"deleteRemoteHead,omitempty"`
}

func (p githubMutationInput) valid() bool {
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
			return c == (githubMutationCleanup{})
		}
		return m.Mode == "immediate" && c.valid() &&
			(c.SwitchRemote == "" || githubMutationRemoteName(c.SwitchRemote)) &&
			(c.LocalHead == (githubMutationRef{}) || c.LocalHead.FullRef == m.Head.FullRef && strings.EqualFold(c.LocalHead.ObjectID, m.Head.ObjectID))
	default:
		return false
	}
}

func (c githubCreateInput) trackingRef(remote string) string {
	return "refs/remotes/" + remote + "/" + shortGitHubRef(c.Head.FullRef)
}

func (c githubCreateInput) validSource() bool {
	return c.SourceRef == "" || githubMutationRemoteName(c.HeadRemote) &&
		(c.SourceRef == c.LocalRef || c.SourceRef == c.trackingRef(c.HeadRemote))
}

func (m githubMergeInput) cleanup() githubMutationCleanup {
	return githubMutationCleanup{SwitchTarget: m.SwitchTarget, SwitchRemote: m.SwitchRemote,
		SwitchRemoteRef: m.SwitchRemoteRef, LocalHead: m.DeleteLocalHead, DeleteRemoteHead: m.DeleteRemoteHead}
}

func githubMutationRemoteName(name string) bool {
	return len(name) <= 256 && !strings.HasPrefix(name, "-") && githubJournalBranch("refs/heads/"+name)
}

type githubMutationStatus struct {
	OperationID      string                     `json:"operationID"`
	Kind             string                     `json:"kind"`
	Phase            string                     `json:"phase"`
	Revision         int64                      `json:"revision"`
	Running          bool                       `json:"running"`
	Published        bool                       `json:"published"`
	CleanupCompleted githubMutationCleanupSteps `json:"cleanupCompleted"`
	Result           *githubMutationResult      `json:"result,omitempty"`
}

func (h *hostServices) githubStatus(record githubMutationRecord) githubMutationStatus {
	phases := [...]string{"admitted", "publish_dispatch", "publish_confirmed", "dispatch",
		"confirmed", "metadata_dispatch", "cleanup_pending", "finished"}
	phase := "unknown"
	if record.Phase >= 0 && int(record.Phase) < len(phases) {
		phase = phases[record.Phase]
	}
	_, running := h.githubRunners.Load(record.OperationID)
	return githubMutationStatus{record.OperationID, record.Kind, phase, record.Revision,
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

func (h *hostServices) executeGitHubMutation(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	service := h.githubMutator()
	if service == nil {
		return nil, "unavailable"
	}
	if err := h.storage.StartupFailure(); err != nil {
		return nil, githubMutationError(err)
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var scope githubMutationScope
	var input githubMutationInput
	if len(payload) > hostapi.PayloadLimit || !utf8.Valid(payload) {
		return nil, "invalid_request"
	}
	if method == "github.mutation.begin" {
		var request struct {
			githubMutationScope
			githubMutationInput
		}
		if hostapi.Decode(payload, &request) != nil || !request.githubMutationInput.valid() {
			return nil, "invalid_request"
		}
		scope, input = request.githubMutationScope, request.githubMutationInput
	} else if hostapi.Decode(payload, &scope) != nil {
		return nil, "invalid_request"
	}
	if (method != "github.mutation.listUnfinished" && !githubJournalName(scope.OperationID, 128)) ||
		(method == "github.mutation.listUnfinished" && scope.OperationID != "") {
		return nil, "invalid_request"
	}
	switch method {
	case "github.mutation.begin":
		return h.beginGitHubMutation(ctx, service, scope, input)
	case "github.mutation.progress", "github.mutation.complete":
		if !service.ValidateCheckoutBinding(ctx, scope.Repository, scope.Root) {
			return nil, "invalid_repository"
		}
		// The runner commits its receipt before it exits. Sampling it before the
		// row read means a stopped runner can't hide a receipt it just wrote.
		_, running := h.githubRunners.Load(scope.OperationID)
		record, err := gitHubMutationReceipt(ctx, h.storage, scope.OperationID)
		if err != nil {
			return nil, githubMutationError(err)
		}
		if record.CheckoutRoot != scope.Root {
			return nil, "unknown_operation"
		}
		status := h.githubStatus(record)
		status.Running = running && record.Result == nil
		return status, ""
	case "github.mutation.listUnfinished", "github.mutation.recover":
		checkout, code := service.OpenGitHubMutationCheckout(ctx, scope.Repository, scope.Root)
		if code != "" {
			return nil, code
		}
		if method == "github.mutation.recover" {
			record, err := gitHubMutationReceipt(ctx, h.storage, scope.OperationID)
			if err != nil {
				return nil, githubMutationError(err)
			}
			if record.Host != checkout.Base.Host || record.Repository != checkout.Base.NameWithOwner {
				return nil, "unknown_operation"
			}
			h.scheduleGitHubRecovery(record, checkout, scope.Root)
			return h.githubStatus(record), ""
		}
		records, err := unfinishedGitHubMutations(ctx, h.storage, checkout.Base.Host, checkout.Base.NameWithOwner)
		if err != nil {
			return nil, githubMutationError(err)
		}
		statuses := make([]githubMutationStatus, 0, len(records))
		for _, record := range records {
			statuses = append(statuses, h.githubStatus(record))
		}
		return struct {
			Operations []githubMutationStatus `json:"operations"`
		}{statuses}, ""
	}
	return nil, "unsupported_method"
}

func (h *hostServices) beginGitHubMutation(ctx context.Context, service hostGitHubMutator, scope githubMutationScope, input githubMutationInput) (_ any, replyCode string) {
	var stepsMS map[string]int64
	if h.trace != nil && input.Kind == "merge" && hostapi.ValidUUID(scope.OperationID) {
		stepsMS = make(map[string]int64, 6)
		defer func() {
			status := "succeeded"
			if replyCode != "" {
				status = "failed"
			}
			h.trace.Append(trace.Record{Name: "github.merge.begin_timing", Operation: scope.OperationID,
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
	request := githubMutationRequest{OperationID: scope.OperationID, CheckoutRoot: scope.Root,
		Host: input.ExpectedHost, Repository: input.ExpectedRepository, Kind: input.Kind, RequestDigest: sha256.Sum256(encoded)}
	if !request.normalize() {
		return nil, "invalid_request"
	}
	fingerprint := request.fingerprint()
	receipt := func() (any, string, bool) {
		_, running := h.githubRunners.Load(scope.OperationID) // Before the row read; see complete.
		done := startStep("receipt_read")
		record, err := gitHubMutationReceipt(ctx, h.storage, scope.OperationID)
		done()
		switch {
		case errors.Is(err, sql.ErrNoRows):
			return nil, "", false
		case err != nil:
			return nil, githubMutationError(err), true
		case !bytes.Equal(record.fingerprint, fingerprint[:]):
			return nil, "operation_exists", true
		default:
			status := h.githubStatus(record)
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
	release, ok := h.git.acquireGitHubWorkflowLease(scope.Root)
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
	if _, loaded := h.githubRunners.LoadOrStore(scope.OperationID, struct{}{}); loaded {
		if result, code, found := receipt(); found {
			return result, code
		}
		return nil, "busy"
	}
	done = startStep("journal_begin")
	record, admitted, err := beginGitHubMutation(ctx, h.storage, request)
	done()
	if !admitted {
		h.githubRunners.Delete(scope.OperationID)
		if err != nil {
			return nil, githubMutationError(err)
		}
		return h.githubStatus(record), ""
	}
	started = true
	if input.Kind == "merge" && hostapi.ValidUUID(record.OperationID) {
		h.trace.Append(trace.Record{Name: "github.merge.journal_admitted", Operation: record.OperationID,
			Method: "github.mutation.begin", Status: "succeeded"})
	}
	h.invalidate(hostapi.DomainGitHub)
	// Build the admission status while this call still holds the runner slot.
	status := h.githubStatus(record)
	go h.runGitHubWorker(record.OperationID, func(workerCtx context.Context) {
		defer release()
		h.applyGitHubMutation(workerCtx, checkout, record, input)
	})
	return status, ""
}

// Held until the owner worker exits, including when the viewer disconnects.
func (g *hostGit) acquireGitHubWorkflowLease(root string) (func(), bool) {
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
