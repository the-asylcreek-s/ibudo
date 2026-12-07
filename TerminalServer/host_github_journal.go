package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"ibudo-terminal-server/internal/storage"
)

var (
	errGitHubMutationInvalid          = errors.New("invalid GitHub mutation")
	errGitHubMutationIDConflict       = errors.New("GitHub mutation operation ID already used with different input")
	errGitHubMutationRepoBusy         = errors.New("GitHub repository already has an unfinished mutation")
	errGitHubMutationProgressConflict = errors.New("GitHub mutation progress no longer matches")
)

type githubMutationPhase int

// The journal persists phase numbers and compares them in order.
const (
	githubMutationAdmitted githubMutationPhase = iota
	githubMutationPublishDispatch
	githubMutationPublishConfirmed
	githubMutationDispatch
	githubMutationConfirmed
	githubMutationMetadataDispatch
	githubMutationCleanupPending
	githubMutationFinished
)

type githubMutationCleanupSteps int

const (
	githubMutationSwitchedBranch githubMutationCleanupSteps = 1 << iota
	githubMutationDeletedLocal
	githubMutationDeletedRemote
	githubMutationAllCleanup = githubMutationSwitchedBranch | githubMutationDeletedLocal | githubMutationDeletedRemote
)

type githubMutationRequest struct {
	OperationID  string               `json:"operationID"`
	CheckoutRoot string               `json:"checkoutRoot"` // The canonical root from the verified owner binding.
	Host         string               `json:"host"`
	Repository   string               `json:"repository"`
	Kind         string               `json:"kind"`
	Intent       githubMutationIntent `json:"-"` // Recovery data is marshaled separately.
	// Digest of the caller's complete typed request, including the client-sent
	// PR number and expected head SHA when present. Exclude credentials.
	RequestDigest [sha256.Size]byte `json:"requestDigest"`
}

type githubMutationIntent struct {
	Version                   int                   `json:"version"`
	PullRequestNumber         int                   `json:"pullRequestNumber,omitempty"`
	BaseRef                   string                `json:"baseRef,omitempty"`
	HeadRepository            string                `json:"headRepository,omitempty"`
	Head                      githubMutationRef     `json:"head,omitzero"`
	MergeMode                 string                `json:"mergeMode,omitempty"`
	MergeMethod               string                `json:"mergeMethod,omitempty"`
	MetadataRequested         bool                  `json:"metadataRequested,omitempty"`
	PreviousPullRequestNumber int                   `json:"previousPullRequestNumber,omitempty"`
	CreatedPullRequestNumber  int                   `json:"createdPullRequestNumber,omitempty"`
	DispatchStep              string                `json:"dispatchStep,omitempty"`
	Cleanup                   githubMutationCleanup `json:"cleanup,omitzero"`
}

type githubMutationRef struct {
	FullRef  string `json:"fullRef"`
	ObjectID string `json:"objectID"`
}

type githubMutationCleanup struct {
	SwitchTarget           githubMutationRef `json:"switchTarget,omitzero"`
	SwitchRemote           string            `json:"switchRemote,omitempty"`
	SwitchRemoteRepository string            `json:"switchRemoteRepository,omitempty"`
	SwitchRemoteRef        string            `json:"switchRemoteRef,omitempty"`
	SwitchOriginalHead     githubMutationRef `json:"switchOriginalHead,omitzero"`
	SwitchRemoteObjectID   string            `json:"switchRemoteObjectID,omitempty"`
	LocalHead              githubMutationRef `json:"localHead,omitzero"`
	RemoteHeadRepositoryID string            `json:"remoteHeadRepositoryID,omitempty"`
	RemoteHeadDefaultRef   string            `json:"remoteHeadDefaultRef,omitempty"`
	DeleteRemoteHead       bool              `json:"deleteRemoteHead,omitempty"` // Uses the intent's verified head.
}

type githubMutationRecord struct {
	OperationID      string
	CheckoutRoot     string
	Host             string
	Repository       string
	Kind             string
	Intent           *githubMutationIntent
	Phase            githubMutationPhase
	Revision         int64
	Published        bool
	CleanupCompleted githubMutationCleanupSteps
	Result           *githubMutationResult
	CreatedAt        string
	UpdatedAt        string
	FinishedAt       string
	fingerprint      []byte
}

type githubMutationResult struct {
	Outcome            string                       `json:"outcome"`
	Failure            string                       `json:"failure,omitempty"`
	Message            string                       `json:"message,omitempty"`
	PullRequestNumber  int                          `json:"pullRequestNumber,omitempty"`
	MetadataIncomplete bool                         `json:"metadataIncomplete,omitempty"`
	CleanupIncomplete  bool                         `json:"cleanupIncomplete,omitempty"`
	CleanupIssues      []githubMutationCleanupIssue `json:"cleanupIssues,omitempty"`
}

