import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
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
    XCTAssertEqual(snapshot.keyboardOwnerPane?.kind, .terminal)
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

  func testCapturingFilePreviewTextViewKeepsPaneOwnership() throws {
    let window = NSWindow()
    let container = FilePreviewTextHost.makeContainer(
      content: FilePreviewTextContent(text: "Preview text")
    )
    let textView = try XCTUnwrap(container.scrollView.documentView as? NSTextView)
    window.contentView = container
    XCTAssertTrue(window.makeFirstResponder(textView))
    let coordinator = FocusTransitionCoordinator()

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .filePreview),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .pane)
    XCTAssertEqual(snapshot.keyboardOwnerPane?.kind, .filePreview)
    XCTAssertTrue(snapshot.firstResponderIsTextInput)
    XCTAssertFalse(snapshot.firstResponderIsNativeTextInput)
  }

  func testCapturingPaneOwnedFieldEditorKeepsPaneOwnership() throws {
    let window = NSWindow()
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = PaneOwnedTestTextField(frame: NSRect(x: 20, y: 24, width: 240, height: 24))
    textField.stringValue = "https://example.com"
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    XCTAssertNotNil(textField.currentEditor())
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
    )

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .pane)
    XCTAssertEqual(snapshot.keyboardOwnerPane?.kind, .browser)
    XCTAssertTrue(snapshot.firstResponderIsTextInput)
    XCTAssertFalse(snapshot.firstResponderIsNativeTextInput)
    XCTAssertEqual(presentedPaneIDs, ["pane-1"])
  }

  func testCapturingBrowserOwnedFieldEditorKeepsPaneOwnership() throws {
    let window = NSWindow()
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = BrowserOwnedTestTextField(frame: NSRect(x: 20, y: 24, width: 240, height: 24))
    textField.stringValue = "https://example.com"
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    XCTAssertNotNil(textField.currentEditor())
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
    )

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .pane)
    XCTAssertEqual(snapshot.keyboardOwnerPane?.kind, .browser)
    XCTAssertTrue(snapshot.firstResponderIsTextInput)
    XCTAssertFalse(snapshot.firstResponderIsNativeTextInput)
    XCTAssertEqual(presentedPaneIDs, ["pane-1"])
  }

  func testRestoringBrowserOwnedFieldEditorUsesOwningControlBeforePaneFallback() throws {
    let window = TrackingWindow()
    defer { window.close() }
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = BrowserOwnedTestTextField(
      frame: NSRect(x: 20, y: 24, width: 240, height: 24)
    )
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    let fieldEditor = try XCTUnwrap(textField.currentEditor())
    XCTAssertTrue(window.firstResponder === fieldEditor)
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser),
      reason: .commandPaletteOpened
    )
    _ = window.makeFirstResponder(nil)
    let requestCountBeforeRestore = window.requestedResponders.count

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    let restoreRequests = window.requestedResponders.dropFirst(requestCountBeforeRestore)
    XCTAssertEqual(snapshot.capturedOwner, .pane)
    XCTAssertTrue(snapshot.firstResponder === textField)
    XCTAssertTrue(restoreRequests.contains { $0 === textField })
    XCTAssertTrue(window.firstResponder === fieldEditor)
    XCTAssertEqual(focusedPaneIDs, [])
  }

  func testRejectedBrowserOwnedFieldEditorRestoreFallsBackToPaneFocus() throws {
    let window = RejectingRestoreWindow()
    defer { window.close() }
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = BrowserOwnedTestTextField(
      frame: NSRect(x: 20, y: 24, width: 240, height: 24)
    )
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser),
      reason: .commandPaletteOpened
    )
    _ = window.makeFirstResponder(nil)
    window.rejectNonNilResponders = true

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertTrue(window.requestedResponders.contains { $0 === textField })
    XCTAssertEqual(focusedPaneIDs, ["pane-1"])
  }

  func testCapturingPaneOwnedDescendantTextInputKeepsPaneOwnership() {
    let window = NSWindow()
    let hostView = PaneOwnedTestTextInputHost(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
    let textInput = PaneOwnedTestTextInputView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
    hostView.addSubview(textInput)
    window.contentView = hostView
    XCTAssertTrue(window.makeFirstResponder(textInput))
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
    )

    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser),
      reason: .commandPaletteOpened
    )

    XCTAssertEqual(snapshot.capturedOwner, .pane)
    XCTAssertEqual(snapshot.keyboardOwnerPane?.kind, .browser)
    XCTAssertTrue(snapshot.firstResponderIsTextInput)
    XCTAssertFalse(snapshot.firstResponderIsNativeTextInput)
    XCTAssertEqual(presentedPaneIDs, ["pane-1"])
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
    XCTAssertNil(snapshot.keyboardOwnerPane)
    XCTAssertNil(snapshot.actionContext.keyboardOwnerPane)
    XCTAssertEqual(snapshot.actionContext.selectedPane?.id, "pane-1")
    XCTAssertEqual(snapshot.actionContext.deliveryTargetPane?.id, "pane-1")
  }

  func testSyncFocusPresentationClearsPaneWhenNativeInputOwnsFocus() {
    let window = NSWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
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
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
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

  func testFinishingRestorableFocusClaimRestoresCapturedFocusWhenNoLaterClaimOccurred() {
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )

    coordinator.finishRestorableFocusClaim(handle, reason: .commandPaletteClosed)

    XCTAssertEqual(handle.capturedOwner, .terminal)
    XCTAssertEqual(focusedPaneIDs, ["pane-1"])
  }

  func testRestorableFocusClaimRecordsBeganAndFinishedTraces() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "pane.focus")) },
      traceRecorder: recorder
    )

    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    coordinator.finishRestorableFocusClaim(handle, reason: .commandPaletteClosed)

    let beganAttributes = try sink.attributes(named: "focus.transition.restore_claim_began")
    XCTAssertEqual(beganAttributes["focus.restoration.id"] as? Double, 0)
    XCTAssertEqual(beganAttributes["focus.owner.claiming"] as? String, "command_palette")
    XCTAssertEqual(beganAttributes["focus.owner.captured"] as? String, "terminal")
    XCTAssertEqual(beganAttributes["focus.revision.capture"] as? Double, 0)

    let finishedAttributes = try sink.attributes(named: "focus.transition.restore_claim_finished")
    XCTAssertEqual(finishedAttributes["focus.restoration.id"] as? Double, 0)
    XCTAssertEqual(finishedAttributes["focus.revision.capture"] as? Double, 0)
    XCTAssertEqual(finishedAttributes["focus.revision.current"] as? Double, 0)
    XCTAssertEqual(finishedAttributes["focus.owner.claiming"] as? String, "command_palette")
    XCTAssertEqual(finishedAttributes["focus.owner.captured"] as? String, "terminal")
    XCTAssertNil(finishedAttributes["diagnostic.code"] as? String)
  }

  func testFinishingRestorableFocusClaimSkipsRestoreAfterSuccessfulPaneFocusClaim() {
    var focusedPaneIDs: [PaneContentID] = []
    let targetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .terminal,
      title: "Terminal 2"
    )
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    let targetContext = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: targetPane,
      deliveryTargetPane: targetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: targetPane.id)
    )

    _ = coordinator.focusPane(targetPane.id, context: targetContext, reason: .paneFocusAction)
    coordinator.finishRestorableFocusClaim(handle, reason: .commandPaletteActionCompleted)

    XCTAssertEqual(focusedPaneIDs, ["pane-2"])
  }

  func testExplicitComposerClaimSupersedesRestorableFocusClaimAndClearsPanePresentation() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    var focusedPaneIDs: [PaneContentID] = []
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      traceRecorder: recorder,
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
    )
    let context = Self.context(focusedPaneKind: .terminal)
    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: context,
      reason: .commandPaletteOpened
    )

    coordinator.claimFocusOwner(.composer, context: context, reason: .composerAction)
    coordinator.finishRestorableFocusClaim(handle, reason: .commandPaletteActionCompleted)

    XCTAssertEqual(focusedPaneIDs, [])
    XCTAssertEqual(presentedPaneIDs.last ?? "unexpected-pane", nil)

    let explicitClaim = try sink.attributes(named: "focus.transition.explicit_claim")
    XCTAssertEqual(explicitClaim["focus.owner.restored"] as? String, "composer")
    XCTAssertEqual(explicitClaim["route.composer_focused"] as? Bool, true)
    XCTAssertEqual(explicitClaim["pane.focused.id"] as? String, nil)
    XCTAssertEqual(explicitClaim["focus.revision.previous"] as? Double, 0)
    XCTAssertEqual(explicitClaim["focus.revision.current"] as? Double, 1)

    let supersededRestore = try sink.record(
      named: "focus.transition.restore_applied",
      diagnosticCode: "focus_restore_superseded"
    )
    XCTAssertEqual(supersededRestore.status, "cancelled")
  }

  func testRestorableComposerClaimRestoresCapturedNonTerminalPane() {
    var focusedPaneIDs: [PaneContentID] = []
    var presentedPaneIDs: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
    )
    let selectedPane = PaneActionContext(
      id: "preview-pane",
      index: 1,
      kind: .filePreview,
      title: "README.md"
    )
    let context = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: selectedPane,
      deliveryTargetPane: selectedPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "terminal-pane")
    )

    let handle = coordinator.beginRestorableFocusClaimAndClaimOwner(
      .composer,
      context: context,
      reason: .composerAction
    )
    coordinator.finishRestorableFocusClaim(handle, reason: .composerAction)

    XCTAssertEqual(focusedPaneIDs, ["preview-pane"])
    XCTAssertEqual(presentedPaneIDs.last ?? "unexpected-pane", "preview-pane")
  }

  func testComposerCloseRestorationSupersedesPaletteComposerRestore() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      isComposerFocused: { true },
      traceRecorder: recorder
    )
    let selectedPane = PaneActionContext(
      id: "preview-pane",
      index: 1,
      kind: .filePreview,
      title: "README.md"
    )
    let context = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: selectedPane,
      deliveryTargetPane: selectedPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "terminal-pane")
    )

    let composerHandle = coordinator.beginRestorableFocusClaimAndClaimOwner(
      .composer,
      context: context,
      reason: .composerAction
    )
    let paletteHandle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: context,
      reason: .commandPaletteOpened
    )

    coordinator.finishRestorableFocusClaimAsFocusClaim(
      composerHandle,
      reason: .composerAction
    )
    coordinator.finishRestorableFocusClaim(
      paletteHandle,
      reason: .commandPaletteActionCompleted
    )

    XCTAssertEqual(focusedPaneIDs, ["preview-pane"])

    let supersededRestore = try sink.record(
      named: "focus.transition.restore_applied",
      diagnosticCode: "focus_restore_superseded"
    )
    XCTAssertEqual(supersededRestore.status, "cancelled")
  }

  func testSuccessfulPaneFocusClaimRecordsExplicitClaimTrace() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let targetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .terminal,
      title: "Terminal 2"
    )
    let context = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: targetPane,
      deliveryTargetPane: targetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: targetPane.id)
    )
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "pane.focus")) },
      traceRecorder: recorder
    )

    _ = coordinator.focusPane(targetPane.id, context: context, reason: .paneFocusAction)

    let attributes = try sink.attributes(named: "focus.transition.explicit_claim")
    XCTAssertEqual(attributes["focus.revision.previous"] as? Double, 0)
    XCTAssertEqual(attributes["focus.revision.current"] as? Double, 1)
    XCTAssertEqual(attributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.focused.id"] as? String, "pane-2")
    XCTAssertEqual(attributes["focus.reason"] as? String, "pane_focus_action")
  }

  func testFailedPaneFocusClaimDoesNotSupersedeRestorableFocusClaim() {
    var focusedPaneIDs: [PaneContentID] = []
    let targetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .terminal,
      title: "Terminal 2"
    )
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return paneID == targetPane.id
          ? .unavailable(
            ActionUnavailable(
              reason: "Target pane unavailable.",
              diagnosticCode: "target_pane_unavailable"
            ))
          : .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    let targetContext = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: targetPane,
      deliveryTargetPane: targetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: targetPane.id)
    )

    _ = coordinator.focusPane(targetPane.id, context: targetContext, reason: .paneFocusAction)
    coordinator.finishRestorableFocusClaim(handle, reason: .commandPaletteActionCompleted)

    XCTAssertEqual(focusedPaneIDs, ["pane-2", "pane-1"])
  }

  func testCancelledRestorableFocusClaimRecordsTrace() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let coordinator = FocusTransitionCoordinator(traceRecorder: recorder)

    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    coordinator.cancelRestorableFocusClaim(handle, reason: .commandPaletteOpened)

    let attributes = try sink.attributes(named: "focus.transition.restore_claim_cancelled")
    XCTAssertEqual(attributes["focus.restoration.id"] as? Double, 0)
    XCTAssertEqual(attributes["focus.owner.claiming"] as? String, "command_palette")
    XCTAssertEqual(attributes["focus.owner.captured"] as? String, "terminal")
    XCTAssertEqual(attributes["focus.reason"] as? String, "command_palette_opened")
  }

  func testSupersededRestorableFocusClaimRecordsDiagnostic() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let targetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .terminal,
      title: "Terminal 2"
    )
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "pane.focus")) },
      traceRecorder: recorder
    )
    let handle = coordinator.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    let targetContext = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: targetPane,
      deliveryTargetPane: targetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: targetPane.id)
    )

    _ = coordinator.focusPane(targetPane.id, context: targetContext, reason: .paneFocusAction)
    coordinator.finishRestorableFocusClaim(handle, reason: .commandPaletteActionCompleted)

    let finishedRecord = try sink.record(
      named: "focus.transition.restore_claim_finished",
      diagnosticCode: "focus_restore_superseded"
    )
    XCTAssertEqual(finishedRecord.status, "cancelled")

    let appliedRecord = try sink.record(
      named: "focus.transition.restore_applied",
      diagnosticCode: "focus_restore_superseded"
    )
    XCTAssertEqual(appliedRecord.status, "cancelled")

    let appliedAttributes = try sink.attributes(
      named: "focus.transition.restore_applied",
      diagnosticCode: "focus_restore_superseded"
    )
    XCTAssertEqual(appliedAttributes["focus.owner.captured"] as? String, "terminal")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, nil)
    XCTAssertEqual(appliedAttributes["diagnostic.code"] as? String, "focus_restore_superseded")
  }

  func testFocusPanePublishesPresentationAfterDispatchingPaneFocus() {
    var events: [String] = []
    let targetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .terminal,
      title: "Terminal"
    )
    let context = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: targetPane,
      deliveryTargetPane: targetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-2")
    )
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        events.append("dispatch:\(paneID.rawValue)")
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      focusPresentationUpdater: { paneID, _ in
        events.append("present:\(paneID?.rawValue ?? "nil")")
      }
    )

    let result = coordinator.focusPane("pane-2", context: context, reason: .paneFocusAction)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(events.prefix(2), ["dispatch:pane-2", "present:pane-2"])
  }

  func testPendingPaneFocusPublishesOnlyAfterRealization() {
    var presentedPaneIDs: [PaneContentID?] = []
    var context = Self.context(focusedPaneKind: .terminal)
    context.focusedWindowID = "main-window"
    let mainWindow = NSWindow()
    let otherWindow = NSWindow()
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) },
      isPaneFocusRealized: { _, _ in false }
    )
    coordinator.bindMainWindow(mainWindow)

    _ = coordinator.focusPane("pane-1", context: context, reason: .paneFocusAction)

    XCTAssertFalse(presentedPaneIDs.contains("pane-1"))

    coordinator.realizePendingPaneFocus(
      "pane-1",
      windowID: String(otherWindow.windowNumber)
    )

    XCTAssertFalse(presentedPaneIDs.contains("pane-1"))

    coordinator.realizePendingPaneFocus(
      "pane-1",
      windowID: String(mainWindow.windowNumber)
    )

    XCTAssertEqual(presentedPaneIDs.last ?? nil, "pane-1")
  }

  func testNewerExplicitOwnerClaimCancelsPendingPaneRealization() {
    var presentedPaneIDs: [PaneContentID?] = []
    let context = Self.context(focusedPaneKind: .terminal)
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) },
      isPaneFocusRealized: { _, _ in false }
    )

    _ = coordinator.focusPane("pane-1", context: context, reason: .paneFocusAction)
    _ = coordinator.claimFocusOwner(.composer, context: context, reason: .composerAction)
    coordinator.realizePendingPaneFocus("pane-1", windowID: "window-1")

    XCTAssertEqual(presentedPaneIDs.last ?? "unexpected-pane", nil)
  }

  func testRestoreComposerOwnershipUsesCapturedResponder() {
    let window = TrackingWindow()
    let textView = ComposerOwnedTestTextView()
    window.contentView = textView
    _ = window.makeFirstResponder(textView)
    var requestComposerFocusCount = 0
    let coordinator = FocusTransitionCoordinator(
      requestComposerFocus: {
        requestComposerFocusCount += 1
        return false
      }
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    _ = window.makeFirstResponder(nil)
    let requestCountBeforeRestore = window.requestedResponders.count

    coordinator.restore(snapshot, reason: .commandPaletteClosed)
    let restoreRequests = window.requestedResponders.dropFirst(requestCountBeforeRestore)

    XCTAssertEqual(snapshot.capturedOwner, .composer)
    XCTAssertTrue(snapshot.firstResponder === textView)
    XCTAssertNil(snapshot.keyboardOwnerPane)
    XCTAssertNil(snapshot.actionContext.keyboardOwnerPane)
    XCTAssertTrue(restoreRequests.contains { $0 === textView })
    XCTAssertEqual(requestComposerFocusCount, 0)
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
      focusPresentationUpdater: { paneID, _ in presentedPaneIDs.append(paneID) }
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
      keyboardOwnerPane: PaneActionContext(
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

  func testRestoreTerminalPaneRecordsTerminalOwnerAndUpdatesPresentationWithSnapshotContext()
    throws
  {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    var focusedPaneIDs: [PaneContentID] = []
    var presentationUpdates: [(PaneContentID?, WorkspaceTabID?)] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      traceRecorder: recorder,
      focusPresentationUpdater: { paneID, context in
        presentationUpdates.append((paneID, context.workspaceTab?.id))
      }
    )
    let context = Self.context(
      tabID: "tab-restore",
      keyboardOwnerPane: PaneActionContext(
        id: "terminal-pane",
        index: 0,
        kind: .terminal,
        title: "Terminal"
      ),
      lastTerminalLikePane: TerminalLikeActionContext(id: "terminal-pane")
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: context,
      reason: .commandPaletteOpened
    )

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(focusedPaneIDs, ["terminal-pane"])
    XCTAssertEqual(presentationUpdates.last?.0, "terminal-pane")
    XCTAssertEqual(presentationUpdates.last?.1, "tab-restore")
    let appliedAttributes = try sink.attributes(named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(appliedAttributes["pane.focused.id"] as? String, "terminal-pane")
  }

  func testRestoreNonTerminalPaneRecordsPaneOwner() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      traceRecorder: recorder
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .filePreview),
      reason: .commandPaletteOpened
    )

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(focusedPaneIDs, ["pane-1"])
    let appliedAttributes = try sink.attributes(named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "pane")
    XCTAssertEqual(appliedAttributes["route.pane_keyboard_focused"] as? Bool, true)
    XCTAssertEqual(appliedAttributes["route.terminal_focused"] as? Bool, false)
  }

  func testRestoreValidNativeTextInputRecordsNativeOwnerAndClearsPanePresentation() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let window = TrackingWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    var presentationUpdates: [PaneContentID?] = []
    let coordinator = FocusTransitionCoordinator(
      traceRecorder: recorder,
      focusPresentationUpdater: { paneID, _ in presentationUpdates.append(paneID) }
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .terminal),
      reason: .commandPaletteOpened
    )
    _ = window.makeFirstResponder(nil)

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    let lastPresentationUpdate = try XCTUnwrap(presentationUpdates.last)
    XCTAssertNil(lastPresentationUpdate)
    let appliedAttributes = try sink.attributes(named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "native_text_input")
    XCTAssertNil(appliedAttributes["pane.focused.id"] as? String)
    XCTAssertEqual(appliedAttributes["route.native_text_input_focused"] as? Bool, true)
    XCTAssertEqual(appliedAttributes["route.terminal_focused"] as? Bool, false)
  }

  func testRejectedNativeTextInputRestoreFallsBackToSelectedPaneAndRecordsReason()
    throws
  {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let window = RejectingRestoreWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    window.rejectNonNilResponders = true
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      traceRecorder: recorder
    )
    let context = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: PaneActionContext(
        id: "selected-pane",
        index: 1,
        kind: .filePreview,
        title: "Preview"
      ),
      deliveryTargetPane: nil,
      lastTerminalLikePane: TerminalLikeActionContext(id: "terminal-pane")
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: context,
      reason: .commandPaletteOpened
    )

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(focusedPaneIDs, ["selected-pane"])
    let appliedAttributes = try sink.attributes(named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "pane")
    XCTAssertEqual(appliedAttributes["pane.focused.id"] as? String, "selected-pane")
    XCTAssertEqual(appliedAttributes["pane.focused.kind"] as? String, "filePreview")
    XCTAssertEqual(appliedAttributes["route.native_text_input_focused"] as? Bool, false)
    XCTAssertEqual(appliedAttributes["route.pane_keyboard_focused"] as? Bool, true)
    XCTAssertEqual(appliedAttributes["route.terminal_focused"] as? Bool, false)
    XCTAssertEqual(
      appliedAttributes["diagnostic.code"] as? String,
      "native_text_input_restore_rejected"
    )
  }

  func testStaleNativeTextInputRestoreFallsBackToTerminalPaneAndRecordsAppliedRoute()
    throws
  {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let window = TrackingWindow()
    let textField = NSTextView()
    window.contentView = textField
    _ = window.makeFirstResponder(textField)
    var focusedPaneIDs: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      traceRecorder: recorder
    )
    let context = Self.context(
      tabID: "tab-1",
      keyboardOwnerPane: nil,
      selectedPane: nil,
      deliveryTargetPane: PaneActionContext(
        id: "terminal-pane",
        index: 0,
        kind: .terminal,
        title: "Terminal"
      ),
      lastTerminalLikePane: TerminalLikeActionContext(id: "terminal-pane")
    )
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: context,
      reason: .commandPaletteOpened
    )
    textField.removeFromSuperview()

    coordinator.restore(snapshot, reason: .commandPaletteClosed)

    XCTAssertEqual(focusedPaneIDs, ["terminal-pane"])
    let appliedAttributes = try sink.attributes(named: "focus.transition.restore_applied")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(appliedAttributes["pane.focused.id"] as? String, "terminal-pane")
    XCTAssertEqual(appliedAttributes["pane.focused.kind"] as? String, "terminal")
    XCTAssertEqual(appliedAttributes["route.native_text_input_focused"] as? Bool, false)
    XCTAssertEqual(appliedAttributes["route.terminal_focused"] as? Bool, true)
    XCTAssertEqual(
      appliedAttributes["diagnostic.code"] as? String,
      "native_text_input_restore_stale_responder"
    )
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
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: kind,
      title: "Pane"
    )
    return context(
      tabID: "tab-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )
  }

  private static func context(
    tabID: WorkspaceTabID,
    keyboardOwnerPane: PaneActionContext?,
    selectedPane: PaneActionContext? = nil,
    deliveryTargetPane: PaneActionContext? = nil,
    lastTerminalLikePane: TerminalLikeActionContext? = nil
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: "window-1",
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Tab"),
      keyboardOwnerPane: keyboardOwnerPane,
      selectedPane: selectedPane,
      deliveryTargetPane: deliveryTargetPane,
      lastTerminalLikePane: lastTerminalLikePane
    )
  }
}

