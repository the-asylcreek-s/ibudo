package main

import (
	"errors"
	"fmt"
	"math"
	"slices"
	"time"
)

// Operations on layoutState. The caller mints every id and passes now, and validates the result.
// Each operation works on a copy and commits it only on success, so an error leaves the state
// unchanged. updatedAt is stamped only on slots an operation changes.

const (
	// layoutEnd as an index means "append".
	layoutEnd = math.MaxInt

	layoutRatioMin = 0.1
	layoutRatioMax = 0.9
)

var (
	errLayoutSlotNotFound       = errors.New("layout slot not found")
	errLayoutPaneNotFound       = errors.New("layout pane not found")
	errLayoutPaneExists         = errors.New("layout pane already exists")
	errLayoutSlotExists         = errors.New("layout slot already exists")
	errLayoutBranchExists       = errors.New("layout branch already exists")
	errLayoutBranchNotFound     = errors.New("layout branch not found")
	errLayoutLastPane           = errors.New("layout would lose its last pane")
	errLayoutEmptiesSplitTarget = errors.New("layout split would empty its target slot")
	errLayoutRatioNotFinite     = errors.New("layout ratio is not finite")
)

// layoutSplit names a split. TargetSlotID is divided; NewSlotID holds the pane and sits second
// unless NewFirst. Axis "horizontal" puts the slots side by side, "vertical" stacks them.
type layoutSplit struct {
	TargetSlotID, NewSlotID, BranchID, PaneID, Axis string
	NewFirst                                        bool
}

func layoutTimestamp(now time.Time) string {
	return now.UTC().Truncate(time.Second).Format("2006-01-02T15:04:05Z")
}

func (s *layoutState) appendPane(slotID, paneID string, now time.Time) error {
	return s.transact(func(next *layoutState) error {
		slot := next.slot(slotID)
		if slot == nil {
			return errLayoutSlotNotFound
		}
		if next.slotHolding(paneID) != nil {
			return errLayoutPaneExists
		}
		slot.ContentIDs = append(slot.ContentIDs, paneID)
		slot.UpdatedAt = layoutTimestamp(now)
		return nil
	})
}

func (s *layoutState) removePane(paneID string, now time.Time) error {
	return s.transact(func(next *layoutState) error {
		slot := next.slotHolding(paneID)
		if slot == nil {
			return errLayoutPaneNotFound
		}
		if len(slot.ContentIDs) == 1 && next.Root.Branch == nil {
			return errLayoutLastPane
		}
		next.takePane(slot, paneID, now)
		return nil
	})
}

// replacePane swaps a pane's id for a new one in place: the slot, its index in
// the slot and a selection on the pane are kept.
func (s *layoutState) replacePane(oldID, newID string, now time.Time) error {
	return s.transact(func(next *layoutState) error {
		slot := next.slotHolding(oldID)
		if slot == nil {
			return errLayoutPaneNotFound
		}
		if next.slotHolding(newID) != nil {
			return errLayoutPaneExists
		}
		slot.ContentIDs[slices.Index(slot.ContentIDs, oldID)] = newID
		if slot.SelectedContentID != nil && *slot.SelectedContentID == oldID {
			slot.SelectedContentID = &newID
		}
		slot.UpdatedAt = layoutTimestamp(now)
		return nil
	})
}

// movePane moves a pane to targetSlotID at index (clamped to the slot's length; layoutEnd
// appends). Within one slot it is a reorder.
func (s *layoutState) movePane(paneID, targetSlotID string, index int, now time.Time) error {
	return s.transact(func(next *layoutState) error {
		source := next.slotHolding(paneID)
		if source == nil {
			return errLayoutPaneNotFound
		}
		target := next.slot(targetSlotID)
		if target == nil {
			return errLayoutSlotNotFound
		}
		if source == target {
			_, err := next.reorder(paneID, index, now)
			return err
		}
		next.takePane(source, paneID, now) // may remove the source record and move the others
		target = next.slot(targetSlotID)
		at := max(0, min(index, len(target.ContentIDs)))
		target.ContentIDs = slices.Insert(target.ContentIDs, at, paneID)
		target.UpdatedAt = layoutTimestamp(now)
		return nil
	})
}