var githubJournalHostLabel = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)
var githubJournalRepoPart = regexp.MustCompile(`^[a-z0-9_-]([a-z0-9._-]{0,98}[a-z0-9_-])?$`)

func normalizeGitHubJournalRepository(host, repo string) (string, string, bool) {
	host, repo = strings.ToLower(host), strings.ToLower(repo)
	if len(host) > 253 {
		return "", "", false
	}
	for label := range strings.SplitSeq(host, ".") {
		if !githubJournalHostLabel.MatchString(label) {
			return "", "", false
		}
	}
	owner, name, ok := strings.Cut(repo, "/")
	if !ok || !githubJournalRepoPart.MatchString(owner) || !githubJournalRepoPart.MatchString(name) {
		return "", "", false
	}
	return host, repo, true
}

func (r *githubMutationRequest) normalize() bool {
	var ok bool
	r.Host, r.Repository, ok = normalizeGitHubJournalRepository(r.Host, r.Repository)
	return ok && githubJournalName(r.OperationID, 128) &&
		filepath.IsAbs(r.CheckoutRoot) && r.CheckoutRoot != "/" && filepath.Clean(r.CheckoutRoot) == r.CheckoutRoot &&
		utf8.ValidString(r.CheckoutRoot) && !strings.ContainsRune(r.CheckoutRoot, 0) &&
		r.RequestDigest != ([sha256.Size]byte{})
}

func (i *githubMutationIntent) normalize(host, kind string) bool {
	// The worker fills the remote head target from its own merge snapshot.
	if i.Cleanup.RemoteHeadRepositoryID != "" || i.Cleanup.RemoteHeadDefaultRef != "" {
		return false
	}
	var ok bool
	if i.HeadRepository != "" {
		_, i.HeadRepository, ok = normalizeGitHubJournalRepository(host, i.HeadRepository)
		if !ok {
			return false
		}
	}
	if i.Cleanup.SwitchRemoteRepository != "" {
		_, i.Cleanup.SwitchRemoteRepository, ok = normalizeGitHubJournalRepository(host, i.Cleanup.SwitchRemoteRepository)
		if !ok {
			return false
		}
	}
	return i.valid(kind)
}

func (i githubMutationIntent) valid(kind string) bool {
	if i.Version != 1 || i.PullRequestNumber < 0 || i.PullRequestNumber > math.MaxInt32 ||
		(i.BaseRef != "" && !githubJournalBranch(i.BaseRef)) {
		return false
	}
	hasHead := i.HeadRepository != "" && i.Head.valid()
	noHead := i.HeadRepository == "" && i.Head == (githubMutationRef{})
	noMerge := i.MergeMode == "" && i.MergeMethod == "" && i.Cleanup == (githubMutationCleanup{})
	switch kind {
	case "create":
		return i.PullRequestNumber == 0 && i.BaseRef != "" && hasHead && noMerge
	case "close":
		return i.PullRequestNumber > 0 && noHead && i.BaseRef == "" && noMerge
	case "merge":
		return i.PullRequestNumber > 0 && hasHead &&
			(i.MergeMethod == "" || i.MergeMethod == "merge" || i.MergeMethod == "squash" || i.MergeMethod == "rebase") &&
			(i.MergeMode == "immediate" && i.Cleanup.valid() ||
				i.MergeMode == "deferred" && i.MergeMethod != "" && i.Cleanup == (githubMutationCleanup{}))
	default:
		return false
	}
}

func (c githubMutationCleanup) valid() bool {
	if (c.RemoteHeadRepositoryID != "" || c.RemoteHeadDefaultRef != "") &&
		(!c.DeleteRemoteHead || c.RemoteHeadRepositoryID == "" || !githubJournalBranch(c.RemoteHeadDefaultRef)) {
		return false
	}
	if c.SwitchTarget != (githubMutationRef{}) && !c.SwitchTarget.valid() ||
		c.LocalHead != (githubMutationRef{}) && (!c.LocalHead.valid() || c.LocalHead.FullRef == c.SwitchTarget.FullRef) {
		return false
	}
	if c.SwitchRemote == "" {
		return c.SwitchRemoteRepository == "" && c.SwitchRemoteRef == ""
	}
	return c.SwitchTarget.valid() && len(c.SwitchRemote) <= 256 &&
		githubJournalBranch("refs/heads/"+c.SwitchRemote) && githubJournalBranch(c.SwitchRemoteRef)
}

func (r githubMutationRef) valid() bool {
	return githubJournalBranch(r.FullRef) && githubJournalObjectID(r.ObjectID)
}

func githubJournalName(value string, limit int) bool {
	return value != "" && len(value) <= limit && utf8.ValidString(value) &&
		!strings.ContainsFunc(value, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) })
}

