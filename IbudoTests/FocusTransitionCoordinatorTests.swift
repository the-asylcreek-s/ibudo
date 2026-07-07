import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class FocusTransitionCoordinatorTests: XCTestCase {
  func testCapturingTerminalPaneRecordsTerminalOwnership() {
    let coordinator = FocusTransitionCoordinator()

    let snapshot = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .terminal)
    XCTAssertEqual(snapshot.focusedPane?.kind, .terminal)
  }

  func testCapturingNonTerminalPaneRecordsPaneOwnership() {
    let coordinator = FocusTransitionCoordinator()

    let snapshot = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .filePreview),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .pane)
  }

  func testCapturingNativeTextInputRecordsNativePlatformOwnership() {
    let window = NSWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    let coordinator = FocusTransitionCoordinator()

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .nativeTextInput)
    XCTAssertTrue(snapshot.firstResponder === textField)
  }

  func testCapturingNativeTextInputDoesNotReportPaneAsFocused() {
    let window = NSWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    let coordinator = FocusTransitionCoordinator()

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .nativeTextInput)
    XCTAssertNil(snapshot.focusedPane)
    XCTAssertEqual(snapshot.actionContext.focusedPane?.id, "pane-1")
  }

  func testSyncFocusPresentationClearsPaneWhenNativeInputOwnsFocus() {
    let window = NSWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { presentedPaneIDs.append($0) }
    )

    coordinator.syncFocusPresentation(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal)
    )

    XCTAssertEqual(presentedPaneIDs, [nil])
  }

  func testSyncFocusPresentationShowsPaneWhenPaneOwnsFocus() {
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { presentedPaneIDs.append($0) }
    )

    coordinator.syncFocusPresentation(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal)
    )

    XCTAssertEqual(presentedPaneIDs, ["pane-1"])
  }

  func testCapturingTextFieldFieldEditorRestoresOwningTextField() throws {
    let window = TrackingWindow()
    defer { window.close() }
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = NSTextField(frame: NSRect(x: 20, y: 24, width: 240, height: 24))
    textField.stringValue = "Native input"
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    let fieldEditor = try XCTUnwrap(textField.currentEditor())
    XCTAssertTrue(window.firstResponder === fieldEditor)
    let coordinator = FocusTransitionCoordinator()

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    _ = window.makeFirstResponder(nil)
    let requestCountBeforeRestore = window.requestedResponders.count
    coordinator.restore(snapshot, reason: .commandPaletteClosed)
    let restoreRequests = window.requestedResponders.dropFirst(requestCountBeforeRestore)

    XCTAssertEqual(snapshot.capturedOwner, .nativeTextInput)
    XCTAssertTrue(snapshot.firstResponder === textField)
    XCTAssertTrue(restoreRequests.contains { $0 === textField })
  }

  func testRestorePaneOwnershipDispatchesPaneFocus() {
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .filePreview),
      reason: .commandPaletteOpened
    )

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(focusedPaneIDs, ["pane-1"])
  }

  func testRestoreComposerOwnershipUsesComposerFocusRequester() {
    var requestComposerFocusCount = 0
    let coordinator = FocusTransitionCoordinator(
      requestComposerFocus: {
        requestComposerFocusCount += 1
        return true
      },
      isComposerFocused: { true }
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(snapshot.capturedOwner, .composer)
    XCTAssertEqual(requestComposerFocusCount, 1)
  }

  func testRestoreValidNativeFirstResponderUsesOriginalWindow() {
    let window = TrackingWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    let coordinator = FocusTransitionCoordinator()
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    _ = window.makeFirstResponder(nil)

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertTrue(window.requestedResponders.compactMap { $0 }.last === textField)
  }

  func testRestoreStaleNativeResponderFallsBackToDeliveryTargetPane() {
    let originalWindow = TrackingWindow()
    let otherWindow = NSWindow()
    let textField = NSTextView()
    originalWindow.contentView = textField
    _ = originalWindow.makeFirstResponder(textField)
    var focusedPaneIDs: [PaneContentID] = []
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      focusPresentationUpdater: { presentedPaneIDs.append($0) }
    )
    let deliveryTargetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .filePreview,
      title: "Preview"
    )
    let actionContext = ActionContextSnapshot(
      focusedWindowID: "window-1",
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
      focusedPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .terminal,
        title: "Terminal"
      ),
      selectedPane: deliveryTargetPane,
      deliveryTargetPane: deliveryTargetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: originalWindow,
      actionContext: actionContext,
      reason: .commandPaletteOpened
    )
    otherWindow.contentView = textField
    let requestCountBeforeRestore = originalWindow.requestedResponders.count

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(originalWindow.requestedResponders.count, requestCountBeforeRestore)
    XCTAssertEqual(focusedPaneIDs, ["pane-2"])
    XCTAssertEqual(presentedPaneIDs.last ?? nil, "pane-2")
  }

  func testPaletteCloseUsesCoordinatorRestoreInsteadOfDirectTerminalRestore() {
    var restoredReasons: [FocusTransitionReason] = []
    var directTerminalRestoreCount = 0
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        directTerminalRestoreCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      restoreStarted: { _, reason in
        restoredReasons.append(reason)
      }
    )
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      focusCoordinator: coordinator,
      recordUsage: { _ in }
    )

    controller.open(context: Self.context(focusedPaneKind: .terminal))
    controller.close()

    XCTAssertEqual(restoredReasons, [.commandPaletteClosed])
    XCTAssertEqual(directTerminalRestoreCount, 1)
  }

  private static func context(focusedPaneKind kind: PaneKind) -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: "window-1",
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
      focusedPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: kind,
        title: "Pane"
      ),
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )
  }
}

private final class TrackingWindow: NSWindow {
  var requestedResponders: [NSResponder?] = []

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    requestedResponders.append(responder)
    return super.makeFirstResponder(responder)
  }
}
