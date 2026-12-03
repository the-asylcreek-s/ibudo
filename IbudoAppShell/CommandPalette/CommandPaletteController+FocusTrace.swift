import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

/// Focus-transition diagnostics for the palette's open and close paths.
extension CommandPaletteController {
  func recordFocusCapture(_ context: ActionContextSnapshot) {
    focusTraceRecorder?.recordCapture(
      attributes: focusTransitionAttributes(
        reason: "command_palette_opened",
        context: context,
        currentOwner: focusOwner(for: context),
        capturedOwner: focusOwner(for: context),
        restoredOwner: .null
      )
    )
  }

  private func recordFocusRestoreRequested(_ context: ActionContextSnapshot, reason: String) {
    focusTraceRecorder?.recordRestoreRequested(
      attributes: focusTransitionAttributes(
        reason: reason,
        context: context,
        currentOwner: .string("command_palette"),
        capturedOwner: focusOwner(for: context),
        restoredOwner: focusOwner(for: context)
      )
    )
  }

  func restoreCapturedFocus(
    context: ActionContextSnapshot,
    handle: FocusRestorationHandle?,
    reason: FocusTransitionReason
  ) {
    if let handle, let focusCoordinator {
      focusCoordinator.finishRestorableFocusClaim(handle, reason: reason)
      return
    }

    recordFocusRestoreRequested(context, reason: reason.rawValue)
    restoreFocus(context)
  }

  private func focusTransitionAttributes(
    reason: String,
    context: ActionContextSnapshot,
    currentOwner: RuntimeTraceAttributeValue,
    capturedOwner: RuntimeTraceAttributeValue,
    restoredOwner: RuntimeTraceAttributeValue
  ) -> [String: RuntimeTraceAttributeValue] {
    let keyboardOwnerPane = keyboardOwnerPane(for: currentOwner, context: context)
    return [
      "focus.reason": .string(reason),
      "focus.owner.current": currentOwner,
      "focus.owner.captured": capturedOwner,
      "focus.owner.restored": restoredOwner,
      "window.id": stringOrNull(context.focusedWindowID),
      "appkit.first_responder.class": .null,
      "appkit.first_responder.is_text_input": .null,
      "appkit.first_responder.has_marked_text": .null,
      "pane.focused.id": stringOrNull(keyboardOwnerPane?.id.rawValue),
      "pane.focused.kind": stringOrNull(keyboardOwnerPane?.kind.rawValue),
      "pane.selected.id": stringOrNull(context.selectedPane?.id.rawValue),
      "pane.selected.kind": stringOrNull(context.selectedPane?.kind.rawValue),
      "pane.delivery_target.id": stringOrNull(context.deliveryTargetPane?.id.rawValue),
      "pane.delivery_target.kind": stringOrNull(context.deliveryTargetPane?.kind.rawValue),
      "pane.last_terminal_like.id": stringOrNull(context.lastTerminalLikePane?.id.rawValue),
      "terminal_runtime.focused_pane.id": .null,
      "route.command_palette_open": .null,
      "route.composer_focused": .null,
      "route.native_text_input_focused": .null,
      "route.terminal_focused": .null,
      "route.modal_active": context.modalState == nil ? .bool(false) : .bool(true),
      "diagnostic.code": .null,
    ]
  }

  private func focusOwner(for context: ActionContextSnapshot) -> RuntimeTraceAttributeValue {
    if context.keyboardOwnerPane?.kind.isTerminalLike == true {
      return .string("terminal")
    }
    if context.keyboardOwnerPane != nil {
      return .string("pane")
    }
    if context.modalState != nil {
      return .string("modal")
    }
    return .null
  }

  private func keyboardOwnerPane(
    for currentOwner: RuntimeTraceAttributeValue,
    context: ActionContextSnapshot
  ) -> PaneActionContext? {
    switch currentOwner {
    case .string("terminal"), .string("pane"):
      context.keyboardOwnerPane
    default:
      nil
    }
  }

  private func stringOrNull(_ value: String?) -> RuntimeTraceAttributeValue {
    value.map(RuntimeTraceAttributeValue.string) ?? .null
  }
}
