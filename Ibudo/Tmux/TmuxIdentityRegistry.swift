import Foundation
import IbudoCore

enum TmuxIdentityRecordResult: Equatable {
  case accepted(mutated: Bool)
  case instanceMismatch

  var isAccepted: Bool {
    switch self {
    case .accepted:
      true
    case .instanceMismatch:
      false
    }
  }

  var didMutate: Bool {
    switch self {
    case .accepted(let mutated):
      mutated
    case .instanceMismatch:
      false
    }
  }
}

@MainActor
final class TmuxIdentityRegistry {
  private struct Entry: Equatable {
    var identity: TmuxTerminalIdentityHint
    var instanceID: String
  }

  private var entriesByPaneID: [PaneContentID: Entry] = [:]
  private(set) var generation: UInt64 = 0

  func register(_ identity: TmuxTerminalIdentityHint, instanceID: String)
    -> TmuxIdentityRecordResult
  {
    set(identity, instanceID: instanceID, replacingInstance: false)
  }

  func update(_ identity: TmuxTerminalIdentityHint, instanceID: String) -> TmuxIdentityRecordResult
  {
    set(identity, instanceID: instanceID, replacingInstance: true)
  }

  func heartbeat(instanceID: String, observedAt: Date, for paneID: PaneContentID) {
    guard var entry = entriesByPaneID[paneID], entry.instanceID == instanceID else {
      return
    }
    entry.identity.observedAt = observedAt
    entriesByPaneID[paneID] = entry
  }

  func unregister(instanceID: String, for paneID: PaneContentID) {
    guard entriesByPaneID[paneID]?.instanceID == instanceID else {
      return
    }
    entriesByPaneID[paneID] = nil
    generation &+= 1
  }

  func removeIdentity(for paneID: PaneContentID) {
    guard entriesByPaneID[paneID] != nil else {
      return
    }
    entriesByPaneID[paneID] = nil
    generation &+= 1
  }

  func identityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    entriesByPaneID[paneID]?.identity
  }

  func hasMatchingInstance(_ instanceID: String, for paneID: PaneContentID) -> Bool {
    entriesByPaneID[paneID]?.instanceID == instanceID
  }

  private func set(
    _ identity: TmuxTerminalIdentityHint,
    instanceID: String,
    replacingInstance: Bool
  ) -> TmuxIdentityRecordResult {
    let entry = Entry(identity: identity, instanceID: instanceID)
    if var current = entriesByPaneID[identity.paneContentID] {
      guard replacingInstance || current.instanceID == instanceID else {
        return .instanceMismatch
      }
      var normalizedCurrent = current
      normalizedCurrent.identity.observedAt = identity.observedAt
      if normalizedCurrent == entry {
        current.identity.observedAt = identity.observedAt
        entriesByPaneID[identity.paneContentID] = current
        return .accepted(mutated: false)
      }
    }
    entriesByPaneID[identity.paneContentID] = entry
    generation &+= 1
    return .accepted(mutated: true)
  }
}