// reorderPane moves a pane within its slot to a drop position (clamped to the slot's length),
// as Swift's PaneSlotRecord.reorderContent does. Dropping next to itself changes nothing.
func (s *layoutState) reorderPane(paneID string, index int, now time.Time) (changed bool, err error) {
	err = s.transact(func(next *layoutState) (err error) {
		changed, err = next.reorder(paneID, index, now)
		return err
	})
	return changed, err
}

func (s *layoutState) reorder(paneID string, index int, now time.Time) (bool, error) {
	slot := s.slotHolding(paneID)
	if slot == nil {
		return false, errLayoutPaneNotFound
	}
	src := slices.Index(slot.ContentIDs, paneID)
	idx := max(0, min(index, len(slot.ContentIDs)))
	if idx == src || idx == src+1 {
		return false, nil
	}
	slot.ContentIDs = slices.Delete(slot.ContentIDs, src, src+1)
	if idx > src {
		idx--
	}
	slot.ContentIDs = slices.Insert(slot.ContentIDs, idx, paneID)
	slot.UpdatedAt = layoutTimestamp(now)
	return true, nil
}

// splitSlot divides a slot and gives the new slot one new pane.
func (s *layoutState) splitSlot(sp layoutSplit, now time.Time) error {
	return s.transact(func(next *layoutState) error {
		if next.slotHolding(sp.PaneID) != nil {
			return errLayoutPaneExists
		}
		return next.split(sp, now)
	})
}

// splitSlotWithPane divides a slot and moves an existing pane into the new slot. A source slot
// the move empties is removed.
func (s *layoutState) splitSlotWithPane(sp layoutSplit, now time.Time) error {
	return s.transact(func(next *layoutState) error {
		source := next.slotHolding(sp.PaneID)
		if source == nil {
			return errLayoutPaneNotFound
		}
		if source.ID == sp.TargetSlotID && len(source.ContentIDs) == 1 {
			return errLayoutEmptiesSplitTarget
		}
		if next.slot(sp.TargetSlotID) == nil {
			return errLayoutSlotNotFound
		}
		next.takePane(source, sp.PaneID, now)
		return next.split(sp, now)
	})
}

func (s *layoutState) split(sp layoutSplit, now time.Time) error {
	if sp.Axis != layoutAxisHorizontal && sp.Axis != layoutAxisVertical {
		return fmt.Errorf("layout axis %q is not horizontal or vertical", sp.Axis)
	}
	if s.slot(sp.TargetSlotID) == nil {
		return errLayoutSlotNotFound
	}
	if s.slot(sp.NewSlotID) != nil {
		return errLayoutSlotExists
	}
	if s.Root.branch(sp.BranchID) != nil {
		return errLayoutBranchExists
	}
	existing := layoutNode{Kind: layoutKindLeaf, SlotID: sp.TargetSlotID}
	added := layoutNode{Kind: layoutKindLeaf, SlotID: sp.NewSlotID}
	first, second := existing, added
	if sp.NewFirst {
		first, second = added, existing
	}
	replacement := layoutNode{Kind: layoutKindSplit, Branch: &layoutBranch{
		Axis: sp.Axis, First: first, ID: sp.BranchID, Ratio: 0.5, Second: second,
	}}
	if !s.Root.replaceLeaf(sp.TargetSlotID, replacement) {
		return errLayoutSlotNotFound
	}
	stamp := layoutTimestamp(now)
	s.SlotRecords = append(s.SlotRecords, layoutSlot{
		ContentIDs: []string{sp.PaneID}, CreatedAt: stamp, ID: sp.NewSlotID, UpdatedAt: stamp,
	})
	return nil
}

