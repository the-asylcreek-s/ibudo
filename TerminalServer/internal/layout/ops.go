package layout

import (
	"errors"
	"fmt"
	"math"
	"slices"
	"time"
)

// Operations on State. The caller mints every id and passes now, and validates the result.
// Each operation works on a copy and commits it only on success, so an error leaves the state
// unchanged. updatedAt is stamped only on slots an operation changes.

// End as an index means "append".
const End = math.MaxInt

var (
	ErrSlotNotFound             = errors.New("layout slot not found")
	errLayoutPaneNotFound       = errors.New("layout pane not found")
	errLayoutPaneExists         = errors.New("layout pane already exists")
	errLayoutSlotExists         = errors.New("layout slot already exists")
	errLayoutBranchExists       = errors.New("layout branch already exists")
	ErrBranchNotFound           = errors.New("layout branch not found")
	errLayoutLastPane           = errors.New("layout would lose its last pane")
	errLayoutEmptiesSplitTarget = errors.New("layout split would empty its target slot")
	errLayoutRatioNotFinite     = errors.New("layout ratio is not finite")
)

// Split names a split. TargetSlotID is divided; NewSlotID holds the pane and sits second
// unless NewFirst. Axis "horizontal" puts the slots side by side, "vertical" stacks them.
type Split struct {
	TargetSlotID, NewSlotID, BranchID, PaneID, Axis string
	NewFirst                                        bool
}

func Timestamp(now time.Time) string {
	return now.UTC().Truncate(time.Second).Format("2006-01-02T15:04:05Z")
}

func (s *State) AppendPane(slotID, paneID string, now time.Time) error {
	return s.transact(func(next *State) error {
		slot := next.Slot(slotID)
		if slot == nil {
			return ErrSlotNotFound
		}
		if next.SlotHolding(paneID) != nil {
			return errLayoutPaneExists
		}
		slot.ContentIDs = append(slot.ContentIDs, paneID)
		slot.UpdatedAt = Timestamp(now)
		return nil
	})
}

// InsertPaneAfter puts paneID right after afterID in the slot holding afterID.
// The slot's selection is unchanged.
func (s *State) InsertPaneAfter(afterID, paneID string, now time.Time) error {
	return s.transact(func(next *State) error {
		slot := next.SlotHolding(afterID)
		if slot == nil {
			return errLayoutPaneNotFound
		}
		if next.SlotHolding(paneID) != nil {
			return errLayoutPaneExists
		}
		slot.ContentIDs = slices.Insert(slot.ContentIDs, slices.Index(slot.ContentIDs, afterID)+1, paneID)
		slot.UpdatedAt = Timestamp(now)
		return nil
	})
}