private class TrackingWindow: NSWindow {
  var requestedResponders: [NSResponder?] = []

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    requestedResponders.append(responder)
    return super.makeFirstResponder(responder)
  }
}

private final class RejectingRestoreWindow: TrackingWindow {
  var rejectNonNilResponders = false

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if rejectNonNilResponders, responder != nil {
      requestedResponders.append(responder)
      return false
    }
    return super.makeFirstResponder(responder)
  }
}

private final class ComposerOwnedTestTextView: NSTextView, ComposerOwnedTextInputResponder {}

private final class PaneOwnedTestTextField: NSTextField, PaneOwnedTextInputResponder {}

private final class BrowserOwnedTestTextField: NSTextField, BrowserOwnedTextInputResponder {}

private final class PaneOwnedTestTextInputHost: NSView, PaneOwnedTextInputResponder {}

private final class PaneOwnedTestTextInputView: NSView, @preconcurrency NSTextInputClient {
  var currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  var currentSelectedRange = NSRange(location: 0, length: 0)

  func insertText(_: Any, replacementRange _: NSRange) {}

  override func doCommand(by _: Selector) {}

  func setMarkedText(_: Any, selectedRange: NSRange, replacementRange _: NSRange) {
    currentSelectedRange = selectedRange
    currentMarkedRange = NSRange(location: 0, length: 1)
  }

