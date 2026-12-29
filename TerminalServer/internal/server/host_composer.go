package server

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
	"unicode"
	"unicode/utf8"

	"github.com/rivo/uniseg"
	"golang.org/x/text/unicode/norm"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

const (
	composerSelectionLimit = 65_536
	composerTextLimit      = 8_192
	composerIDLimit        = 128
	composerItemLimit      = 64
	composerTabLimit       = 1 << 20
	composerRemovedIDLimit = 1_024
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

func (l *composerLocation) UnmarshalJSON(data []byte) error {
	type location composerLocation
	fields := struct {
		*location
		RootPath *string `json:"rootPath"`
	}{location: (*location)(l)}
	if err := json.Unmarshal(data, &fields); err != nil {
		return err
	}
	l.RootPath = ""
	if fields.RootPath != nil {
		if *fields.RootPath == "" {
			return errors.New("empty composer rootPath")
		}
		l.RootPath = *fields.RootPath
	}
	return nil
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
	DiffContext        composerJSONObject `json:"diffContext,omitempty"`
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
	entries    []composerEntry
	digests    map[string][sha256.Size]byte
	removedIDs []string // Oldest removal first. Live IDs are never evicted.
	bytes      int      // Sum of the encoded live entries, excluding array punctuation.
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
	CommentID      string           `json:"commentID"`
	CommentText    string           `json:"commentText"`
}

func (h *hostServices) executeComposer(ctx context.Context, method string, payload json.RawMessage) (any, uint64, string) {
	var req composerRequest
	if json.Unmarshal(payload, &req) != nil || req.WorkspaceTabID == "" ||
		(method == "composer.add" && req.Comment == nil) ||
		(method == "composer.remove" && !validComposerRemove(req.CommentIDs)) ||
		(method == "composer.update" && !validComposerID(req.CommentID)) {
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
	case "composer.update":
		changed, code := h.updateComposerCommentLocked(req.WorkspaceTabID, req.CommentID, req.CommentText)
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
	h.invalidate(hostapi.DomainComposer)
	return true, ""
}

// Editing keeps the entry's id and position. tab.digests keeps the digest of
// the content first added, so a retried add of the original stays a no-op.
func (h *hostServices) updateComposerCommentLocked(tabID, id, text string) (bool, string) {
	tab := h.composerTabs[tabID]
	if tab == nil {
		return false, "not_found"
	}
	index := slices.IndexFunc(tab.entries, func(entry composerEntry) bool { return entry.id == id })
	if index < 0 {
		return false, "not_found"
	}
	var comment composerComment
	if json.Unmarshal(tab.entries[index].encoded, &comment) != nil {
		return false, "internal_error"
	}
	if comment.CommentText == text {
		return false, ""
	}
	comment.CommentText = text
	if !comment.valid() {
		return false, "invalid_request"
	}
	encoded, err := json.Marshal(comment)
	if err != nil {
		return false, "invalid_request"
	}
	total := tab.bytes - len(tab.entries[index].encoded) + len(encoded)
	if total+len(tab.entries)+1 > composerTabLimit {
		return false, "too_large"
	}
	tab.entries[index].encoded = encoded
	tab.bytes = total
	h.invalidate(hostapi.DomainComposer)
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
		if len(tab.removedIDs) == composerRemovedIDLimit {
			delete(tab.digests, tab.removedIDs[0])
			tab.removedIDs = slices.Delete(tab.removedIDs, 0, 1)
		}
		tab.removedIDs = append(tab.removedIDs, entry.id)
		tab.bytes -= len(entry.encoded)
		return true
	})
	if len(tab.entries) == count {
		return false
	}
	h.invalidate(hostapi.DomainComposer)
	return true
}

func (h *hostServices) composerTabMembership(ctx context.Context, tabID string) string {
	if tabID == "" {
		return "invalid_request"
	}
	err := h.storage.WithDatabase(ctx, func(db *sql.DB) error {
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
	case storage.FailureCode(err) != "":
		return storage.FailureCode(err)
	default:
		return "storage_unavailable"
	}
}

// moveComposerCommentsLocked adds the comments of a tab that is going away to another tab, as far
// as they fit. The caller must hold sessionMu.
func (h *hostServices) moveComposerCommentsLocked(from, to string) {
	source := h.composerTabs[from]
	if source == nil {
		return
	}
	for _, entry := range source.entries {
		var comment composerComment
		if json.Unmarshal(entry.encoded, &comment) == nil {
			h.appendComposerCommentLocked(to, comment)
		}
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
		h.invalidate(hostapi.DomainComposer)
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
	switch l.Kind {
	case "ownerFile":
		return l.SourcePaneContentID == "" && l.LaunchIdentity == nil && l.SourceName == nil && l.SourceTarget == nil &&
			validComposerOwnerPath(l.Path, l.RootPath)
	case "ssh":
		target := l.SourceTarget
		return validComposerSSHPath(l.RootPath) && validComposerSSHPath(l.Path) && commentPathWithinRoot(l.Path, l.RootPath) &&
			l.SourcePaneContentID != "" && len(l.LaunchIdentity) > 0 &&
			target != nil && target.Locality == "remote" && target.PaneContentID == l.SourcePaneContentID &&
			target.RemoteConnectionGeneration != "" && target.RemoteCapabilitySessionID != ""
	default:
		return false
	}
}

func validComposerOwnerPath(path, root string) bool {
	parts := normalizedComposerOwnerPath(path)
	if parts == nil || root == "" {
		return parts != nil
	}
	rootParts := normalizedComposerOwnerPath(root)
	return rootParts != nil && len(parts) >= len(rootParts) && slices.Equal(parts[:len(rootParts)], rootParts)
}

// LocalFileLocation rejects traversal above / and compares paths using Swift
// String's canonical equivalence. These components are only used for validation.
func normalizedComposerOwnerPath(path string) []string {
	parts := composerAbsolutePathParts(path)
	if parts == nil {
		return nil
	}
	normalized := make([]string, 0, len(parts))
	for _, part := range parts {
		switch part {
		case "", ".":
		case "..":
			if len(normalized) == 0 {
				return nil
			}
			normalized = normalized[:len(normalized)-1]
		default:
			normalized = append(normalized, norm.NFC.String(part))
		}
	}
	return normalized
}

func validComposerSSHPath(path string) bool {
	// SSHRemoteFilesRequest validates the original bytes and requires clean paths.
	if len(path) > 4096 || strings.ContainsFunc(path, unicode.IsControl) {
		return false
	}
	if path == "/" {
		return true
	}
	parts := composerAbsolutePathParts(path)
	if parts == nil {
		return false
	}
	return !slices.ContainsFunc(parts, func(part string) bool {
		return part == "" || part == "." || part == ".."
	})
}

// Swift splits on a standalone "/" Character. A slash with a combining mark
// belongs to the surrounding component.
func composerAbsolutePathParts(path string) []string {
	if !utf8.ValidString(path) || strings.ContainsRune(path, 0) {
		return nil
	}
	characters := uniseg.NewGraphemes(path)
	if !characters.Next() || characters.Str() != "/" {
		return nil
	}
	var parts []string
	start := 1
	for characters.Next() {
		if characters.Str() == "/" {
			from, to := characters.Positions()
			parts = append(parts, path[start:from])
			start = to
		}
	}
	return append(parts, path[start:])
}