func (s *State) RemovePane(paneID string, now time.Time) error {
	return s.transact(func(next *State) error {
		slot := next.SlotHolding(paneID)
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
func (s *State) ReplacePane(oldID, newID string, now time.Time) error {
	return s.transact(func(next *State) error {
		slot := next.SlotHolding(oldID)
		if slot == nil {
			return errLayoutPaneNotFound
		}
		if next.SlotHolding(newID) != nil {
			return errLayoutPaneExists
		}
		slot.ContentIDs[slices.Index(slot.ContentIDs, oldID)] = newID
		if slot.SelectedContentID != nil && *slot.SelectedContentID == oldID {
			slot.SelectedContentID = &newID
		}
		slot.UpdatedAt = Timestamp(now)
		return nil
	})
}

// movePane moves a pane to targetSlotID at index (clamped to the slot's length; End
// appends). Within one slot it is a reorder.
func (s *State) MovePane(paneID, targetSlotID string, index int, now time.Time) error {
	return s.transact(func(next *State) error {
		source := next.SlotHolding(paneID)
		if source == nil {
			return errLayoutPaneNotFound
		}
		target := next.Slot(targetSlotID)
		if target == nil {
			return ErrSlotNotFound
		}
		if source == target {
			_, err := next.reorder(paneID, index, now)
			return err
		}
		next.takePane(source, paneID, now) // may remove the source record and move the others
		target = next.Slot(targetSlotID)
		at := max(0, min(index, len(target.ContentIDs)))
		target.ContentIDs = slices.Insert(target.ContentIDs, at, paneID)
		target.UpdatedAt = Timestamp(now)
		return nil
	})
}

// reorderPane moves a pane within its slot to a drop position (clamped to the slot's length),
// as Swift's PaneSlotRecord.reorderContent does. Dropping next to itself changes nothing.
func (s *State) ReorderPane(paneID string, index int, now time.Time) (changed bool, err error) {
	err = s.transact(func(next *State) (err error) {
		changed, err = next.reorder(paneID, index, now)
		return err
	})
	return changed, err
}

func (s *State) reorder(paneID string, index int, now time.Time) (bool, error) {
	slot := s.SlotHolding(paneID)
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
	slot.UpdatedAt = Timestamp(now)
	return true, nil
}

// splitSlot divides a slot and gives the new slot one new pane.
func (s *State) SplitSlot(sp Split, now time.Time) error {
	return s.transact(func(next *State) error {
		if next.SlotHolding(sp.PaneID) != nil {
			return errLayoutPaneExists
		}
		return next.split(sp, now)
	})
}

// splitSlotWithPane divides a slot and moves an existing pane into the new slot. A source slot
// the move empties is removed.
func (s *State) SplitSlotWithPane(sp Split, now time.Time) error {
	return s.transact(func(next *State) error {
		source := next.SlotHolding(sp.PaneID)
		if source == nil {
			return errLayoutPaneNotFound
		}
		if source.ID == sp.TargetSlotID && len(source.ContentIDs) == 1 {
			return errLayoutEmptiesSplitTarget
		}
		if next.Slot(sp.TargetSlotID) == nil {
			return ErrSlotNotFound
		}
		next.takePane(source, sp.PaneID, now)
		return next.split(sp, now)
	})
}

func (s *State) split(sp Split, now time.Time) error {
	if sp.Axis != AxisHorizontal && sp.Axis != AxisVertical {
		return fmt.Errorf("layout axis %q is not horizontal or vertical", sp.Axis)
	}
	if s.Slot(sp.TargetSlotID) == nil {
		return ErrSlotNotFound
	}
	if s.Slot(sp.NewSlotID) != nil {
		return errLayoutSlotExists
	}
	if s.Root.branch(sp.BranchID) != nil {
		return errLayoutBranchExists
	}
	existing := Node{Kind: KindLeaf, SlotID: sp.TargetSlotID}
	added := Node{Kind: KindLeaf, SlotID: sp.NewSlotID}
	first, second := existing, added
	if sp.NewFirst {
		first, second = added, existing
	}
	replacement := Node{Kind: KindSplit, Branch: &Branch{
		Axis: sp.Axis, First: first, ID: sp.BranchID, Ratio: 0.5, Second: second,
	}}
	if !s.Root.replaceLeaf(sp.TargetSlotID, replacement) {
		return ErrSlotNotFound
	}
	stamp := Timestamp(now)
	s.SlotRecords = append(s.SlotRecords, Slot{
		ContentIDs: []string{sp.PaneID}, CreatedAt: stamp, ID: sp.NewSlotID, UpdatedAt: stamp,
	})
	return nil
}

// setRatio sets a branch's ratio.
func (s *State) SetRatio(branchID string, ratio float64) error {
	if math.IsNaN(ratio) || math.IsInf(ratio, 0) {
		return errLayoutRatioNotFinite
	}
	return s.transact(func(next *State) error {
		branch := next.Root.branch(branchID)
		if branch == nil {
			return ErrBranchNotFound
		}
		branch.Ratio = ratio
		return nil
	})
}

// transact runs fn on a copy and commits it only when fn succeeds.
func (s *State) transact(fn func(next *State) error) error {
	next := s.clone()
	if err := fn(&next); err != nil {
		return err
	}
	*s = next
	return nil
}

func (s *State) clone() State {
	c := *s
	c.Root = s.Root.clone()
	c.SlotRecords = make([]Slot, len(s.SlotRecords))
	for i, slot := range s.SlotRecords {
		slot.ContentIDs = slices.Clone(slot.ContentIDs)
		c.SlotRecords[i] = slot
	}
	return c
}

func (n Node) clone() Node {
	if n.Branch != nil {
		b := *n.Branch
		b.First, b.Second = b.First.clone(), b.Second.clone()
		n.Branch = &b
	}
	return n
}

func (s *State) Slot(id string) *Slot {
	for i := range s.SlotRecords {
		if s.SlotRecords[i].ID == id {
			return &s.SlotRecords[i]
		}
	}
	return nil
}

func (s *State) SlotHolding(paneID string) *Slot {
	for i := range s.SlotRecords {
		if slices.Contains(s.SlotRecords[i].ContentIDs, paneID) {
			return &s.SlotRecords[i]
		}
	}
	return nil
}

// takePane removes a pane from its slot. A slot left empty is removed and its sibling takes the
// parent split's place. A selection that would dangle is cleared.
func (s *State) takePane(slot *Slot, paneID string, now time.Time) {
	at := slices.Index(slot.ContentIDs, paneID)
	slot.ContentIDs = slices.Delete(slot.ContentIDs, at, at+1)
	if slot.SelectedContentID != nil && *slot.SelectedContentID == paneID {
		slot.SelectedContentID = nil
	}
	if len(slot.ContentIDs) > 0 {
		slot.UpdatedAt = Timestamp(now)
		return
	}
	slotID := slot.ID
	s.SlotRecords = slices.DeleteFunc(s.SlotRecords, func(r Slot) bool { return r.ID == slotID })
	s.Root.removeLeaf(slotID)
	if s.SelectedSlotID != nil && *s.SelectedSlotID == slotID {
		s.SelectedSlotID = nil
	}
}

// removeLeaf drops a leaf; its sibling replaces the parent split, so the parent's id and ratio
// vanish. The caller guarantees the leaf is not the whole tree.
func (n *Node) removeLeaf(slotID string) bool {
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

func (n *Node) replaceLeaf(slotID string, with Node) bool {
	if n.isLeaf(slotID) {
		*n = with
		return true
	}
	if n.Branch == nil {
		return false
	}
	return n.Branch.First.replaceLeaf(slotID, with) || n.Branch.Second.replaceLeaf(slotID, with)
}

func (n Node) isLeaf(slotID string) bool {
	return n.Branch == nil && n.Kind == KindLeaf && n.SlotID == slotID
}

func (n *Node) branch(id string) *Branch {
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
