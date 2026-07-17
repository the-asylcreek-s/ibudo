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

  func adjacentPaneID(
    to paneID: String,
    direction: ToolPaneNavigationDirection
  ) -> String? {
    guard let source = activeWindowPanes.first(where: { $0.id == paneID }) else {
      return nil
    }
    return
      activeWindowPanes
      .filter { $0.id != paneID && source.isAdjacent(to: $0, direction: direction) }
      .sorted {
        source.adjacencySortKey(for: $0, direction: direction)
          < source.adjacencySortKey(for: $1, direction: direction)
      }
      .first?.id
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

extension TmuxActiveWindowPaneSnapshot {
  fileprivate var right: Int {
    left + width
  }

  fileprivate var bottom: Int {
    top + height
  }

  fileprivate func isAdjacent(
    to candidate: TmuxActiveWindowPaneSnapshot,
    direction: ToolPaneNavigationDirection
  ) -> Bool {
    switch direction {
    case .left:
      candidate.right <= left && verticalRangeOverlaps(candidate)
    case .right:
      candidate.left >= right && verticalRangeOverlaps(candidate)
    case .up:
      candidate.bottom <= top && horizontalRangeOverlaps(candidate)
    case .down:
      candidate.top >= bottom && horizontalRangeOverlaps(candidate)
    }
  }

  private func verticalRangeOverlaps(_ candidate: TmuxActiveWindowPaneSnapshot) -> Bool {
    top < candidate.bottom && candidate.top < bottom
  }

  private func horizontalRangeOverlaps(_ candidate: TmuxActiveWindowPaneSnapshot) -> Bool {
    left < candidate.right && candidate.left < right
  }

  fileprivate func adjacencySortKey(
    for candidate: TmuxActiveWindowPaneSnapshot,
    direction: ToolPaneNavigationDirection
  ) -> TmuxPaneAdjacencySortKey {
    let distance: Int
    let overlap: Int
    switch direction {
    case .left:
      distance = left - candidate.right
      overlap = min(bottom, candidate.bottom) - max(top, candidate.top)
    case .right:
      distance = candidate.left - right
      overlap = min(bottom, candidate.bottom) - max(top, candidate.top)
    case .up:
      distance = top - candidate.bottom
      overlap = min(right, candidate.right) - max(left, candidate.left)
    case .down:
      distance = candidate.top - bottom
      overlap = min(right, candidate.right) - max(left, candidate.left)
    }
    return TmuxPaneAdjacencySortKey(distance: distance, overlap: -overlap, id: candidate.id)
  }
}

private struct TmuxPaneAdjacencySortKey: Comparable {
  let distance: Int
  let overlap: Int
  let id: String

  static func < (lhs: TmuxPaneAdjacencySortKey, rhs: TmuxPaneAdjacencySortKey) -> Bool {
    if lhs.distance != rhs.distance {
      return lhs.distance < rhs.distance
    }
    if lhs.overlap != rhs.overlap {
      return lhs.overlap < rhs.overlap
    }
    return lhs.id < rhs.id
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
