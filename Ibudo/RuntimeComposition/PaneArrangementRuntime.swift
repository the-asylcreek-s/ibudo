import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import os

/// What moving panes and dividers needs from the session stream. The owner Mac and a viewer build
/// it from their own stream: this Mac sends the intent, and the layout changes when the server's
/// rows arrive.
@MainActor
struct PaneArrangement {
  enum Command: Equatable, Sendable {
    case move(PaneContentID, toSlot: PaneSlotID, at: Int?)
    case reorder(PaneContentID, toIndex: Int)
    case split(PaneContentID, slot: PaneSlotID, edge: PaneSplitDropEdge)

    var paneID: PaneContentID {
      switch self {
      case .move(let pane, _, _), .reorder(let pane, _), .split(let pane, _, _): pane
      }
    }
  }

  typealias Sender = @MainActor (Command) async throws -> Void

  private static let logger = Logger(subsystem: "com.ibudo.app", category: "PaneArrangement")

  /// Nil when the session stream is not available.
  let commands: @MainActor () -> ServerSessionCommands?
  /// Called at the action. The guard it returns is asked before claiming the keyboard after the reply.
  let focusGuard: @MainActor (WorkspaceTabID) -> TerminalLinkOpener.FocusGuard
  var failed: @MainActor (PaneContentID, String) -> Void = PaneArrangement.logFailure

  /// A move has no UI to report a refusal to yet, so the reason goes to the log.
  static func logFailure(pane: PaneContentID, reason: String) {
    logger.notice(
      "pane_arrangement.failed pane=\(pane.rawValue.prefix(8), privacy: .public) reason=\(reason, privacy: .public)"
    )
  }

  /// The sender of the stream's command channel.
  func sender() -> Sender? {
    guard let commands = commands() else { return nil }
    return { command in
      switch command {
      case .move(let pane, let slot, let index):
        try await commands.movePane(paneID: pane.rawValue, toSlot: slot.rawValue, at: index)
      case .reorder(let pane, let index):
        try await commands.reorderPane(paneID: pane.rawValue, toIndex: index)
      case .split(let pane, let slot, let edge):
        try await commands.splitWithPane(paneID: pane.rawValue, slotID: slot.rawValue, edge: edge)
      }
    }
  }

  /// Sends a divider's ratio. False means the server did not take it.
  func setRatio(tab: WorkspaceTabID, branch: String, ratio: Double) async -> Bool {
    guard let commands = commands() else { return false }
    do {
      try await commands.setRatio(tabID: tab.rawValue, branchID: branch, ratio: ratio)
      return true
    } catch {
      Self.logger.notice(
        "pane_arrangement.set_ratio_failed tab=\(tab.rawValue.prefix(8), privacy: .public) reason=\(TerminalLinkOpener.reason(error), privacy: .public)"
      )
      return false
    }
  }

  /// This Mac as the server's owner: the commands go through its own session stream.
  static func owner(_ runtime: @escaping @MainActor () -> IbudoRuntime?) -> PaneArrangement {
    PaneArrangement(
      commands: {
        let runtime = runtime()
        return runtime?.sessionCommandsForTesting
          ?? runtime?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands
      },
      focusGuard: { tabID in
        runtime()?.terminalLinkFocusGuard(in: tabID) ?? { false }
      })
  }
}
