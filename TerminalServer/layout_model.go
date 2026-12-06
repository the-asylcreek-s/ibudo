package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"slices"
	"strings"
)

// The split-layout tree of one workspace tab, as the Swift app encodes it
// (SessionLayoutPayloadV1 and WorkspaceTabLayoutState). Struct fields are declared in
// alphabetical JSON-key order so the output matches Swift's .sortedKeys.

const (
	layoutVersion        = 1
	layoutKindLeaf       = "leaf"
	layoutKindSplit      = "split"
	layoutAxisHorizontal = "horizontal"
	layoutAxisVertical   = "vertical"
)

type layoutPayload struct {
	LayoutState    layoutState `json:"layoutState"`
	Version        int         `json:"version"`
	WorkspaceTabID string      `json:"workspaceTabID"`
}

// layoutState carries the per-Mac fields (LastGeometrySnapshot, SelectedSlotID and each slot's
// SelectedContentID) when present; the server's stored payload normally lacks them.
type layoutState struct {
	LastGeometrySnapshot json.RawMessage `json:"lastGeometrySnapshot,omitempty"`
	Root                 layoutNode      `json:"root"`
	SelectedSlotID       *string         `json:"selectedSlotID,omitempty"`
	SlotRecords          []layoutSlot    `json:"slotRecords"`
	Version              int             `json:"version"`
}

// layoutNode is a leaf (SlotID) or a split (Branch), told apart by Kind.
type layoutNode struct {
	Branch *layoutBranch `json:"branch,omitempty"`
	Kind   string        `json:"kind"`
	SlotID string        `json:"slotID,omitempty"`
}

type layoutBranch struct {
	Axis   string     `json:"axis"`
	First  layoutNode `json:"first"`
	ID     string     `json:"id"`
	Ratio  float64    `json:"ratio"`
	Second layoutNode `json:"second"`
}

type layoutSlot struct {
	ContentIDs        []string `json:"contentIDs"`
	CreatedAt         string   `json:"createdAt"`
	ID                string   `json:"id"`
	SelectedContentID *string  `json:"selectedContentID,omitempty"`
	UpdatedAt         string   `json:"updatedAt"`
}

// layoutInvalid carries the same reason strings as Swift's PaneLayoutValidationResult.
type layoutInvalid struct{ Reason string }

func (e *layoutInvalid) Error() string { return "invalid layout: " + e.Reason }

func decodeLayoutPayload(payload string) (layoutPayload, error) {
	var p layoutPayload
	dec := json.NewDecoder(strings.NewReader(payload))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&p); err != nil {
		return layoutPayload{}, fmt.Errorf("decode layout payload: %w", err)
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) {
		return layoutPayload{}, errors.New("decode layout payload: trailing data")
	}
	if bytes.Equal(p.LayoutState.LastGeometrySnapshot, []byte("null")) {
		p.LayoutState.LastGeometrySnapshot = nil
	}
	if p.LayoutState.SlotRecords == nil {
		return layoutPayload{}, errors.New("decode layout payload: slotRecords missing")
	}
	for _, slot := range p.LayoutState.SlotRecords {
		if slot.ContentIDs == nil {
			return layoutPayload{}, fmt.Errorf("decode layout payload: slot %q has no contentIDs", slot.ID)
		}
	}
	if err := p.LayoutState.Root.checkShape(); err != nil {
		return layoutPayload{}, fmt.Errorf("decode layout payload: %w", err)
	}
	return p, nil
}

// checkShape rejects what Swift's custom decoder rejects: an unknown kind, a leaf without a
// slotID, a split without a branch, an unknown axis.
func (n layoutNode) checkShape() error {
	switch n.Kind {
	case layoutKindLeaf:
		if n.SlotID == "" || n.Branch != nil {
			return errors.New("leaf node needs a slotID and no branch")
		}
		return nil
	case layoutKindSplit:
		if n.Branch == nil || n.SlotID != "" {
			return errors.New("split node needs a branch and no slotID")
		}
		if n.Branch.Axis != layoutAxisHorizontal && n.Branch.Axis != layoutAxisVertical {
			return fmt.Errorf("unknown axis %q", n.Branch.Axis)
		}
		if err := n.Branch.First.checkShape(); err != nil {
			return err
		}
		return n.Branch.Second.checkShape()
	default:
		return fmt.Errorf("unknown node kind %q", n.Kind)
	}
}