func githubJournalBranch(value string) bool {
	branch, ok := strings.CutPrefix(value, "refs/heads/")
	if !ok || !githubJournalName(branch, 1024) || strings.ContainsAny(branch, "~^:?*[\\") ||
		strings.Contains(branch, "..") || strings.Contains(branch, "@{") || strings.HasSuffix(branch, ".") {
		return false
	}
	for part := range strings.SplitSeq(branch, "/") {
		if part == "" || strings.HasPrefix(part, ".") || strings.HasSuffix(part, ".lock") {
			return false
		}
	}
	return true
}

func githubJournalObjectID(value string) bool {
	if len(value) != 40 && len(value) != 64 {
		return false
	}
	_, err := hex.DecodeString(value)
	return err == nil
}

const githubMutationColumns = `operation_id, checkout_root, github_host, repository, kind,
	request_fingerprint, intent, phase, revision, published, cleanup_completed, result, created_at, updated_at, finished_at`
const githubMutationByID = "SELECT " + githubMutationColumns + " FROM github_mutations WHERE operation_id = ?"

func scanGitHubMutation(row interface{ Scan(...any) error }) (githubMutationRecord, error) {
	var record githubMutationRecord
	var intent, result []byte
	var finished sql.NullString
	err := row.Scan(&record.OperationID, &record.CheckoutRoot, &record.Host, &record.Repository,
		&record.Kind, &record.fingerprint, &intent, &record.Phase, &record.Revision,
		&record.Published, &record.CleanupCompleted, &result, &record.CreatedAt, &record.UpdatedAt, &finished)
	if err != nil {
		return githubMutationRecord{}, err
	}
	if intent != nil {
		if err := json.Unmarshal(intent, &record.Intent); err != nil {
			return githubMutationRecord{}, err
		}
	}
	if result != nil {
		if err := json.Unmarshal(result, &record.Result); err != nil {
			return githubMutationRecord{}, err
		}
	}
	record.FinishedAt = finished.String
	return record, nil
}

func (r githubMutationRequest) fingerprint() [sha256.Size]byte {
	encoded, _ := json.Marshal(r)
	return sha256.Sum256(encoded)
}

// Checkpoints record the next effect and its guards in the same revision as
// the phase transition. No request content is copied into the intent.
func checkpointGitHubMutation(ctx context.Context, s *storage.Store, record githubMutationRecord, phase githubMutationPhase) (githubMutationRecord, error) {
	if record.Intent == nil || phase < record.Phase || phase >= githubMutationFinished {
		return githubMutationRecord{}, errGitHubMutationInvalid
	}
	intent, err := json.Marshal(record.Intent)
	if err != nil {
		return githubMutationRecord{}, err
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	return updateGitHubMutation(ctx, s, `
		UPDATE github_mutations SET phase = ?1, intent = ?2, revision = revision + 1, updated_at = ?3
		WHERE operation_id = ?4 AND revision = ?5 AND finished_at IS NULL`,
		phase, string(intent), now, record.OperationID, record.Revision)
}

func beginGitHubMutation(ctx context.Context, s *storage.Store, request githubMutationRequest) (githubMutationRecord, bool, error) {
	if !request.normalize() {
		return githubMutationRecord{}, false, errGitHubMutationInvalid
	}
	fingerprint := request.fingerprint()
	var record githubMutationRecord
	admitted := false
	err := s.WithDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil) // BEGIN IMMEDIATE via storage.OpenDatabase.
		if err != nil {
			return err
		}
		defer tx.Rollback()
		record, err = scanGitHubMutation(tx.QueryRowContext(ctx, githubMutationByID, request.OperationID))
		switch {
		case err == nil:
			if !bytes.Equal(record.fingerprint, fingerprint[:]) {
				return errGitHubMutationIDConflict
			}
			return tx.Commit()
		case !errors.Is(err, sql.ErrNoRows):
			return err
		}
		if !request.Intent.normalize(request.Host, request.Kind) {
			return errGitHubMutationInvalid
		}
		intent, err := json.Marshal(request.Intent)
		if err != nil {
			return err
		}
		now := time.Now().UTC().Format(time.RFC3339Nano)
		record, err = scanGitHubMutation(tx.QueryRowContext(ctx, `
			INSERT INTO github_mutations (operation_id, checkout_root, github_host, repository,
				kind, request_fingerprint, intent, phase, revision, created_at, updated_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
			ON CONFLICT(github_host, repository) WHERE finished_at IS NULL DO NOTHING
			RETURNING `+githubMutationColumns, request.OperationID, request.CheckoutRoot,
			request.Host, request.Repository, request.Kind, fingerprint[:], string(intent),
			githubMutationAdmitted, now, now))
		if errors.Is(err, sql.ErrNoRows) {
			return errGitHubMutationRepoBusy
		}
		if err != nil {
			return err
		}
		if err := tx.Commit(); err != nil {
			return err
		}
		admitted = true
		return nil
	})
	if err != nil {
		return githubMutationRecord{}, false, err
	}
	return record, admitted, nil
}

