package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"
	"unicode/utf8"
)

const (
	composerSelectionLimit = 65_536
	composerTextLimit      = 8_192
	composerIDLimit        = 128
	composerItemLimit      = 64
	composerTabLimit       = 1 << 20
)

type composerComment struct {
	ID                       string                  `json:"id"`
	Location                 composerLocation        `json:"location"`
	LineRange                composerLineRange       `json:"lineRange"`
	SelectedText             string                  `json:"selectedText"`
	SelectedTextWasTruncated bool                    `json:"selectedTextWasTruncated"`
	CommentText              string                  `json:"commentText"`
	DiffSide                 string                  `json:"diffSide,omitempty"`
	DiffProvenance           *composerDiffProvenance `json:"diffProvenance,omitempty"`
}

type composerLocation struct {
	Kind                string                `json:"kind"`
	Path                string                `json:"path"`
	RootPath            string                `json:"rootPath,omitempty"`
	SourcePaneContentID string                `json:"sourcePaneContentID,omitempty"`
	LaunchIdentity      composerJSONObject    `json:"launchIdentity,omitempty"`
	SourceName          *string               `json:"sourceName,omitempty"`
	SourceTarget        *composerSourceTarget `json:"sourceTarget,omitempty"`
}

type composerSourceTarget struct {
	Locality                   string             `json:"locality"`
	PaneContentID              string             `json:"paneContentID"`
	CWDSource                  string             `json:"cwdSource"`
	Path                       *string            `json:"path,omitempty"`
	RemoteConnectionGeneration string             `json:"remoteConnectionGeneration"`
	RemoteCapabilitySessionID  string             `json:"remoteCapabilitySessionID"`
	RemoteSession              composerJSONObject `json:"remoteSession,omitempty"`
	RemoteTool                 composerJSONObject `json:"remoteTool,omitempty"`
	RegistrationGeneration     *uint64            `json:"registrationGeneration,omitempty"`
	LocalToolInstanceID        *string            `json:"localToolInstanceID,omitempty"`
}

type composerLineRange struct {
	StartLine int `json:"startLine"`
	EndLine   int `json:"endLine"`
}

type composerDiffProvenance struct {
	SourceKey          string             `json:"sourceKey"`
	Anchor             composerJSONObject `json:"anchor"`
	SelectedTextDigest string             `json:"selectedTextDigest"`
	Lane               string             `json:"lane,omitempty"`
	ChangesContext     composerJSONObject `json:"changesContext,omitempty"`
	ContextLines       int                `json:"contextLines"`
}

// Nested source metadata uses its existing wire shapes. Preserve integer
// precision and let encoding/json sort object keys before computing a digest.
type composerJSONObject map[string]any

func (o *composerJSONObject) UnmarshalJSON(data []byte) error {
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	return decoder.Decode((*map[string]any)(o))
}

type composerEntry struct {
	id      string
	encoded json.RawMessage
}

type composerTab struct {
	entries []composerEntry
	digests map[string][sha256.Size]byte
	bytes   int // Sum of the encoded live entries, excluding array punctuation.
}

type composerListResult struct {
	Comments []json.RawMessage `json:"comments"`
}

type composerMutationResult struct {
	Changed bool `json:"changed"`
}

type composerRequest struct {
	WorkspaceTabID string           `json:"workspaceTabID"`
	Comment        *composerComment `json:"comment"`
	CommentIDs     []string         `json:"commentIDs"`
}

func (h *hostServices) executeComposer(ctx context.Context, method string, payload json.RawMessage) (any, uint64, string) {
	var req composerRequest
	if json.Unmarshal(payload, &req) != nil || req.WorkspaceTabID == "" ||
		(method == "composer.add" && req.Comment == nil) ||
		(method == "composer.remove" && !validComposerRemove(req.CommentIDs)) {
		return nil, h.currentRevision(), "invalid_request"
	}
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	if code := h.composerTabMembership(ctx, req.WorkspaceTabID); code != "" {
		return nil, h.currentRevision(), code
	}
	switch method {
	case "composer.list":
		comments := []json.RawMessage{}
		if tab := h.composerTabs[req.WorkspaceTabID]; tab != nil {
			comments = make([]json.RawMessage, 0, len(tab.entries))
			for _, entry := range tab.entries {
				comments = append(comments, entry.encoded)
			}
		}
		return composerListResult{comments}, h.currentRevision(), ""
	case "composer.add":
		changed, code := h.appendComposerCommentLocked(req.WorkspaceTabID, *req.Comment)
		return composerMutationResult{changed}, h.currentRevision(), code
	default: // composer.remove
		changed := h.removeComposerCommentsLocked(req.WorkspaceTabID, req.CommentIDs)
		return composerMutationResult{changed}, h.currentRevision(), ""
	}
}

func (h *hostServices) appendComposerComment(tabID string, comment composerComment) (changed bool, code string) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	if code := h.composerTabMembership(ctx, tabID); code != "" {
		return false, code
	}
	return h.appendComposerCommentLocked(tabID, comment)
}

