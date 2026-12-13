import Foundation
import GhosttyTerminal
import IbudoCore

/// One `ghostty_app_t` shared by every pane whose launch configuration resolves to the same source.
@MainActor
final class GhosttyPooledController {
  let controller: TerminalController
  /// The source the controller currently runs; a reload moves it.
  fileprivate(set) var source: TerminalController.ConfigSource
  fileprivate(set) var holderCount = 0
  /// The outcome of the reload already applied during this main-actor turn, and the panes it was
  /// handed to.
  fileprivate var turnReload: (source: TerminalController.ConfigSource, didApply: Bool, served: Set<PaneContentID>)?

  fileprivate init(source: TerminalController.ConfigSource) {
    self.source = source
    controller = TerminalController(configSource: source, theme: TerminalTheme())
  }
}

@MainActor
final class GhosttyControllerPool {
  private var entries: [GhosttyPooledController] = []
  private(set) var createdControllerCount = 0
  private(set) var appliedReloadCount = 0

  var liveControllerCount: Int { entries.count }

  func acquire(source: TerminalController.ConfigSource) -> GhosttyPooledController {
    if let entry = entries.first(where: { $0.source == source }) {
      entry.holderCount += 1
      return entry
    }
    let entry = GhosttyPooledController(source: source)
    createdControllerCount += 1
    entry.holderCount = 1
    entries.append(entry)
    return entry
  }

  /// Drops the last holder's controller; the Ghostty app is freed once its surfaces let go of it.
  func release(_ entry: GhosttyPooledController) {
    entry.holderCount -= 1
    guard entry.holderCount <= 0 else { return }
    entries.removeAll { $0 === entry }
  }

  /// Applies `source` to the shared controller. The panes of one reload arrive in the same
  /// main-actor turn; only the first of them reaches Ghostty, the others share its outcome.
  /// A pane asking again within the turn is a new reload.
  func reload(
    _ entry: GhosttyPooledController, to source: TerminalController.ConfigSource,
    for paneContentID: PaneContentID
  ) -> Bool {
    if var turnReload = entry.turnReload, turnReload.source == source,
      turnReload.served.insert(paneContentID).inserted
    {
      entry.turnReload = turnReload
      return turnReload.didApply
    }
    // No same-source short-circuit: imported files can change under an identical source.
    let didApply = entry.controller.updateConfigSource(source)
    appliedReloadCount += 1
    if didApply { entry.source = source }
    entry.turnReload = (source, didApply, [paneContentID])
    DispatchQueue.main.async { [weak entry] in
      MainActor.assumeIsolated { entry?.turnReload = nil }
    }
    return didApply
  }
}
