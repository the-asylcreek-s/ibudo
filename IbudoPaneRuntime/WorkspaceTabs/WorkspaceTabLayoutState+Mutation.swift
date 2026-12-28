import Foundation
import IbudoCore

extension WorkspaceTabLayoutState {
  var selectedPaneContentID: PaneContentID? {
    guard let selectedSlotID,
      let selectedSlot = slotRecords.first(where: { $0.id == selectedSlotID }),
      let selectedContentID = selectedSlot.selectedContentID,
      selectedSlot.contentIDs.contains(selectedContentID)
    else {
      return nil
    }
    return selectedContentID
  }

  func sharesSlot(_ paneID: PaneContentID, _ otherPaneID: PaneContentID) -> Bool {
    slotRecords.contains {
      $0.contentIDs.contains(paneID) && $0.contentIDs.contains(otherPaneID)
    }
  }

  mutating func selectContent(_ paneID: PaneContentID, now: Date) -> Bool {
    guard let slotIndex = slotRecords.firstIndex(where: { $0.contentIDs.contains(paneID) }) else {
      return false
    }
    guard
      selectedSlotID != slotRecords[slotIndex].id
        || slotRecords[slotIndex].selectedContentID != paneID
    else {
      return false
    }

    selectedSlotID = slotRecords[slotIndex].id
    slotRecords[slotIndex].selectedContentID = paneID
    slotRecords[slotIndex].updatedAt = now
    return true
  }

  mutating func appendContent(_ paneID: PaneContentID, now: Date) {
    let targetSlotID = selectedSlotID ?? root.firstLeafSlotID
    guard let slotIndex = slotRecords.firstIndex(where: { $0.id == targetSlotID }) else {
      return
    }

    slotRecords[slotIndex].contentIDs.append(paneID)
    slotRecords[slotIndex].selectedContentID = paneID
    slotRecords[slotIndex].updatedAt = now
    selectedSlotID = targetSlotID
  }

  mutating func removeContent(_ paneID: PaneContentID, now: Date) {
    var emptiedSlotIDs: [PaneSlotID] = []
    slotRecords = slotRecords.compactMap { slot in
      var slot = slot
      slot.contentIDs.removeAll { $0 == paneID }
      if slot.selectedContentID == paneID {
        slot.selectedContentID = slot.contentIDs.first
      }
      slot.updatedAt = now
      if slot.contentIDs.isEmpty {
        emptiedSlotIDs.append(slot.id)
        return nil
      }
      return slot
    }
    removeEmptySlots(Set(emptiedSlotIDs))
  }

  mutating func replaceContent(
    _ oldPaneID: PaneContentID, with newPaneID: PaneContentID, now: Date
  ) {
    slotRecords = slotRecords.map { slot in
      var slot = slot
      slot.contentIDs = slot.contentIDs.map { $0 == oldPaneID ? newPaneID : $0 }
      if slot.selectedContentID == oldPaneID {
        slot.selectedContentID = newPaneID
      }
      slot.updatedAt = now
      return slot
    }
  }

  mutating func moveContent(
    _ paneID: PaneContentID, to targetSlotID: PaneSlotID, now: Date
  ) {
    var emptiedSlotIDs: [PaneSlotID] = []
    slotRecords = slotRecords.compactMap { slot in
      var slot = slot
      slot.contentIDs.removeAll { $0 == paneID }
      if slot.selectedContentID == paneID {
        slot.selectedContentID = slot.contentIDs.first
      }
      if slot.id == targetSlotID {
        slot.contentIDs.append(paneID)
        slot.selectedContentID = paneID
      }
      slot.updatedAt = now
      if slot.contentIDs.isEmpty {
        emptiedSlotIDs.append(slot.id)
        return nil
      }
      return slot
    }
    selectedSlotID = targetSlotID
    removeEmptySlots(Set(emptiedSlotIDs))
  }

  mutating func removeEmptySlots(_ slotIDs: Set<PaneSlotID>) {
    guard !slotIDs.isEmpty else {
      return
    }
    if let collapsed = root.removingLeaves(slotIDs) {
      root = collapsed
    }
    if let selectedSlotID, slotIDs.contains(selectedSlotID) {
      self.selectedSlotID = root.firstLeafSlotID
    }
  }
}

extension SerializedSplitLayoutNode {
  func removingLeaves(_ slotIDs: Set<PaneSlotID>) -> SerializedSplitLayoutNode? {
    switch self {
    case .leaf(let slotID):
      return slotIDs.contains(slotID) ? nil : self
    case .split(let branch):
      let first = branch.first.removingLeaves(slotIDs)
      let second = branch.second.removingLeaves(slotIDs)
      switch (first, second) {
      case (let first?, let second?):
        return .split(
          SerializedSplitLayoutBranch(
            id: branch.id,
            axis: branch.axis,
            ratio: branch.ratio,
            first: first,
            second: second
          )
        )
      case (let first?, nil):
        return first
      case (nil, let second?):
        return second
      case (nil, nil):
        return nil
      }
    }
  }
}