// The caller must hold sessionMu and have verified current tab membership.
func (h *hostServices) appendComposerCommentLocked(tabID string, comment composerComment) (bool, string) {
	if !comment.valid() {
		return false, "invalid_request"
	}
	encoded, err := json.Marshal(comment)
	if err != nil {
		return false, "invalid_request"
	}
	digest := sha256.Sum256(encoded)
	tab := h.composerTabs[tabID]
	if tab == nil {
		tab = &composerTab{digests: make(map[string][sha256.Size]byte)}
	}
	if previous, ok := tab.digests[comment.ID]; ok {
		if previous == digest {
			return false, ""
		}
		return false, "id_conflict"
	}
	if len(tab.entries) == composerItemLimit {
		return false, "too_large"
	}

	if len(comment.SelectedText) > composerSelectionLimit {
		end := composerSelectionLimit
		for !utf8.RuneStart(comment.SelectedText[end]) {
			end--
		}
		comment.SelectedText = comment.SelectedText[:end]
		comment.SelectedTextWasTruncated = true
		encoded, err = json.Marshal(comment)
		if err != nil {
			return false, "invalid_request"
		}
	}
	// The added entry makes an array of n+1 items, with n commas and two brackets.
	if tab.bytes+len(encoded)+len(tab.entries)+2 > composerTabLimit {
		return false, "too_large"
	}
	tab.entries = append(tab.entries, composerEntry{comment.ID, encoded})
	tab.bytes += len(encoded)
	tab.digests[comment.ID] = digest
	if h.composerTabs == nil {
		h.composerTabs = make(map[string]*composerTab)
	}
	h.composerTabs[tabID] = tab
	h.invalidate(hostDomainComposer)
	return true, ""
}

func (h *hostServices) removeComposerCommentsLocked(tabID string, ids []string) bool {
	tab := h.composerTabs[tabID]
	if tab == nil {
		return false
	}
	count := len(tab.entries)
	tab.entries = slices.DeleteFunc(tab.entries, func(entry composerEntry) bool {
		if !slices.Contains(ids, entry.id) {
			return false
		}
		tab.bytes -= len(entry.encoded)
		return true
	})
	if len(tab.entries) == count {
		return false
	}
	h.invalidate(hostDomainComposer)
	return true
}

func (h *hostServices) composerTabMembership(ctx context.Context, tabID string) string {
	if tabID == "" {
		return "invalid_request"
	}
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		var exists int
		return db.QueryRowContext(ctx, "SELECT 1 FROM session_workspace_tabs WHERE id = ?", tabID).Scan(&exists)
	})
	switch {
	case err == nil:
		return ""
	case errors.Is(err, sql.ErrNoRows):
		return "tab_not_found"
	case ctx.Err() != nil:
		return "cancelled"
	case storageFailureCode(err) != "":
		return storageFailureCode(err)
	default:
		return "storage_unavailable"
	}
}

// Prune only after the session transaction commits, while sessionMu still
// excludes composer requests. A layout mutation publishes at most one change.
func (h *hostServices) pruneComposerTabs(tabs []sessionWorkspaceTab) {
	if len(h.composerTabs) == 0 {
		return
	}
	keep := make(map[string]bool, len(tabs))
	for _, tab := range tabs {
		keep[tab.ID] = true
	}
	changed := false
	for id, tab := range h.composerTabs {
		if !keep[id] {
			changed = changed || len(tab.entries) > 0
			delete(h.composerTabs, id)
		}
	}
	if changed {
		h.invalidate(hostDomainComposer)
	}
}

func validComposerRemove(ids []string) bool {
	if ids == nil || len(ids) > composerItemLimit {
		return false
	}
	for _, id := range ids {
		if !validComposerID(id) {
			return false
		}
	}
	return true
}

func validComposerID(id string) bool {
	return len(id) > 0 && len(id) <= composerIDLimit && utf8.ValidString(id)
}

func (c composerComment) valid() bool {
	return validComposerID(c.ID) && c.LineRange.StartLine > 0 && c.LineRange.EndLine >= c.LineRange.StartLine &&
		len(c.CommentText) <= composerTextLimit && strings.TrimSpace(c.CommentText) != "" &&
		utf8.ValidString(c.CommentText) && utf8.ValidString(c.SelectedText) &&
		(c.DiffSide == "" || c.DiffSide == "old" || c.DiffSide == "new") &&
		(c.DiffProvenance == nil || len(c.DiffProvenance.Anchor) != 0) && c.Location.valid()
}

func (l composerLocation) valid() bool {
	if !strings.HasPrefix(l.Path, "/") || strings.ContainsRune(l.Path, 0) ||
		(l.RootPath != "" && (!strings.HasPrefix(l.RootPath, "/") || strings.ContainsRune(l.RootPath, 0))) {
		return false
	}
	switch l.Kind {
	case "ownerFile":
		return l.SourcePaneContentID == "" && l.LaunchIdentity == nil && l.SourceName == nil && l.SourceTarget == nil
	case "ssh":
		target := l.SourceTarget
		return l.RootPath != "" && l.SourcePaneContentID != "" && len(l.LaunchIdentity) > 0 &&
			target != nil && target.Locality == "remote" && target.PaneContentID == l.SourcePaneContentID &&
			target.RemoteConnectionGeneration != "" && target.RemoteCapabilitySessionID != ""
	default:
		return false
	}
}
