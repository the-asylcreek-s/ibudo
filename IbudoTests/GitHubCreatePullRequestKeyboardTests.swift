import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitHubCreatePullRequestKeyboardTests: XCTestCase {
  private static var retainedWindows: [NSWindow] = []

  func testCreateFormNativeTextFieldsTraverseFromActualResponder() async throws {
    let state = createPullRequestState()
    let window = hostCreatePullRequestForm(state: state) { _, _ in
      [GitHubCreateMetadataOption(value: "option", displayName: "Option")]
    }
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }
    let content = try XCTUnwrap(window.contentView)
    try await Task.sleep(for: .milliseconds(50))
    let fields = subviews(of: NSTextField.self, in: content)
    let body = try XCTUnwrap(fields.first { $0.placeholderString == "Add a description" })
    let reviewers = try XCTUnwrap(
      fields.first { $0.identifier?.rawValue == "github-create-reviewers-search" })
    let assignees = try XCTUnwrap(
      fields.first { $0.identifier?.rawValue == "github-create-assignees-search" })
    let labels = try XCTUnwrap(
      fields.first { $0.identifier?.rawValue == "github-create-labels-search" })
    let initialTitle = try XCTUnwrap(fields.first { $0.placeholderString == "Add a title" })
    try await waitForCreateForm { initialTitle.currentEditor() != nil }
    let tab = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    NSApp.postEvent(tab, atStart: true)
    if let event = NSApp.nextEvent(
      matching: .keyDown, until: Date().addingTimeInterval(0.1),
      inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(event)
    }
    try await waitForCreateForm { body.currentEditor() != nil }
    NSApp.postEvent(tab, atStart: true)
    if let event = NSApp.nextEvent(
      matching: .keyDown, until: Date().addingTimeInterval(0.1),
      inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(event)
    }
    try await waitForCreateForm { reviewers.currentEditor() != nil }
    XCTAssertTrue(window.firstResponder === reviewers.currentEditor())

    for (source, target) in [(reviewers, assignees), (assignees, labels)] {
      XCTAssertTrue(window.makeFirstResponder(source))
      let editor = try XCTUnwrap(source.currentEditor() as? NSTextView)
      XCTAssertEqual(
        source.delegate?.control?(
          source, textView: editor,
          doCommandBy: #selector(NSResponder.insertTab(_:))), true)
      try await waitForCreateForm { target.currentEditor() != nil }
      XCTAssertTrue(window.firstResponder === target.currentEditor())
    }
    let labelsEditor = try XCTUnwrap(labels.currentEditor() as? NSTextView)
    XCTAssertEqual(
      labels.delegate?.control?(
        labels, textView: labelsEditor,
        doCommandBy: #selector(NSResponder.insertTab(_:))), true)
    try await waitForCreateForm {
      window.firstResponder != nil && window.firstResponder !== labelsEditor
    }

    let wasDraft = state.draft
    let space = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: " ",
        charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
    NSApp.postEvent(space, atStart: true)
    if let event = NSApp.nextEvent(
      matching: .keyDown, until: Date().addingTimeInterval(0.1),
      inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(event)
    }
    try await waitForCreateForm { state.draft != wasDraft }

    let reverseTab = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{19}",
        charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48))
    NSApp.postEvent(reverseTab, atStart: true)
    if let event = NSApp.nextEvent(
      matching: .keyDown, until: Date().addingTimeInterval(0.1),
      inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(event)
    }
    try await waitForCreateForm { labels.currentEditor() != nil }
    XCTAssertTrue(window.firstResponder === labels.currentEditor())

    for target in [assignees, reviewers, body] {
      NSApp.postEvent(reverseTab, atStart: true)
      if let event = NSApp.nextEvent(
        matching: .keyDown, until: Date().addingTimeInterval(0.1),
        inMode: .default, dequeue: true)
      {
        NSApp.sendEvent(event)
      }
      try await waitForCreateForm { target.currentEditor() != nil }
      XCTAssertTrue(window.firstResponder === target.currentEditor())
    }
    let title = try XCTUnwrap(fields.first { $0.placeholderString == "Add a title" })
    NSApp.postEvent(reverseTab, atStart: true)
    if let event = NSApp.nextEvent(
      matching: .keyDown, until: Date().addingTimeInterval(0.1),
      inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(event)
    }
    try await waitForCreateForm { title.currentEditor() != nil }
    XCTAssertTrue(window.firstResponder === title.currentEditor())
    XCTAssertTrue(window.makeFirstResponder(title))
    let titleEditor = try XCTUnwrap(title.currentEditor())
    let backtab = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{19}",
        charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48))
    NSApp.postEvent(backtab, atStart: true)
    if let event = NSApp.nextEvent(
      matching: .keyDown, until: Date().addingTimeInterval(0.1),
      inMode: .default, dequeue: true)
    {
      NSApp.sendEvent(event)
    }
    try await waitForCreateForm {
      window.firstResponder != nil && window.firstResponder !== titleEditor
    }
  }

  func testPickerActivationOpensOnlyRequestedNativeMenu() async throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }
    let content = try XCTUnwrap(window.contentView)
    content.setAccessibilityIdentifier("github-create-base")
    let head = NSPopUpButton(frame: NSRect(x: 10, y: 10, width: 150, height: 24))
    head.setAccessibilityIdentifier("github-create-head")
    head.addItems(withTitles: ["topic", "other"])
    let base = NSPopUpButton(frame: NSRect(x: 180, y: 10, width: 150, height: 24))
    base.setAccessibilityIdentifier("github-create-base")
    base.addItems(withTitles: ["main", "develop"])
    content.addSubview(head)
    content.addSubview(base)
    window.makeKeyAndOrderFront(nil)
    let menu = try XCTUnwrap(base.menu)
    let opened = expectation(description: "Base branch native menu opens")
    let probe = CreateFormMenuProbe { opened.fulfill() }
    let previousDelegate = menu.delegate
    menu.delegate = probe
    defer { menu.delegate = previousDelegate }

    XCTAssertTrue(
      GitHubCreatePullRequestTabFocusMonitor.activatePicker(
        identifier: "github-create-base", in: window))

    await fulfillment(of: [opened], timeout: 1)
  }

  func testTabMonitorRejectsOtherWindowsAndMarkedText() throws {
    let window = NSWindow()
    let otherWindow = NSWindow()
    window.isReleasedWhenClosed = false
    otherWindow.isReleasedWhenClosed = false
    defer {
      Self.retainedWindows.append(contentsOf: [window, otherWindow])
      window.close()
      otherWindow.close()
    }
    let editor = NSTextView()
    window.contentView = editor
    XCTAssertTrue(window.makeFirstResponder(editor))
    let monitor = GitHubCreatePullRequestTabFocusMonitor()
    monitor.window = window
    var moves = 0
    monitor.onMoveFocus = { _, _ in
      moves += 1
      return true
    }
    func backtab(in target: NSWindow) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
          windowNumber: target.windowNumber, context: nil, characters: "\u{19}",
          charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48))
    }
    let foreignEvent = try backtab(in: otherWindow)
    XCTAssertTrue(monitor.handle(foreignEvent) === foreignEvent)
    XCTAssertEqual(moves, 0)

    editor.setMarkedText(
      "a", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let localEvent = try backtab(in: window)
    XCTAssertTrue(monitor.handle(localEvent) === localEvent)
    XCTAssertEqual(moves, 0)
    editor.unmarkText()
    XCTAssertNil(monitor.handle(localEvent))
    XCTAssertEqual(moves, 1)
  }

  func testStoppedTabMonitorReleasesFocusCallbackOwner() {
    let monitor = GitHubCreatePullRequestTabFocusMonitor()
    var owner: NSObject? = NSObject()
    weak var retainedOwner = owner
    monitor.onMoveFocus = { [owner] _, _ in owner != nil }
    owner = nil
    XCTAssertNotNil(retainedOwner)

    monitor.stop()

    XCTAssertNil(retainedOwner)
  }

}

