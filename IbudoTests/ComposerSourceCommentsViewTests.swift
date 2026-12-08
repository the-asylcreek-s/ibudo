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

  func testActualRemoveAllAccessibilityPressInvokesExactCallbackOnceWithoutConfirmation() throws {
    try assertRemoveAll(activation: .accessibilityPress)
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

  private func descendants<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
    let current = (view as? View).map { [$0] } ?? []
    return current + view.subviews.flatMap { descendants(type, in: $0) }
  }

  private func drain(_ view: NSView) {
    for _ in 0..<3 {
      RunLoop.main.run(mode: .default, before: .distantPast)
      view.layoutSubtreeIfNeeded()
      for window in NSApp.windows { window.contentView?.layoutSubtreeIfNeeded() }
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    view.layoutSubtreeIfNeeded()
    for window in NSApp.windows { window.contentView?.layoutSubtreeIfNeeded() }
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
