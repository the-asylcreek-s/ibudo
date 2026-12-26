import Foundation
import IbudoCore

final class GitPanelSectionProjectionCache {
  private var files: [GitChangedFile]?
  private var pending: [String: GitPanelPendingRowOperation] = [:]
  private var cachedSections: [GitPanelSection] = []
  private(set) var missCount = 0

  func model(
    state: GitFocusedRepoPanelState,
    transient: GitPanelTransientState
  ) -> GitPanelModel {
    GitPanelModel(state: state, transient: transient, sectionCache: self)
  }

  func sections(
    files: [GitChangedFile],
    pending: [String: GitPanelPendingRowOperation]
  ) -> [GitPanelSection] {
    guard self.files != files || self.pending != pending else {
      return cachedSections
    }
    let sections = GitPanelModel.sections(for: files, pending: pending)
    self.files = files
    self.pending = pending
    cachedSections = sections
    missCount += 1
    return sections
  }

  // The panel redraws every 30 seconds to move its ages, so `now` is bucketed to that.
  private struct HistoryKey: Equatable {
    var entries: [GitHistoryEntry]
    var targetIDs: [String]
    var ageStep: Int
  }
  private struct StashKey: Equatable {
    var entries: [GitStashEntry]
    var targetIDs: [String]
    var mutationsEnabled: Bool
    var ageStep: Int
  }
  private var historyKey: HistoryKey?
  private var cachedHistoryRows: [GitPanelHistoryRow] = []
  private var stashKey: StashKey?
  private var cachedStashRows: [GitPanelStashRow] = []
  private var stashAvailability: [GitStashCreateTarget: GitStashCreateTargetAvailability]?
  private var cachedCreateStashOptions: [GitPanelStashCreateOption] = []

  private static func ageStep(_ date: Date) -> Int {
    Int(date.timeIntervalSinceReferenceDate / 30)
  }

  func historyRows(
    for entries: [GitHistoryEntry],
    targetIDs: [String],
    now: Date
  ) -> [GitPanelHistoryRow] {
    let key = HistoryKey(entries: entries, targetIDs: targetIDs, ageStep: Self.ageStep(now))
    if key != historyKey {
      cachedHistoryRows = GitPanelModel.historyRows(for: entries, targetIDs: targetIDs, now: now)
      historyKey = key
    }
    return cachedHistoryRows
  }

  func stashRows(
    for entries: [GitStashEntry],
    targetIDs: [String],
    mutationsEnabled: Bool,
    now: Date
  ) -> [GitPanelStashRow] {
    let key = StashKey(
      entries: entries, targetIDs: targetIDs, mutationsEnabled: mutationsEnabled,
      ageStep: Self.ageStep(now))
    if key != stashKey {
      cachedStashRows = GitPanelModel.stashRows(
        for: entries, targetIDs: targetIDs, mutationsEnabled: mutationsEnabled, now: now)
      stashKey = key
    }
    return cachedStashRows
  }

  func createStashOptions(
    availability: [GitStashCreateTarget: GitStashCreateTargetAvailability]
  ) -> [GitPanelStashCreateOption] {
    if availability != stashAvailability {
      cachedCreateStashOptions = GitPanelModel.createStashOptions(availability: availability)
      stashAvailability = availability
    }
    return cachedCreateStashOptions
  }
}