func advanceGitHubMutation(ctx context.Context, s *storage.Store, id string, revision int64, phase githubMutationPhase, completed githubMutationCleanupSteps) (githubMutationRecord, error) {
	if phase <= githubMutationAdmitted || phase >= githubMutationFinished ||
		completed&^githubMutationAllCleanup != 0 || (completed != 0 && phase != githubMutationCleanupPending) {
		return githubMutationRecord{}, errGitHubMutationInvalid
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	return updateGitHubMutation(ctx, s, `
		UPDATE github_mutations
		SET phase = ?1, cleanup_completed = ?2, revision = revision + 1, updated_at = ?3,
			published = published OR (?1 = ?6)
		WHERE operation_id = ?4 AND revision = ?5 AND finished_at IS NULL
		  AND (phase < ?1 OR (phase = ?1 AND cleanup_completed != ?2))
		  AND (cleanup_completed & ?2) = cleanup_completed`, phase, completed, now, id, revision, githubMutationPublishConfirmed)
}

func finishGitHubMutation(ctx context.Context, s *storage.Store, id string, revision int64, result githubMutationResult) (githubMutationRecord, error) {
	switch result.Outcome {
	case "applied", "queued", "not_applied":
	default:
		return githubMutationRecord{}, errGitHubMutationInvalid
	}
	if result.PullRequestNumber < 0 || result.PullRequestNumber > math.MaxInt32 {
		return githubMutationRecord{}, errGitHubMutationInvalid
	}
	encoded, err := json.Marshal(result)
	if err != nil {
		return githubMutationRecord{}, err
	}
	now := time.Now().UTC().Format(time.RFC3339Nano)
	// Clearing intent leaves a small receipt. Setting finished_at releases the
	// partial unique index entry in the same transaction.
	return updateGitHubMutation(ctx, s, `
		UPDATE github_mutations SET phase = ?, revision = revision + 1, intent = NULL,
			result = ?, updated_at = ?, finished_at = ?
		WHERE operation_id = ? AND revision = ? AND finished_at IS NULL`,
		githubMutationFinished, string(encoded), now, now, id, revision)
}

func updateGitHubMutation(ctx context.Context, s *storage.Store, statement string, args ...any) (githubMutationRecord, error) {
	var record githubMutationRecord
	err := s.WithDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		record, err = scanGitHubMutation(tx.QueryRowContext(ctx, statement+" RETURNING "+githubMutationColumns, args...))
		if errors.Is(err, sql.ErrNoRows) {
			return errGitHubMutationProgressConflict
		}
		if err != nil {
			return err
		}
		return tx.Commit()
	})
	if err != nil {
		return githubMutationRecord{}, err
	}
	return record, nil
}

// Step 2 must look up the receipt by ID before resolving mutable checkout facts
// and check the request fingerprint before returning the receipt.
func gitHubMutationReceipt(ctx context.Context, s *storage.Store, id string) (githubMutationRecord, error) {
	var record githubMutationRecord
	err := s.WithDatabase(ctx, func(db *sql.DB) error {
		var err error
		record, err = scanGitHubMutation(db.QueryRowContext(ctx, githubMutationByID, id))
		return err
	})
	return record, err
}

const unfinishedGitHubMutationQuery = "SELECT " + githubMutationColumns + " FROM github_mutations WHERE finished_at IS NULL"

func allUnfinishedGitHubMutations(ctx context.Context, s *storage.Store) ([]githubMutationRecord, error) {
	return queryUnfinishedGitHubMutations(ctx, s, unfinishedGitHubMutationQuery)
}

func unfinishedGitHubMutations(ctx context.Context, s *storage.Store, host, repo string) ([]githubMutationRecord, error) {
	host, repo, ok := normalizeGitHubJournalRepository(host, repo)
	if !ok {
		return nil, errGitHubMutationInvalid
	}
	return queryUnfinishedGitHubMutations(ctx, s, unfinishedGitHubMutationQuery+" AND github_host = ? AND repository = ?", host, repo)
}

func queryUnfinishedGitHubMutations(ctx context.Context, s *storage.Store, query string, args ...any) ([]githubMutationRecord, error) {
	var records []githubMutationRecord
	err := s.WithDatabase(ctx, func(db *sql.DB) error {
		rows, err := db.QueryContext(ctx, query, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			record, err := scanGitHubMutation(rows)
			if err != nil {
				return err
			}
			records = append(records, record)
		}
		return rows.Err()
	})
	return records, err
}
