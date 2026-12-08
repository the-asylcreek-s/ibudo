package server

import "ibudo-terminal-server/internal/layout"

const layoutTestOldStamp = "2027-01-15T08:10:00Z"

func layoutTestLeaf(id string) layout.Node { return layout.Node{Kind: layout.KindLeaf, SlotID: id} }

func layoutTestSplitNode(id, axis string, ratio float64, first, second layout.Node) layout.Node {
	return layout.Node{Kind: layout.KindSplit, Branch: &layout.Branch{
		Axis: axis, First: first, ID: id, Ratio: ratio, Second: second,
	}}
}

func layoutTestSlot(id string, panes ...string) layout.Slot {
	return layout.Slot{
		ContentIDs: panes, CreatedAt: "2027-01-15T08:00:00Z", ID: id, UpdatedAt: layoutTestOldStamp,
	}
}
