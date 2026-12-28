import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

struct FocusRestorationResult {
  let succeeded: Bool
  let restoredOwner: FocusTransitionOwner
  let restoredPaneID: PaneContentID?
  let diagnosticCode: String?
  /// Set when another pane took over, which can be in another tab than the captured one.
  var replacementContext: ActionContextSnapshot?
}

@MainActor
struct FocusTransitionDiagnostics {
  let traceRecorder: FocusTransitionTraceRecorder?
  private let isCommandPaletteOpen: @MainActor () -> Bool

  init(
    traceRecorder: FocusTransitionTraceRecorder?,
    isCommandPaletteOpen: @escaping @MainActor () -> Bool
  ) {
    self.traceRecorder = traceRecorder
    self.isCommandPaletteOpen = isCommandPaletteOpen
  }

  func commandPaletteOpen() -> Bool {
    isCommandPaletteOpen()
  }

  func attributes(
    for snapshot: FocusSnapshot,
    reason: FocusTransitionReason,
    currentOwner: FocusTransitionOwner? = nil,
    restoredOwner: FocusTransitionOwner? = nil,
    appliedRestore: (owner: FocusTransitionOwner, paneID: PaneContentID?)? = nil,
    diagnosticCode: String? = nil
  ) -> [String: RuntimeTraceAttributeValue] {
    let focusedPaneID = appliedRestore.map(\.paneID) ?? snapshot.keyboardOwnerPane?.id
    let focusedPaneKind =
      appliedRestore.map {
        paneKind(for: $0.paneID, restoredOwner: $0.owner, in: snapshot.actionContext)
      } ?? snapshot.keyboardOwnerPane?.kind
    let routeNativeTextInputFocused =
      appliedRestore.map { $0.owner == .nativeTextInput }
      ?? (snapshot.capturedOwner == .nativeTextInput)
    let routeTerminalFocused =
      appliedRestore.map { $0.owner == .terminal }
      ?? (snapshot.capturedOwner == .terminal)
    let routePaneKeyboardFocused =
      appliedRestore.map { $0.owner == .terminal || $0.owner == .pane }
      ?? (snapshot.capturedOwner == .terminal || snapshot.capturedOwner == .pane)
    let routeComposerFocused =
      appliedRestore.map { $0.owner == .composer }
      ?? (snapshot.capturedOwner == .composer)

    return [
      "focus.reason": .string(reason.rawValue),
      "focus.owner.current": ownerAttribute(currentOwner ?? snapshot.capturedOwner),
      "focus.owner.captured": ownerAttribute(snapshot.capturedOwner),
      "focus.owner.restored": restoredOwner.map(ownerAttribute) ?? .null,
      "window.id": stringOrNull(snapshot.windowID),
      "appkit.actual_first_responder.class": stringOrNull(
        snapshot.window?.firstResponder.map { String(describing: type(of: $0)) }),
      "focus.realization.pending": .bool(diagnosticCode == "pane_focus_realization_pending"),
      "appkit.first_responder.class": stringOrNull(snapshot.firstResponderClassName),
      "appkit.first_responder.is_text_input": .bool(snapshot.firstResponderIsTextInput),
      "appkit.first_responder.is_native_text_input": .bool(
        snapshot.firstResponderIsNativeTextInput),
      "appkit.first_responder.has_marked_text": .bool(snapshot.firstResponderHasMarkedText),
      "pane.focused.id": stringOrNull(focusedPaneID?.rawValue),
      "pane.focused.kind": stringOrNull(focusedPaneKind?.rawValue),
      "pane.selected.id": stringOrNull(snapshot.actionContext.selectedPane?.id.rawValue),
      "pane.selected.kind": stringOrNull(snapshot.actionContext.selectedPane?.kind.rawValue),
      "pane.delivery_target.id": stringOrNull(
        snapshot.actionContext.deliveryTargetPane?.id.rawValue
      ),
      "pane.delivery_target.kind": stringOrNull(
        snapshot.actionContext.deliveryTargetPane?.kind.rawValue
      ),
      "pane.last_terminal_like.id": stringOrNull(snapshot.lastTerminalLikePaneID?.rawValue),
      "terminal_runtime.focused_pane.id": stringOrNull(
        snapshot.terminalRuntimeFocusedPaneID?.rawValue
      ),
      "route.command_palette_open": .bool(isCommandPaletteOpen()),
      "route.composer_focused": .bool(routeComposerFocused),
      "route.native_text_input_focused": .bool(routeNativeTextInputFocused),
      "route.pane_keyboard_focused": .bool(routePaneKeyboardFocused),
      "route.terminal_focused": .bool(routeTerminalFocused),
      "route.modal_active": .bool(snapshot.modalActive),
      "diagnostic.code": stringOrNull(diagnosticCode),
    ]
  }

  func restorationAttributes(
    for snapshot: FocusSnapshot,
    restorationID: Int,
    claimingOwner: FocusTransitionOwner,
    captureRevision: Int,
    currentRevision: Int? = nil,
    reason: FocusTransitionReason,
    diagnosticCode: String? = nil
  ) -> [String: RuntimeTraceAttributeValue] {
    attributes(
      for: snapshot,
      reason: reason,
      currentOwner: claimingOwner,
      diagnosticCode: diagnosticCode
    ).merging([
      "focus.restoration.id": .number(Double(restorationID)),
      "focus.owner.claiming": ownerAttribute(claimingOwner),
      "focus.revision.capture": .number(Double(captureRevision)),
      "focus.revision.current": currentRevision.map { .number(Double($0)) } ?? .null,
    ]) { _, new in new }
  }

  private func paneKind(
    for paneID: PaneContentID?,
    restoredOwner: FocusTransitionOwner,
    in context: ActionContextSnapshot
  ) -> PaneKind? {
    guard let paneID else {
      return nil
    }
    if context.deliveryTargetPane?.id == paneID {
      return context.deliveryTargetPane?.kind
    }
    if context.selectedPane?.id == paneID {
      return context.selectedPane?.kind
    }
    if context.keyboardOwnerPane?.id == paneID {
      return context.keyboardOwnerPane?.kind
    }
    if restoredOwner == .terminal {
      return .terminal
    }
    return nil
  }

  func recordDivergenceIfNeeded(snapshot: FocusSnapshot, reason: FocusTransitionReason) {
    guard
      snapshot.capturedOwner == .terminal,
      let productPaneID = snapshot.keyboardOwnerPane?.id,
      productPaneID != snapshot.terminalRuntimeFocusedPaneID
    else {
      return
    }
    traceRecorder?.recordDivergenceDetected(
      diagnosticCode: "focus_terminal_runtime_disagreement",
      attributes: attributes(for: snapshot, reason: reason)
    )
  }

  private func ownerAttribute(_ owner: FocusTransitionOwner) -> RuntimeTraceAttributeValue {
    owner == .none ? .null : .string(owner.rawValue)
  }

  private func stringOrNull(_ value: String?) -> RuntimeTraceAttributeValue {
    value.map(RuntimeTraceAttributeValue.string) ?? .null
  }
}
