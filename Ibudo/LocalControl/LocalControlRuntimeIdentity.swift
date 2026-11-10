import Foundation
import IbudoCore
import IbudoPaneRuntime

@MainActor
final class LocalControlRuntimeIdentity {
  /// Shells send this back to prove they belong to the app. Once the terminal server runs, it is
  /// the server's ID, which the server gives its shells, so it survives app relaunches.
  private(set) var appBootID: String
  let instanceID: String
  private let nowProvider: () -> Date
  private(set) var contextGeneration: Int
  private var recentFocusObservations: [PaneContentID: LocalControlFocusObservation] = [:]

  init(
    appBootID: String = UUID().uuidString,
    instanceID: String = UUID().uuidString,
    // A millisecond clock, so a relaunch does not reissue generations an earlier launch gave out under the same server ID.
    contextGeneration: Int = Int(Date().timeIntervalSince1970 * 1000),
    now: @escaping () -> Date = Date.init
  ) {
    self.appBootID = appBootID
    self.instanceID = instanceID
    self.contextGeneration = contextGeneration
    self.nowProvider = now
  }

  func adoptServerID(_ serverID: String) {
    appBootID = serverID
  }

  func advanceContextGeneration() {
    contextGeneration += 1
  }

  func recordContextMutation(
    from workspaceStore: WorkspaceStore,
    additionalFocusedPaneID: PaneContentID? = nil
  ) {
    advanceContextGeneration()
    guard let workspace = workspaceStore.selectedWorkspace,
      let tab = workspace.tabStore.selectedTab
    else {
      return
    }
    let validPaneIDs = Set(tab.paneContents.map(\.id))
    [additionalFocusedPaneID, tab.focusState.selectedPaneContentID]
      .compactMap { $0 }
      .filter { validPaneIDs.contains($0) }
      .reduce(into: [PaneContentID]()) { paneIDs, paneID in
        if !paneIDs.contains(paneID) {
          paneIDs.append(paneID)
        }
      }
      .forEach { paneID in
        recordFocusObservation(
          paneID: paneID,
          workspaceTabID: tab.id,
          workspaceID: workspace.id
        )
      }
  }

  func recordCurrentFocusObservation(from workspaceStore: WorkspaceStore) {
    guard let workspace = workspaceStore.selectedWorkspace,
      let tab = workspace.tabStore.selectedTab,
      let paneID = tab.focusState.selectedPaneContentID
    else {
      return
    }
    recordFocusObservation(
      paneID: paneID,
      workspaceTabID: tab.id,
      workspaceID: workspace.id
    )
  }

  func recordFocusObservation(
    paneID: PaneContentID,
    workspaceTabID: WorkspaceTabID,
    workspaceID: WorkspaceID,
    at observedAt: Date? = nil
  ) {
    recentFocusObservations[paneID] = LocalControlFocusObservation(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      observedAt: observedAt ?? nowProvider()
    )
  }

  func focusObservation(for paneID: PaneContentID) -> LocalControlFocusObservation? {
    recentFocusObservations[paneID]
  }

  func now() -> Date {
    nowProvider()
  }
}

struct LocalControlFocusObservation: Equatable, Sendable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let paneID: PaneContentID
  let observedAt: Date
}