func (p layoutPayload) encode() (string, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(p); err != nil {
		return "", fmt.Errorf("encode layout payload: %w", err)
	}
	return strings.TrimSuffix(buf.String(), "\n"), nil
}

// validate mirrors WorkspaceTabLayoutState.validationResult: same checks, same order, same
// reasons. An empty contentIDs skips the missing_content_records check, as in Swift.
func (s *layoutState) validate(contentIDs []string) error {
	if s.Version != layoutVersion {
		return &layoutInvalid{"unsupported_version"}
	}
	treeIDs := s.Root.leafSlotIDs(nil)
	if layoutHasDuplicates(treeIDs) {
		return &layoutInvalid{"duplicate_slot_ids"}
	}
	recordIDs := make([]string, len(s.SlotRecords))
	for i, slot := range s.SlotRecords {
		recordIDs[i] = slot.ID
	}
	if layoutHasDuplicates(recordIDs) {
		return &layoutInvalid{"duplicate_slot_records"}
	}
	if !layoutSubset(treeIDs, recordIDs) {
		return &layoutInvalid{"missing_slot_records"}
	}
	if !layoutSubset(recordIDs, treeIDs) {
		return &layoutInvalid{"extra_slot_records"}
	}
	if s.SelectedSlotID != nil && !slices.Contains(treeIDs, *s.SelectedSlotID) {
		return &layoutInvalid{"selected_slot_missing"}
	}
	if !s.Root.allRatios(func(r float64) bool { return !math.IsNaN(r) && !math.IsInf(r, 0) }) {
		return &layoutInvalid{"non_finite_ratio"}
	}
	if !s.Root.allRatios(func(r float64) bool { return r > 0 && r < 1 }) {
		return &layoutInvalid{"out_of_range_ratio"}
	}
	var slotContent []string
	for _, slot := range s.SlotRecords {
		if len(slot.ContentIDs) == 0 {
			return &layoutInvalid{"empty_slot_content"}
		}
		slotContent = append(slotContent, slot.ContentIDs...)
	}
	if layoutHasDuplicates(slotContent) {
		return &layoutInvalid{"duplicate_content_ids"}
	}
	if len(contentIDs) > 0 && !layoutSubset(slotContent, contentIDs) {
		return &layoutInvalid{"missing_content_records"}
	}
	for _, slot := range s.SlotRecords {
		if slot.SelectedContentID != nil && !slices.Contains(slot.ContentIDs, *slot.SelectedContentID) {
			return &layoutInvalid{"selected_content_missing"}
		}
	}
	return nil
}

// leafSlotIDs appends the leaf slot ids in tree order, first subtree before second.
func (n layoutNode) leafSlotIDs(ids []string) []string {
	if n.Branch == nil {
		if n.Kind == layoutKindLeaf {
			ids = append(ids, n.SlotID)
		}
		return ids
	}
	return n.Branch.Second.leafSlotIDs(n.Branch.First.leafSlotIDs(ids))
}

func (n layoutNode) allRatios(ok func(float64) bool) bool {
	if n.Branch == nil {
		return true
	}
	return ok(n.Branch.Ratio) && n.Branch.First.allRatios(ok) && n.Branch.Second.allRatios(ok)
}

func layoutSubset(ids, of []string) bool {
	for _, id := range ids {
		if !slices.Contains(of, id) {
			return false
		}
	}
	return true
}

func layoutHasDuplicates(ids []string) bool {
	seen := make(map[string]struct{}, len(ids))
	for _, id := range ids {
		if _, dup := seen[id]; dup {
			return true
		}
		seen[id] = struct{}{}
	}
	return false
}
