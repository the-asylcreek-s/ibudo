import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

extension FocusTransitionCoordinatorTests {
  func testCaptureReportsMissingTerminalRuntimeFocusAsDisagreement() throws {
    let sink = FocusTransitionTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let coordinator = FocusTransitionCoordinator(
      terminalRuntimeFocusedPaneID: { nil }, traceRecorder: recorder)

    _ = coordinator.captureCurrentFocus(
      window: nil,
      actionContext: Self.context(focusedPaneKind: .terminal), reason: .commandPaletteOpened)

    let attributes = try sink.attributes(named: "focus.transition.divergence_detected")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "focus_terminal_runtime_disagreement")
    XCTAssertEqual(attributes["pane.focused.id"] as? String, "pane-1")
    XCTAssertTrue(attributes["terminal_runtime.focused_pane.id"] is NSNull)
  }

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

  func testCapturedPaneResponderUsesAuthorizedRestore() throws {
    let window = TrackingWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = PaneOwnedTestTextInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let host = PaneOwnedTestTextInputHost(frame: view.frame)
    host.addSubview(view)
    window.contentView = host
    XCTAssertTrue(window.makeFirstResponder(view))
    var authorizedRestores = 0
    let coordinator = FocusTransitionCoordinator(
      restorePaneResponder: { _, responder, targetWindow in
        authorizedRestores += 1
        return targetWindow.makeFirstResponder(responder)
      })
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser), reason: .commandPaletteOpened)
    _ = window.makeFirstResponder(nil)
    coordinator.restore(snapshot, reason: .commandPaletteClosed)
    XCTAssertEqual(authorizedRestores, 1)
    XCTAssertTrue(window.firstResponder === view)
  }

  func testAcceptedRestoreWithDifferentResponderDoesNotPublishPaneOwnership() {
    let window = TrackingWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = PaneOwnedTestTextInputView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let host = PaneOwnedTestTextInputHost(frame: view.frame)
    host.addSubview(view)
    window.contentView = host
    XCTAssertTrue(window.makeFirstResponder(view))
    var presented: PaneContentID?
    let coordinator = FocusTransitionCoordinator(
      focusPresentationUpdater: { paneID, _ in presented = paneID },
      restorePaneResponder: { _, _, _ in true })
    let snapshot = coordinator.captureCurrentFocus(
      window: window,
      actionContext: Self.context(focusedPaneKind: .browser), reason: .commandPaletteOpened)
    _ = window.makeFirstResponder(nil)
    coordinator.restore(snapshot, reason: .commandPaletteClosed)
    XCTAssertNil(presented)
    XCTAssertFalse(window.firstResponder === view)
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

}
