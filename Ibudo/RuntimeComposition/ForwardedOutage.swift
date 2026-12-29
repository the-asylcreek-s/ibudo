import Foundation
import IbudoCore
import Observation

/// What is out of reach in another Mac's workspace, once that has lasted long enough to say so.
@MainActor
@Observable
final class ForwardedOutage {
  static var delayForTesting: Duration?

  private struct Extent: Equatable {
    var server = false
    /// On a link that went silent, terminals notice before the server does.
    var terminals: Set<PaneContentID> = []
    var isEmpty: Bool { !server && terminals.isEmpty }
  }

  @ObservationIgnored private var current = Extent()
  private var shown = Extent()
  @ObservationIgnored private var delay: Task<Void, Never>?

  var isShown: Bool { !shown.isEmpty }

  func covers(_ paneID: PaneContentID) -> Bool {
    shown.server || shown.terminals.contains(paneID)
  }

  func setServerOffline(_ isOffline: Bool) {
    current.server = isOffline
    settle()
  }

  func setOfflineTerminals(_ paneIDs: Set<PaneContentID>) {
    current.terminals = paneIDs
    settle()
  }

  private func settle() {
    if current.isEmpty || isShown {
      delay?.cancel()
      delay = nil
      if shown != current { shown = current }
    } else if delay == nil {
      // A settled connection is back about a second after a short drop.
      delay = Task { [weak self] in
        try? await Task.sleep(for: Self.delayForTesting ?? .seconds(2))
        guard !Task.isCancelled, let self else { return }
        delay = nil
        shown = current
      }
    }
  }
}