// setRatio sets a branch's ratio, clamped to 0.1-0.9.
func (s *layoutState) setRatio(branchID string, ratio float64) error {
	if math.IsNaN(ratio) || math.IsInf(ratio, 0) {
		return errLayoutRatioNotFinite
	}
	return s.transact(func(next *layoutState) error {
		branch := next.Root.branch(branchID)
		if branch == nil {
			return errLayoutBranchNotFound
		}
		branch.Ratio = max(layoutRatioMin, min(ratio, layoutRatioMax))
		return nil
	})
}

// transact runs fn on a copy and commits it only when fn succeeds.
func (s *layoutState) transact(fn func(next *layoutState) error) error {
	next := s.clone()
	if err := fn(&next); err != nil {
		return err
	}
	*s = next
	return nil
}

func (s *layoutState) clone() layoutState {
	c := *s
	c.Root = s.Root.clone()
	c.SlotRecords = make([]layoutSlot, len(s.SlotRecords))
	for i, slot := range s.SlotRecords {
		slot.ContentIDs = slices.Clone(slot.ContentIDs)
		c.SlotRecords[i] = slot
	}
	return c
}

func (n layoutNode) clone() layoutNode {
	if n.Branch != nil {
		b := *n.Branch
		b.First, b.Second = b.First.clone(), b.Second.clone()
		n.Branch = &b
	}
	return n
}

func (s *layoutState) slot(id string) *layoutSlot {
	for i := range s.SlotRecords {
		if s.SlotRecords[i].ID == id {
			return &s.SlotRecords[i]
		}
	}
	return nil
}

func (s *layoutState) slotHolding(paneID string) *layoutSlot {
	for i := range s.SlotRecords {
		if slices.Contains(s.SlotRecords[i].ContentIDs, paneID) {
			return &s.SlotRecords[i]
		}
	}
	return nil
}

// takePane removes a pane from its slot. A slot left empty is removed and its sibling takes the
// parent split's place. A selection that would dangle is cleared.
func (s *layoutState) takePane(slot *layoutSlot, paneID string, now time.Time) {
	at := slices.Index(slot.ContentIDs, paneID)
	slot.ContentIDs = slices.Delete(slot.ContentIDs, at, at+1)
	if slot.SelectedContentID != nil && *slot.SelectedContentID == paneID {
		slot.SelectedContentID = nil
	}
	if len(slot.ContentIDs) > 0 {
		slot.UpdatedAt = layoutTimestamp(now)
		return
	}
	slotID := slot.ID
	s.SlotRecords = slices.DeleteFunc(s.SlotRecords, func(r layoutSlot) bool { return r.ID == slotID })
	s.Root.removeLeaf(slotID)
	if s.SelectedSlotID != nil && *s.SelectedSlotID == slotID {
		s.SelectedSlotID = nil
	}
}

// removeLeaf drops a leaf; its sibling replaces the parent split, so the parent's id and ratio
// vanish. The caller guarantees the leaf is not the whole tree.
func (n *layoutNode) removeLeaf(slotID string) bool {
	if n.Branch == nil {
		return false
	}
	b := n.Branch
	switch {
	case b.First.isLeaf(slotID):
		*n = b.Second
		return true
	case b.Second.isLeaf(slotID):
		*n = b.First
		return true
	}
	return b.First.removeLeaf(slotID) || b.Second.removeLeaf(slotID)
}

func (n *layoutNode) replaceLeaf(slotID string, with layoutNode) bool {
	if n.isLeaf(slotID) {
		*n = with
		return true
	}
	if n.Branch == nil {
		return false
	}
	return n.Branch.First.replaceLeaf(slotID, with) || n.Branch.Second.replaceLeaf(slotID, with)
}

func (n layoutNode) isLeaf(slotID string) bool {
	return n.Branch == nil && n.Kind == layoutKindLeaf && n.SlotID == slotID
}

func (n *layoutNode) branch(id string) *layoutBranch {
	if n.Branch == nil {
		return nil
	}
	if n.Branch.ID == id {
		return n.Branch
	}
	if found := n.Branch.First.branch(id); found != nil {
		return found
	}
	return n.Branch.Second.branch(id)
}
