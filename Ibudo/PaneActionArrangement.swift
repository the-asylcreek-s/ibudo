import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// What a pane arrangement action asks the server for.
enum PaneArrangementKind {
  case moveToSlot
  case reorderInSlot
  case splitWithPane
  case moveAdjacent(NavigationDirection)

  var actionID: ActionID {
    switch self {
    case .moveToSlot: "pane.move_to_slot"
    case .reorderInSlot: "pane.reorder_in_slot"
    case .splitWithPane: "pane.split_with_pane"
    case .moveAdjacent(let direction):
      PaneActionHandlers.adjacentActionID(for: "pane.move", direction: direction)
    }
  }
}

/// Move, reorder and split-with-pane, from a drag, a menu, a key or local control: this Mac sends
/// the intent and the layout changes when the server's rows arrive. Nothing here edits the store.
@MainActor
extension PaneActionHandlers {
  private struct ArrangementRefused: Error { let result: ActionDispatchResult }

  private struct ArrangementRequest {
    let actionID: ActionID
    let tabID: WorkspaceTabID
    let command: PaneArrangement.Command
    let context: ActionContextSnapshot
    let send: PaneArrangement.Sender
    let mayFocus: TerminalLinkOpener.FocusGuard
    let arrangement: PaneArrangement
  }

  /// Returns once the server answered. A refusal comes back as the action's `unavailable`.
  static func arrangePane(
    _ kind: PaneArrangementKind, request: ActionRequest, target: PaneActionTarget,
    context: ActionContextSnapshot, arrangement: PaneArrangement?,
    surfaceForTab: PaneActionSurfaceLookup, claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) async -> ActionDispatchResult {
    do {
      let prepared = try prepare(kind, request, target, context, arrangement, surfaceForTab)
      do {
        try await prepared.send(prepared.command)
      } catch {
        return .unavailable(arrangementUnavailable(TerminalLinkOpener.reason(error)))
      }
      if prepared.mayFocus() {
        _ = claim(prepared, claimPaneKeyboardFocus)
      }
      return succeeded(prepared.actionID)
    } catch {
      return (error as? ArrangementRefused)?.result ?? .unavailable(arrangementUnavailable(TerminalLinkOpener.reason(error)))
    }
  }

  /// For callers that cannot wait, such as a drop: what can be checked at once is returned, the
  /// pane takes the keyboard now, and the command goes on in the background. A refusal that comes
  /// later is logged.
  static func startArrangePane(
    _ kind: PaneArrangementKind, request: ActionRequest, target: PaneActionTarget,
    context: ActionContextSnapshot, arrangement: PaneArrangement?,
    surfaceForTab: PaneActionSurfaceLookup, claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) -> ActionDispatchResult {
    let prepared: ArrangementRequest
    do {
      prepared = try prepare(kind, request, target, context, arrangement, surfaceForTab)
    } catch {
      return (error as? ArrangementRefused)?.result ?? .unavailable(arrangementUnavailable(TerminalLinkOpener.reason(error)))
    }
    _ = claim(prepared, claimPaneKeyboardFocus)
    Task { @MainActor in
      do {
        try await prepared.send(prepared.command)
      } catch {
        let code = TerminalLinkOpener.reason(error)
        prepared.arrangement.failed(prepared.command.paneID, code)
        GestureFailurePresenter.report(code)
      }
    }
    return succeeded(prepared.actionID)
  }

  private static func claim(
    _ prepared: ArrangementRequest, _ claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) -> ActionDispatchResult {
    guard let claimPaneKeyboardFocus else { return succeeded(prepared.actionID) }
    return remapSuccessfulPaneFocusClaim(
      claimPaneKeyboardFocus(
        prepared.tabID, prepared.command.paneID, prepared.context, .paneFocusAction),
      actionID: prepared.actionID)
  }

  private static func prepare(
    _ kind: PaneArrangementKind, _ request: ActionRequest, _ target: PaneActionTarget,
    _ context: ActionContextSnapshot, _ arrangement: PaneArrangement?,
    _ surfaceForTab: PaneActionSurfaceLookup
  ) throws -> ArrangementRequest {
    guard let tabID = target.tabID else { throw arrangementRefused("missing_workspace_tab") }
    guard let paneID = target.paneID else { throw arrangementRefused("missing_focused_pane") }
    let command = try command(kind, request, paneID, tabID, surfaceForTab)
    guard let arrangement, let send = arrangement.sender() else {
      throw arrangementRefused("session_unavailable")
    }
    return ArrangementRequest(
      actionID: kind.actionID, tabID: tabID, command: command, context: context, send: send,
      mayFocus: arrangement.focusGuard(tabID), arrangement: arrangement)
  }

  private static func command(
    _ kind: PaneArrangementKind, _ request: ActionRequest, _ paneID: PaneContentID,
    _ tabID: WorkspaceTabID, _ surfaceForTab: PaneActionSurfaceLookup
  ) throws -> PaneArrangement.Command {
    switch kind {
    case .reorderInSlot:
      guard let index = payloadInt("target_index", in: request) else {
        throw arrangementRefused("invalid_payload")
      }
      return .reorder(paneID, toIndex: index)
    case .moveToSlot:
      let slot = try targetSlot(in: request)
      let index = payloadInt("target_index", in: request)
      guard request.payload["target_index"] == nil || index != nil else {
        throw arrangementRefused("invalid_payload")
      }
      return .move(paneID, toSlot: slot, at: index)
    case .splitWithPane:
      let slot = try targetSlot(in: request)
      guard let edge = splitDropEdge(in: request) else {
        throw ArrangementRefused(result: .unavailable(invalidPaneSplitEdge))
      }
      return .split(paneID, slot: slot, edge: edge)
    case .moveAdjacent(let direction):
      guard let surface = surfaceForTab(tabID) else {
        throw ArrangementRefused(result: .unavailable(missingPaneSurface))
      }
      // The neighbouring slot is the one this Mac's geometry shows.
      guard let slot = surface.adjacentSlotID(direction: direction, from: paneID) else {
        throw arrangementRefused("pane_adjacent_target_missing")
      }
      return .move(paneID, toSlot: slot, at: nil)
    }
  }

  private static func targetSlot(in request: ActionRequest) throws -> PaneSlotID {
    guard let slot = payloadString("target_slot_id", in: request) else {
      throw arrangementRefused("missing_pane_target_slot")
    }
    return PaneSlotID(rawValue: slot)
  }

  private static func arrangementRefused(_ code: String) -> ArrangementRefused {
    ArrangementRefused(result: .unavailable(arrangementUnavailable(code)))
  }

  private static func arrangementUnavailable(_ code: String) -> ActionUnavailable {
    ActionUnavailable(
      reason: GestureFailurePresenter.unconfirmed(code) ?? "The pane could not be moved.",
      diagnosticCode: code)
  }
}