@MainActor
private func createPullRequestState() -> GitHubCreatePullRequestFormState {
  GitHubCreatePullRequestFormState(
    presentation: GitHubCreatePullRequestFormPresentation(
      repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main"))
}

@MainActor
private func hostCreatePullRequestForm(
  state: GitHubCreatePullRequestFormState,
  search:
    @escaping @MainActor @Sendable (GitHubCreateMetadataField, String) async throws
    -> [GitHubCreateMetadataOption]
) -> NSWindow {
  let view = GitHubCreatePullRequestFormView(
    state: state, changed: {}, selectionChanged: {}, searchMetadata: search,
    submit: {}, cancel: {})
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = NSHostingView(rootView: view)
  window.makeKeyAndOrderFront(nil)
  window.contentView?.layoutSubtreeIfNeeded()
  return window
}

@MainActor
private func waitForCreateForm(
  _ predicate: @escaping @MainActor () -> Bool
) async throws {
  try await Task.sleep(for: .milliseconds(150))
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while !predicate(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  XCTAssertTrue(predicate())
}

@MainActor
private func subviews<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
  let current = (view as? View).map { [$0] } ?? []
  return current + view.subviews.flatMap { subviews(of: type, in: $0) }
}

@MainActor
private final class CreateFormMenuProbe: NSObject, NSMenuDelegate {
  let opened: () -> Void

  init(opened: @escaping () -> Void) { self.opened = opened }

  func menuWillOpen(_ menu: NSMenu) {
    opened()
    RunLoop.main.perform(inModes: [.eventTracking]) { menu.cancelTracking() }
  }
}
