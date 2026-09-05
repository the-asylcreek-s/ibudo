import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class ComposerSourceCommentsViewTests: XCTestCase {
  func testHostedSingularAndPluralRenderExactlyOneAggregatePill() throws {
    for (comments, label) in [(["one"], "1 comment"), (["one", "two"], "2 comments")] {
      let hosted = try hostSourceComments(commentTexts: comments)
      let pills = descendants(ComposerSourceCommentsNSButton.self, in: hosted.host).filter {
        $0.accessibilityIdentifier() == ComposerSourceCommentsView.pillAccessibilityIdentifier
      }
      XCTAssertEqual(pills.count, 1)
      XCTAssertEqual(pills.first?.title, label)
      XCTAssertEqual(pills.first?.accessibilityLabel(), label)
      close(hosted)
    }
  }

  func testRowsPreserveDraftOrderAndExactTabIdentity() throws {
    let model = try makeModel(tabID: "active-tab", commentTexts: ["first", "second"])
    XCTAssertEqual(model.workspaceTabID, "active-tab")
    XCTAssertEqual(model.sourceCommentRows.map(\.commentText), ["first", "second"])
    XCTAssertEqual(model.sourceCommentRows.map(\.id.rawValue), ["comment-1", "comment-2"])
    XCTAssertEqual(
      model.sourceCommentRows.map(\.displayPath), ["Sources/File1.swift", "Sources/File2.swift"])
    XCTAssertEqual(model.sourceCommentRows.map(\.rangeLabel), ["L1", "L2-L3"])
  }

  func testHostedEmptyRowsAndTabChangesResetSummaryAndPendingDismissal() async throws {
    let firstRows = try makeModel(tabID: "tab-a", commentTexts: ["first"]).sourceCommentRows
    let laterRows = try makeModel(tabID: "tab-a", commentTexts: ["later"]).sourceCommentRows
    let otherTabRows = try makeModel(tabID: "tab-b", commentTexts: ["other"]).sourceCommentRows
    let state = ComposerSourceCommentsHostedState(workspaceTabID: "tab-a", rows: firstRows)
    let interaction = ComposerSourceCommentsInteraction()
    let hosted = host(
      ComposerSourceCommentsHostedHarness(state: state, interaction: interaction),
      width: 420,
      height: 80,
      interaction: interaction
    )
    defer { close(hosted) }
    let pillHover = try XCTUnwrap(
      hoverRegion(ComposerSourceCommentsView.pillHoverIdentifier, in: hosted.host))
    let entered = try pointerEvent(type: .mouseEntered, windowNumber: hosted.window.windowNumber)
    let exited = try pointerEvent(type: .mouseExited, windowNumber: hosted.window.windowNumber)

    pillHover.mouseEntered(with: entered)
    drain(hosted.host)
    pillHover.mouseExited(with: exited)
    XCTAssertTrue(interaction.isSummaryPresented)

    let removeButton = try XCTUnwrap(
      summaryButtons(excluding: hosted.initialWindowNumbers).first {
        $0.accessibilityIdentifier() == ComposerSourceCommentsView.removeAllAccessibilityIdentifier
      })
    try activate(removeButton, using: .click)
    drain(hosted.host)
    XCTAssertFalse(interaction.isSummaryPresented)
    try await Task.sleep(
      nanoseconds: ComposerSourceCommentsInteraction.dismissalDelayNanoseconds + 40_000_000)
    state.rows = laterRows
    drain(hosted.host)

    XCTAssertFalse(interaction.isSummaryPresented)
    XCTAssertNotNil(pill(in: hosted.host))
    XCTAssertTrue(
      summaryRows(excluding: hosted.initialWindowNumbers).allSatisfy {
        $0.window?.isVisible != true
      })

    try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
    drain(hosted.host)
    let laterPillHover = try XCTUnwrap(
      hoverRegion(ComposerSourceCommentsView.pillHoverIdentifier, in: hosted.host))
    laterPillHover.mouseExited(with: exited)
    XCTAssertTrue(interaction.isSummaryPresented)

    state.workspaceTabID = "tab-b"
    state.rows = otherTabRows
    drain(hosted.host)
    try await Task.sleep(
      nanoseconds: ComposerSourceCommentsInteraction.dismissalDelayNanoseconds + 40_000_000)

    XCTAssertFalse(interaction.isSummaryPresented)
    XCTAssertEqual(pill(in: hosted.host)?.title, "1 comment")
  }

  func testActualClickReturnAndSpaceExposeSameSummaryRows() throws {
    for activation in [Activation.click, .returnKey, .spaceKey] {
      let hosted = try hostSourceComments(commentTexts: ["first", "second"])
      try activate(try XCTUnwrap(pill(in: hosted.host)), using: activation)
      drain(hosted.host)

      XCTAssertTrue(hosted.interaction.isSummaryPresented, activation.rawValue)
      let rows = summaryRows(excluding: hosted.initialWindowNumbers)
      XCTAssertEqual(rows.map(\.commentField.stringValue), ["first", "second"])
      XCTAssertEqual(
        rows.map(\.pathField.stringValue), ["Sources/File1.swift", "Sources/File2.swift"])
      close(hosted)
    }
  }

  func testActualHoverGapAndSummaryEntryCancelDelayedDismissalThenExitCloses() async throws {
    let hosted = try hostSourceComments(commentTexts: ["comment"])
    defer { close(hosted) }
    let pillHover = try XCTUnwrap(
      hoverRegion(ComposerSourceCommentsView.pillHoverIdentifier, in: hosted.host))
    XCTAssertGreaterThan(pillHover.bounds.width, 0)
    XCTAssertGreaterThan(pillHover.bounds.height, 0)
    XCTAssertEqual(pillHover.trackingAreas.count, 1)
    let entered = try pointerEvent(type: .mouseEntered, windowNumber: hosted.window.windowNumber)
    let exited = try pointerEvent(type: .mouseExited, windowNumber: hosted.window.windowNumber)

    pillHover.mouseEntered(with: entered)
    drain(hosted.host)
    pillHover.mouseExited(with: exited)
    XCTAssertTrue(hosted.interaction.isSummaryPresented)
    try await Task.sleep(nanoseconds: 30_000_000)
    let summaryHover = try XCTUnwrap(
      summaryHoverRegion(
        ComposerSourceCommentsView.summaryHoverIdentifier,
        excluding: hosted.initialWindowNumbers
      ))
    XCTAssertGreaterThan(summaryHover.bounds.width, 0)
    XCTAssertGreaterThan(summaryHover.bounds.height, 0)
    XCTAssertEqual(summaryHover.trackingAreas.count, 1)
    let summaryWindow = try XCTUnwrap(summaryHover.window)
    let summaryEntered = try pointerEvent(
      type: .mouseEntered, windowNumber: summaryWindow.windowNumber)
    let summaryExited = try pointerEvent(
      type: .mouseExited, windowNumber: summaryWindow.windowNumber)
    summaryHover.mouseEntered(with: summaryEntered)
    try await Task.sleep(
      nanoseconds: ComposerSourceCommentsInteraction.dismissalDelayNanoseconds + 40_000_000)

    XCTAssertTrue(hosted.interaction.isSummaryPresented)
    XCTAssertEqual(summaryRows(excluding: hosted.initialWindowNumbers).count, 1)

    pillHover.mouseExited(with: exited)
    summaryHover.mouseExited(with: summaryExited)
    XCTAssertTrue(hosted.interaction.isSummaryPresented)
    try await Task.sleep(
      nanoseconds: ComposerSourceCommentsInteraction.dismissalDelayNanoseconds + 40_000_000)
    drain(hosted.host)

    XCTAssertFalse(hosted.interaction.isSummaryPresented)
    XCTAssertTrue(
      summaryRows(excluding: hosted.initialWindowNumbers).allSatisfy {
        $0.window?.isVisible != true
      })
  }

  func testHostedManyRowsUseBoundedInternalScrollViewAndScroll() throws {
    let hosted = try hostSourceComments(commentTexts: (1...100).map { "comment \($0)" })
    defer { close(hosted) }
    try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
    drain(hosted.host)

    let scrollView = try XCTUnwrap(summaryScrollView(excluding: hosted.initialWindowNumbers))
    let documentView = try XCTUnwrap(scrollView.documentView)
    XCTAssertLessThanOrEqual(
      scrollView.frame.height, ComposerSourceCommentsView.summaryMaximumHeight)
    XCTAssertGreaterThan(documentView.frame.height, scrollView.contentView.bounds.height)
    let initialY = scrollView.contentView.bounds.origin.y
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: 120))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    XCTAssertGreaterThan(scrollView.contentView.bounds.origin.y, initialY)
  }

  func testHostedLongValuesTruncateVisuallyAndExposeFullAccessibility() throws {
    let longPath = "Sources/" + String(repeating: "VeryLongFolder/", count: 18) + "File.swift"
    let longComment = String(repeating: "A complete accessibility comment. ", count: 30)
    let row = ComposerSourceCommentSummaryRow(
      id: ComposerSourceCommentID("long-comment"),
      displayPath: longPath,
      rangeLabel: "L123-L456",
      commentText: longComment
    )
    let hosted = hostSourceComments(rows: [row])
    defer { close(hosted) }
    try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
    drain(hosted.host)

    let rendered = try XCTUnwrap(summaryRows(excluding: hosted.initialWindowNumbers).first)
    XCTAssertEqual(rendered.pathField.lineBreakMode, NSLineBreakMode.byTruncatingMiddle)
    XCTAssertLessThan(rendered.pathField.frame.width, rendered.pathField.intrinsicContentSize.width)
    XCTAssertEqual(rendered.commentField.lineBreakMode, NSLineBreakMode.byTruncatingTail)
    XCTAssertEqual(rendered.commentField.maximumNumberOfLines, 2)
    XCTAssertEqual(rendered.accessibilityLabel(), "\(longPath), L123-L456")
    XCTAssertEqual(rendered.accessibilityValue() as? String, longComment)
  }

  func testActualRemoveAllClickInvokesExactCallbackOnceWithoutConfirmation() throws {
    try assertRemoveAll(activation: .click)
  }

  func testActualRemoveAllReturnInvokesExactCallbackOnceWithoutConfirmation() throws {
    try assertRemoveAll(activation: .returnKey)
  }

  func testActualRemoveAllSpaceInvokesExactCallbackOnceWithoutConfirmation() throws {
    try assertRemoveAll(activation: .spaceKey)
  }

  func testActualRemoveAllAccessibilityPressInvokesExactCallbackOnceWithoutConfirmation() throws {
    try assertRemoveAll(activation: .accessibilityPress)
  }

  func testHostedCompactExpandedAndNarrowDrawersExposeControlsAndUsableEditor() throws {
    for (width, drawerState) in [
      (260.0, ComposerDrawerState.compact),
      (700.0, ComposerDrawerState.compact),
      (700.0, ComposerDrawerState.expanded),
    ] {
      let model = try makeModel(
        commentTexts: ["comment"], drawerState: drawerState, includesSendError: true)
      var dispatchedActionIDs: [ActionID] = []
      let drawer = ComposerDrawerView(
        model: model,
        updateDraftBody: { _ in },
        removeAllSourceComments: { _ in },
        dispatchAction: { request in
          dispatchedActionIDs.append(request.id)
          return .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
        },
        recordFocusTrace: { _, _ in },
        focusRequests: ComposerFocusRequestTracker()
      )
      let hosted = host(drawer, width: width, height: model.drawerHeight)

      let editor = try XCTUnwrap(
        descendants(NSScrollView.self, in: hosted.host).first {
          $0.documentView is NSTextView
        })
      XCTAssertGreaterThan(editor.contentView.bounds.height, 30, "\(width)-\(drawerState)")
      XCTAssertNotNil(pill(in: hosted.host))
      XCTAssertEqual(model.inlineErrorText, "Paste failed.")
      try clickAction(
        "composer.clear",
        xValues: stride(from: width - 8, through: 8, by: -4),
        y: model.drawerHeight - 17,
        hosted: hosted,
        dispatchedActionIDs: { dispatchedActionIDs }
      )
      try clickAction(
        "composer.send",
        xValues: stride(from: width - 8, through: 8, by: -4),
        y: 24,
        hosted: hosted,
        dispatchedActionIDs: { dispatchedActionIDs }
      )

      try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
      drain(hosted.host)
      XCTAssertTrue(
        summaryButtons(excluding: hosted.initialWindowNumbers).contains {
          $0.accessibilityIdentifier()
            == ComposerSourceCommentsView.removeAllAccessibilityIdentifier
        })
      close(hosted)
    }
  }

  func testSummaryRowOpensExactCommentAndDeleteDoesNotOpenFile() throws {
    let model = try makeModel(commentTexts: ["first", "second"])
    var opened: [ComposerSourceCommentID] = []
    var removed: [ComposerSourceCommentID] = []
    let hosted = host(
      ComposerSourceCommentsView(
        workspaceTabID: "owner",
        rows: model.sourceCommentRows,
        remove: { tabID, commentID in
          XCTAssertEqual(tabID, "owner")
          removed.append(commentID)
        },
        open: { tabID, commentID in
          XCTAssertEqual(tabID, "owner")
          opened.append(commentID)
        },
        removeAll: { _ in }
      ), width: 420, height: 80)
    defer { close(hosted) }
    try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
    drain(hosted.host)
    let rows = summaryRows(excluding: hosted.initialWindowNumbers)
    let second = try XCTUnwrap(rows.first { $0.commentField.stringValue == "second" })
    XCTAssertTrue(
      second.accessibilityChildren()?.contains { ($0 as? NSView) === second.deleteButton } == true)
    second.deleteButton.performClick(nil)
    XCTAssertEqual(removed, [model.sourceCommentRows[1].id])
    XCTAssertTrue(opened.isEmpty)
    XCTAssertTrue(second.accessibilityPerformPress())
    XCTAssertEqual(opened, [model.sourceCommentRows[1].id])
  }

  func testSummaryKeyboardTraversalReachesDeleteAndNextComment() throws {
    let hosted = try hostSourceComments(commentTexts: ["first", "second"])
    defer { close(hosted) }
    try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
    drain(hosted.host)
    let rows = summaryRows(excluding: hosted.initialWindowNumbers)
    let first = try XCTUnwrap(rows.first { $0.commentField.stringValue == "first" })
    let second = try XCTUnwrap(rows.first { $0.commentField.stringValue == "second" })
    let window = try XCTUnwrap(first.window)
    window.recalculateKeyViewLoop()
    XCTAssertTrue(window.makeFirstResponder(first))
    window.selectNextKeyView(first)
    XCTAssertTrue(window.firstResponder === first.deleteButton)
    window.selectNextKeyView(first.deleteButton)
    XCTAssertTrue(window.firstResponder === second)
    window.selectPreviousKeyView(second)
    XCTAssertTrue(window.firstResponder === first.deleteButton)
    window.selectPreviousKeyView(first.deleteButton)
    XCTAssertTrue(window.firstResponder === first)
  }

  private enum Activation: String, CaseIterable {
    case click
    case returnKey
    case spaceKey
    case accessibilityPress
  }

  private struct HostedView {
    let window: NSWindow
    let host: NSView
    let initialWindowNumbers: Set<Int>
    let interaction: ComposerSourceCommentsInteraction
  }

  private func hostSourceComments(
    commentTexts: [String],
    removeAll: @escaping (WorkspaceTabID) -> Void = { _ in }
  ) throws -> HostedView {
    let model = try makeModel(commentTexts: commentTexts)
    return hostSourceComments(rows: model.sourceCommentRows, removeAll: removeAll)
  }

  private func hostSourceComments(
    rows: [ComposerSourceCommentSummaryRow],
    removeAll: @escaping (WorkspaceTabID) -> Void = { _ in }
  ) -> HostedView {
    let interaction = ComposerSourceCommentsInteraction()
    return host(
      ComposerSourceCommentsView(
        workspaceTabID: "tab",
        rows: rows,
        removeAll: removeAll,
        interaction: interaction
      ),
      width: 420,
      height: 80,
      interaction: interaction
    )
  }

  private func host<View: SwiftUI.View>(
    _ view: View,
    width: CGFloat,
    height: CGFloat,
    interaction: ComposerSourceCommentsInteraction = ComposerSourceCommentsInteraction()
  ) -> HostedView {
    let application = NSApplication.shared
    let initial = Set(application.windows.map(\.windowNumber))
    let host = NSHostingView(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    drain(host)
    return HostedView(
      window: window,
      host: host,
      initialWindowNumbers: initial.union([window.windowNumber]),
      interaction: interaction
    )
  }

  private func close(_ hosted: HostedView) {
    hosted.window.orderOut(nil)
    for window in NSApp.windows where !hosted.initialWindowNumbers.contains(window.windowNumber) {
      window.orderOut(nil)
    }
  }

  private func pill(in view: NSView) -> ComposerSourceCommentsNSButton? {
    descendants(ComposerSourceCommentsNSButton.self, in: view).first {
      $0.accessibilityIdentifier() == ComposerSourceCommentsView.pillAccessibilityIdentifier
    }
  }

  private func hoverRegion(_ identifier: String, in view: NSView)
    -> ComposerSourceCommentsHoverNSView?
  {
    descendants(ComposerSourceCommentsHoverNSView.self, in: view).first {
      $0.identifier?.rawValue == identifier
    }
  }

  private func summaryHoverRegion(_ identifier: String, excluding windowNumbers: Set<Int>)
    -> ComposerSourceCommentsHoverNSView?
  {
    NSApp.windows.filter { !windowNumbers.contains($0.windowNumber) }.lazy.compactMap { window in
      window.contentView.flatMap { self.hoverRegion(identifier, in: $0) }
    }.first
  }

  private func activate(_ button: ComposerSourceCommentsNSButton, using activation: Activation)
    throws
  {
    switch activation {
    case .click:
      button.performClick(nil)
    case .returnKey:
      let window = try focus(button)
      window.sendEvent(try keyEvent(keyCode: 36, characters: "\r", in: window))
    case .spaceKey:
      let window = try focus(button)
      window.sendEvent(try keyEvent(keyCode: 49, characters: " ", in: window))
    case .accessibilityPress:
      XCTAssertTrue(button.accessibilityPerformPress())
    }
  }

  private func focus(_ button: ComposerSourceCommentsNSButton) throws -> NSWindow {
    let window = try XCTUnwrap(button.window)
    XCTAssertTrue(window.makeFirstResponder(button))
    XCTAssertIdentical(window.firstResponder, button)
    return window
  }

  private func assertRemoveAll(activation: Activation) throws {
    var removed: [WorkspaceTabID] = []
    let hosted = try hostSourceComments(commentTexts: ["comment"]) { removed.append($0) }
    defer { close(hosted) }
    try activate(try XCTUnwrap(pill(in: hosted.host)), using: .click)
    drain(hosted.host)
    let removeButton = try XCTUnwrap(
      summaryButtons(excluding: hosted.initialWindowNumbers).first {
        $0.accessibilityIdentifier() == ComposerSourceCommentsView.removeAllAccessibilityIdentifier
      })

    try activate(removeButton, using: activation)
    drain(hosted.host)

    XCTAssertEqual(removed, [WorkspaceTabID("tab")], activation.rawValue)
  }

  private func summaryRows(excluding windowNumbers: Set<Int>)
    -> [ComposerSourceCommentSummaryNSView]
  {
    NSApp.windows.filter { !windowNumbers.contains($0.windowNumber) }.flatMap { window in
      window.contentView.map { descendants(ComposerSourceCommentSummaryNSView.self, in: $0) } ?? []
    }
  }

  private func summaryButtons(excluding windowNumbers: Set<Int>) -> [ComposerSourceCommentsNSButton]
  {
    NSApp.windows.filter { !windowNumbers.contains($0.windowNumber) }.flatMap { window in
      window.contentView.map { descendants(ComposerSourceCommentsNSButton.self, in: $0) } ?? []
    }
  }

  private func summaryScrollView(excluding windowNumbers: Set<Int>) -> NSScrollView? {
    NSApp.windows.filter { !windowNumbers.contains($0.windowNumber) }.lazy.compactMap { window in
      window.contentView.flatMap { view in
        self.descendants(NSScrollView.self, in: view).first { scrollView in
          guard let documentView = scrollView.documentView else { return false }
          return !self.descendants(ComposerSourceCommentSummaryNSView.self, in: documentView)
            .isEmpty
        }
      }
    }.first
  }

  private func descendants<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
    let current = (view as? View).map { [$0] } ?? []
    return current + view.subviews.flatMap { descendants(type, in: $0) }
  }

  private func clickAction(
    _ actionID: ActionID,
    xValues: StrideThrough<CGFloat>,
    y: CGFloat,
    hosted: HostedView,
    dispatchedActionIDs: () -> [ActionID]
  ) throws {
    for x in xValues {
      let point = NSPoint(x: x, y: y)
      hosted.window.sendEvent(try mouseEvent(type: .leftMouseDown, at: point, in: hosted.window))
      hosted.window.sendEvent(try mouseEvent(type: .leftMouseUp, at: point, in: hosted.window))
      if dispatchedActionIDs().contains(actionID) { return }
    }
    XCTFail("Could not activate \(actionID) through the hosted control")
  }

  private func drain(_ view: NSView) {
    for _ in 0..<8 {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      view.layoutSubtreeIfNeeded()
      for window in NSApp.windows { window.contentView?.layoutSubtreeIfNeeded() }
    }
  }

  private func keyEvent(keyCode: UInt16, characters: String, in window: NSWindow) throws -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      ))
  }

  private func pointerEvent(type: NSEvent.EventType, windowNumber: Int) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type,
        location: .zero,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowNumber,
        context: nil,
        eventNumber: 0,
        trackingNumber: 0,
        userData: nil
      ))
  }

  private func mouseEvent(type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws
    -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: 1
      ))
  }

  private func makeModel(
    tabID: WorkspaceTabID = "tab",
    commentTexts: [String],
    drawerState: ComposerDrawerState = .compact,
    includesSendError: Bool = false
  ) throws -> AppShellComposerModel {
    let comments = try commentTexts.enumerated().map { index, text in
      try ComposerSourceComment(
        id: ComposerSourceCommentID("comment-\(index + 1)"),
        location: LocalFileLocation(
          path: "/repo/Sources/File\(index + 1).swift", rootPath: "/repo"),
        lineRange: ComposerSourceLineRange(
          startLine: index + 1,
          endLine: index == 0 ? 1 : index + 2
        ),
        selectedText: "private source excerpt",
        commentText: text
      )
    }
    let target = ComposerTarget(
      workspaceTabID: tabID,
      paneContentID: "pane",
      paneIndex: 1,
      paneKind: .terminal,
      displayName: "Terminal",
      capabilities: ComposerTargetCapabilities(
        acceptsText: true,
        acceptsPaste: true,
        needsTerminalPasteEncoding: true,
        canAppendReturn: true,
        canClearPendingInput: true
      )
    )
    return AppShellComposerModel(
      projection: WorkspaceTabComposerProjection(
        workspaceTabID: tabID,
        composerDraft: ComposerDraft(bodyText: "body", sourceComments: comments),
        presentation: ComposerPresentationState(
          isVisible: true,
          drawerState: drawerState,
          sendError: includesSendError
            ? .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed) : nil
        ),
        targetAvailability: .available(target)
      ))
  }
}

@MainActor
private final class ComposerSourceCommentsHostedState: ObservableObject {
  @Published var workspaceTabID: WorkspaceTabID
  @Published var rows: [ComposerSourceCommentSummaryRow]

  init(workspaceTabID: WorkspaceTabID, rows: [ComposerSourceCommentSummaryRow]) {
    self.workspaceTabID = workspaceTabID
    self.rows = rows
  }
}

private struct ComposerSourceCommentsHostedHarness: View {
  @ObservedObject var state: ComposerSourceCommentsHostedState
  let interaction: ComposerSourceCommentsInteraction

  var body: some View {
    ComposerSourceCommentsView(
      workspaceTabID: state.workspaceTabID,
      rows: state.rows,
      removeAll: { _ in state.rows = [] },
      interaction: interaction
    )
  }
}
