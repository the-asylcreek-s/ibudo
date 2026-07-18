import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

extension TmuxTerminalContextProviderSnapshot {
  private var soleActiveWindowPaneID: String? {
    let activePaneIDs = activeWindowPanes.filter(\.isActive).map(\.id).filter { !$0.isEmpty }
    return activePaneIDs.count == 1 ? activePaneIDs[0] : nil
  }

  var navigationEffectiveActivePaneID: String? {
    if clientIdentity == nil, let soleActiveWindowPaneID {
      return soleActiveWindowPaneID
    }
    guard let activePaneID, !activePaneID.isEmpty else {
      return nil
    }
    return activePaneID
  }

  var isNavigationWindowZoomed: Bool {
    activeWindowPanes.contains { $0.isZoomed }
  }

  func normalizedNavigationProvider() -> TmuxTerminalContextProviderSnapshot {
    guard
      clientIdentity == nil,
      let soleActiveWindowPaneID,
      activePaneID != soleActiveWindowPaneID,
      let activePane = selectablePanes.first(where: { $0.id == soleActiveWindowPaneID })
    else {
      return self
    }
    var provider = self
    provider.activePaneID = activePane.id
    provider.activePaneCWD = activePane.cwd
    provider.activePaneCurrentCommand = activePane.currentCommand
    provider.activePanePID = activePane.pid
    return provider
  }

  func confirmingNavigationActivePane(
    _ paneID: String,
    observedAt: Date
  ) -> TmuxTerminalContextProviderSnapshot {
    var provider = self
    provider.activePaneID = paneID
    provider.lastSeenAt = observedAt
    provider.clientIdentity?.paneID = paneID
    provider.selectablePanes = provider.selectablePanes.map { pane in
      var pane = pane
      pane.isActive = pane.id == paneID
      return pane
    }
    provider.activeWindowPanes = provider.activeWindowPanes.map { pane in
      var pane = pane
      pane.isActive = pane.id == paneID
      return pane
    }
    if let pane = provider.selectablePanes.first(where: { $0.id == paneID }) {
      provider.activePaneCWD = pane.cwd
      provider.activePaneCurrentCommand = pane.currentCommand
      provider.activePanePID = pane.pid
    } else {
      provider.activePaneCWD = nil
      provider.activePaneCurrentCommand = nil
      provider.activePanePID = nil
    }
    return provider
  }

  func edgePaneID(for edge: ToolPaneNavigationDirection) -> String? {
    guard !activeWindowPanes.isEmpty else {
      return nil
    }
    let candidates: [TmuxActiveWindowPaneSnapshot]
    switch edge {
    case .left:
      guard let edgeCoordinate = activeWindowPanes.map(\.left).min() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.left == edgeCoordinate }
    case .right:
      guard let edgeCoordinate = activeWindowPanes.map(\.right).max() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.right == edgeCoordinate }
    case .up:
      guard let edgeCoordinate = activeWindowPanes.map(\.top).min() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.top == edgeCoordinate }
    case .down:
      guard let edgeCoordinate = activeWindowPanes.map(\.bottom).max() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.bottom == edgeCoordinate }
    }
    return candidates.count == 1 ? candidates[0].id : nil
  }
}

extension ToolPaneNavigationDirection {
  var tmuxSelectPaneFlag: String {
    switch self {
    case .left: "-L"
    case .right: "-R"
    case .up: "-U"
    case .down: "-D"
    }
  }

  var tmuxPaneAtEdgeFormat: String {
    switch self {
    case .left: "#{pane_at_left}"
    case .right: "#{pane_at_right}"
    case .up: "#{pane_at_top}"
    case .down: "#{pane_at_bottom}"
    }
  }
}

extension TmuxActiveWindowPaneSnapshot {
  fileprivate var right: Int {
    left + width
  }

  fileprivate var bottom: Int {
    top + height
  }

}

struct TmuxRuntimeServerSelector {
  let argv: [String]

  init?(provider: TmuxTerminalContextProviderSnapshot) {
    if let socketPath = provider.socketPath, !socketPath.isEmpty {
      argv = ["-S", socketPath]
      return
    }
    if let socketName = provider.socketName, !socketName.isEmpty {
      argv = ["-L", socketName]
      return
    }
    return nil
  }
}
