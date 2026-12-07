package sshprofile

import (
	"context"
	"database/sql"
	"math"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
)

type RecoveryRequest struct {
	ID    string `json:"id"`
	Token string `json:"token,omitempty"`
	Draft *Draft `json:"draft,omitempty"`
}
type sshRecoveryReply struct {
	Outcome    string               `json:"outcome"`
	ProfileID  string               `json:"profileID,omitempty"`
	Token      string               `json:"token,omitempty"`
	Values     *sshRecoveryValues   `json:"values,omitempty"`
	Provenance *sshSourceProvenance `json:"sourceProvenance,omitempty"`
}

func ReadRecovery(ctx context.Context, db *sql.DB, id string, deletion bool) (sshRecoveryReply, error) {
	reply := sshRecoveryReply{Outcome: "unavailable"}
	id = strings.ToUpper(id)
	tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return reply, err
	}
	defer tx.Rollback()
	candidate, err := ReadRecoveryCandidate(ctx, tx, id)
	if err != nil {
		return reply, err
	}
	if candidate.Outcome == "missing" {
		reply.Outcome = "missing"
		return reply, nil
	}
	if candidate.Outcome == "valid" || (!deletion && candidate.Outcome != "available") {
		return reply, nil
	}
	token, err := ExactFingerprint(ctx, tx, id)
	if err != nil {
		return reply, err
	}
	if token == nil {
		reply.Outcome = "missing"
		return reply, nil
	}
	reply = sshRecoveryReply{Outcome: "available", ProfileID: id, Token: *token}
	if !deletion {
		reply.Values = candidate.Values
		reply.Provenance = candidate.Provenance
	}
	return reply, tx.Commit()
}

func MutateRecovery(ctx context.Context, db *sql.DB, request RecoveryRequest, deletion bool) (MutationResult, error) {
	result := func(outcome string) MutationResult { return MutationResult{Outcome: outcome} }
	if err := hostapi.UUIDFieldProblem("id", request.ID); err != nil {
		return result("unavailable"), err
	}
	if request.Token == "" {
		return result("unavailable"), hostapi.FieldProblem("token", "is required")
	}
	if len(request.Token) > 1024 {
		return result("unavailable"), hostapi.FieldProblem("token", "is too long")
	}
	request.ID = strings.ToUpper(request.ID)
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return result("unavailable"), err
	}
	defer tx.Rollback()
	token, err := ExactFingerprint(ctx, tx, request.ID)
	if err != nil {
		return result("unavailable"), err
	}
	if token == nil {
		return result("missing"), nil
	}
	if *token != request.Token {
		return result("stale"), nil
	}
	candidate, err := ReadRecoveryCandidate(ctx, tx, request.ID)
	if err != nil {
		return result("unavailable"), err
	}
	if candidate.Outcome == "valid" {
		return result("unavailable"), nil
	}
	if deletion {
		var hasLinks bool
		if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM ssh_profile_credential_links WHERE profile_id=?)", request.ID).Scan(&hasLinks); err != nil {
			return result("unavailable"), err
		}
		if hasLinks {
			return result("local_authentication_required"), nil
		}
		if _, err = tx.ExecContext(ctx, "DELETE FROM ssh_profiles WHERE id=?", request.ID); err != nil {
			return result("unavailable"), err
		}
		return result("succeeded"), tx.Commit()
	}
	if candidate.Outcome != "available" || candidate.preserved == nil {
		return result("unavailable"), nil
	}
	if candidate.preserved.Revision >= math.MaxInt64 {
		return result("unavailable"), nil
	}
	if request.Draft == nil {
		return result("unavailable"), hostapi.FieldProblem("draft", "is required")
	}
	profile, err := request.Draft.Profile(candidate.preserved)
	if err != nil {
		return result("unavailable"), err
	}
	if err = Write(ctx, tx, profile, false); err != nil {
		return result("unavailable"), err
	}
	if err = tx.Commit(); err != nil {
		return result("unavailable"), err
	}
	// The stored name was unreadable, so open panes may show any earlier name.
	return MutationResult{Outcome: "succeeded", Profile: &profile, NameChanged: true}, nil
}