  func unmarkText() {
    currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  }

  func selectedRange() -> NSRange {
    currentSelectedRange
  }

  func markedRange() -> NSRange {
    currentMarkedRange
  }

  func hasMarkedText() -> Bool {
    currentMarkedRange.location != NSNotFound
  }

  func attributedSubstring(forProposedRange _: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
    return nil
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  func firstRect(forCharacterRange _: NSRange, actualRange: NSRangePointer?) -> NSRect {
    actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
    return .zero
  }

  func characterIndex(for _: NSPoint) -> Int {
    0
  }
}

private final class FocusTransitionTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }

  func attributes(named name: String) throws -> [String: Any] {
    try attributes(named: name, diagnosticCode: nil)
  }

  func attributes(named name: String, diagnosticCode: String?) throws -> [String: Any] {
    try record(named: name, diagnosticCode: diagnosticCode).attributes
  }

  func record(named name: String, diagnosticCode: String?) throws -> (
    status: String?,
    attributes: [String: Any]
  ) {
    let entries = try lines.map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
    let entry = try XCTUnwrap(
      entries.first {
        guard $0["name"] as? String == name else {
          return false
        }
        guard let diagnosticCode else {
          return true
        }
        let attributes = $0["attributes"] as? [String: Any]
        return attributes?["diagnostic.code"] as? String == diagnosticCode
      })
    return (
      entry["status"] as? String,
      try XCTUnwrap(entry["attributes"] as? [String: Any])
    )
  }
}
