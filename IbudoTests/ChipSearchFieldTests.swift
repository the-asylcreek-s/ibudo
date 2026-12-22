import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class ChipSearchFieldTests: XCTestCase {
  private static var retainedWindows: [NSWindow] = []

  override func setUp() {
    super.setUp()
    ChipSearchFieldTiming.debounceForTesting = .milliseconds(10)
  }

  override func tearDown() {
    ChipSearchFieldTiming.debounceForTesting = nil
    super.tearDown()
  }

  func testFreshCreateFormDefaultsToRemovableMeAssignee() {
    let state = createPullRequestState()

    XCTAssertEqual(
      state.selectedAssignees,
      [GitHubCreateMetadataOption(value: "@me", displayName: "@me")])
    XCTAssertEqual(state.value.assigneeLogins, ["@me"])

    state.selectedAssignees.removeAll()

    XCTAssertTrue(state.value.assigneeLogins.isEmpty)
  }

  func testFreshCreateFormAddsExactEnhancementLabelFromMetadataSearch() async throws {
    let state = createPullRequestState()
    let searched = expectation(description: "Default label search")
    let serverLabel = GitHubCreateMetadataOption(
      value: "Enhancement", displayName: "Product enhancement")
    let window = hostCreatePullRequestForm(state: state) { field, query in
      XCTAssertEqual(field, .label)
      XCTAssertEqual(query, "enhancement")
      searched.fulfill()
      return [serverLabel]
    }
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }

    await fulfillment(of: [searched], timeout: 1)
    try await waitForCreateForm { state.selectedLabels == [serverLabel] }
  }

  func testFreshCreateFormSkipsUnavailableAndFailedEnhancementDefaults() async throws {
    let unavailable = createPullRequestState()
    let unavailableSearch = expectation(description: "Unavailable default label search")
    let unavailableWindow = hostCreatePullRequestForm(state: unavailable) { _, _ in
      unavailableSearch.fulfill()
      return [GitHubCreateMetadataOption(value: "enhancement-needed", displayName: "Nearby")]
    }
    defer {
      Self.retainedWindows.append(unavailableWindow)
      unavailableWindow.close()
    }
    await fulfillment(of: [unavailableSearch], timeout: 1)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(unavailable.selectedLabels.isEmpty)
    XCTAssertNil(unavailable.feedback)

    let failed = createPullRequestState()
    let failedSearch = expectation(description: "Failed default label search")
    let failedWindow = hostCreatePullRequestForm(state: failed) { _, _ in
      failedSearch.fulfill()
      throw GitHubCreateDefaultLabelTestError.failed
    }
    defer {
      Self.retainedWindows.append(failedWindow)
      failedWindow.close()
    }
    await fulfillment(of: [failedSearch], timeout: 1)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(failed.selectedLabels.isEmpty)
    XCTAssertNil(failed.feedback)
  }

  func testPendingEnhancementDefaultDoesNotOverwriteUserLabels() async throws {
    let state = createPullRequestState()
    let search = GitHubCreateDefaultLabelPendingSearch()
    let window = hostCreatePullRequestForm(state: state, search: search.results)
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }
    try await waitForCreateForm { search.didStart }

    let selected = GitHubCreateMetadataOption(value: "bug", displayName: "Bug")
    state.selectedLabels = [selected]
    search.complete(
      with: [GitHubCreateMetadataOption(value: "enhancement", displayName: "Enhancement")])
    try await Task.sleep(for: .milliseconds(20))

    XCTAssertEqual(state.selectedLabels, [selected])
  }

  func testRemovedEnhancementDefaultIsNotAddedAgain() async throws {
    let state = createPullRequestState()
    let serverLabel = GitHubCreateMetadataOption(value: "enhancement", displayName: "Enhancement")
    var searchCount = 0
    var window = hostCreatePullRequestForm(state: state) { _, _ in
      searchCount += 1
      return [serverLabel]
    }
    try await waitForCreateForm { state.selectedLabels == [serverLabel] }
    state.selectedLabels = []
    Self.retainedWindows.append(window)
    window.close()

    window = hostCreatePullRequestForm(state: state) { _, _ in
      searchCount += 1
      return [serverLabel]
    }
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(searchCount, 1)
    XCTAssertTrue(state.selectedLabels.isEmpty)
  }

  func testRetainedCreateValueSuppressesPendingDefaults() async throws {
    let state = createPullRequestState()
    let search = GitHubCreateDefaultLabelPendingSearch()
    let window = hostCreatePullRequestForm(state: state, search: search.results)
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }
    try await waitForCreateForm { search.didStart }
    let retained = GitHubCreatePullRequestFormValue(
      title: "Retained", body: "Body", baseRefName: "main", draft: false,
      remoteName: nil, assigneeLogins: ["alice"], labelNames: ["bug"])

    state.apply(retained)
    search.complete(
      with: [GitHubCreateMetadataOption(value: "enhancement", displayName: "Enhancement")])
    try await Task.sleep(for: .milliseconds(20))

    XCTAssertEqual(state.value, retained)
  }

  func testCreatePullRequestFormUsesChipSearchForAllMetadataFieldsAndRoutesSearch()
    async throws
  {
    _ = NSApplication.shared
    let state = GitHubCreatePullRequestFormState(
      presentation: GitHubCreatePullRequestFormPresentation(
        repositoryTitle: "ibudo",
        headTitle: "feature/chip-search",
        defaultBaseRefName: "main"))
    let searchProbe = GitHubCreateMetadataSearchProbe()
    let view = GitHubCreatePullRequestFormView(
      state: state,
      changed: {},
      selectionChanged: {},
      searchMetadata: searchProbe.search,
      submit: {},
      cancel: {})
    let hostingView = NSHostingView(rootView: view)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
      styleMask: [.titled],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.makeKeyAndOrderFront(nil)
    hostingView.layoutSubtreeIfNeeded()
    defer {
      Self.retainedWindows.append(window)
      window.close()
    }

    let fields = subviews(of: NSTextField.self, in: hostingView)
    let reviewers = try XCTUnwrap(fields.first { $0.placeholderString == "Search reviewers…" })
    let assignees = try XCTUnwrap(fields.first { $0.placeholderString == "Search assignees…" })
    let labels = try XCTUnwrap(fields.first { $0.placeholderString == "Search labels…" })

    let reviewerField = try XCTUnwrap(reviewers as? ChipSearchTextField)
    let assigneeField = try XCTUnwrap(assignees as? ChipSearchTextField)
    XCTAssertTrue(labels is ChipSearchTextField)
    XCTAssertEqual(reviewerField.accessibilityLabel(), "Reviewers")
    XCTAssertEqual(assigneeField.accessibilityLabel(), "Assignees")
    XCTAssertEqual(labels.accessibilityLabel(), "Labels")

    let reviewerSearch = searchProbe.expect(.reviewer)
    reviewerField.delegate?.controlTextDidBeginEditing?(
      Notification(name: NSControl.textDidBeginEditingNotification, object: reviewerField))
    await fulfillment(of: [reviewerSearch], timeout: 10)
    XCTAssertEqual(searchProbe.routedField, .reviewer)
    reviewerField.delegate?.controlTextDidEndEditing?(
      Notification(name: NSControl.textDidEndEditingNotification, object: reviewerField))

    let assigneeSearch = searchProbe.expect(.assignee)
    assigneeField.delegate?.controlTextDidBeginEditing?(
      Notification(name: NSControl.textDidBeginEditingNotification, object: assigneeField))
    await fulfillment(of: [assigneeSearch], timeout: 10)
    XCTAssertEqual(searchProbe.routedField, .assignee)
    assigneeField.delegate?.controlTextDidEndEditing?(
      Notification(name: NSControl.textDidEndEditingNotification, object: assigneeField))
    try await Task.sleep(for: .milliseconds(100))
  }

  func testLabelSearchFieldMatchesRoundedFormFieldHeight() throws {
    _ = NSApplication.shared
    let state = GitHubCreatePullRequestFormState(
      presentation: GitHubCreatePullRequestFormPresentation(
        repositoryTitle: "ibudo",
        headTitle: "feature/token-search",
        defaultBaseRefName: "main"))
    let view = GitHubCreatePullRequestFormView(
      state: state,
      changed: {},
      selectionChanged: {},
      submit: {},
      cancel: {})
    let hostingView = NSHostingView(rootView: view)
    hostingView.frame = NSRect(x: 0, y: 0, width: 760, height: 460)
    hostingView.layoutSubtreeIfNeeded()

    let fields = subviews(of: NSTextField.self, in: hostingView)
    let titleField = try XCTUnwrap(fields.first { $0.placeholderString == "Add a title" })
    let labelField = try XCTUnwrap(fields.first { $0.accessibilityLabel() == "Labels" })

    XCTAssertFalse(labelField is NSSearchField)
    XCTAssertEqual(labelField.bezelStyle, titleField.bezelStyle)
    XCTAssertEqual(labelField.frame.height, titleField.frame.height, accuracy: 0.5)
  }

  func testSearchesWhenEditingBeginsWithEmptyQuery() async throws {
    _ = NSApplication.shared
    let model = ChipSearchFieldTestModel()
    let searched = expectation(description: "Search runs on focus")
    let view = ChipSearchField(
      selection: Binding(
        get: { model.selection },
        set: { model.selection = $0 }),
      isFocused: Binding(
        get: { model.isFocused },
        set: { model.isFocused = $0 }),
      prompt: "Search fruit",
      displayName: \.name,
      search: { query in
        XCTAssertEqual(query, "")
        searched.fulfill()
        return []
      })
    let hostingView = NSHostingView(rootView: view)
    hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 100)
    hostingView.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(firstSubview(of: NSTextField.self, in: hostingView))
    field.delegate?.controlTextDidBeginEditing?(
      Notification(name: NSControl.textDidBeginEditingNotification, object: field))

    await fulfillment(of: [searched], timeout: 1)
  }

  func testAddsFirstSearchResultOnReturn() async throws {
    _ = NSApplication.shared
    let model = ChipSearchFieldTestModel()
    let searched = expectation(description: "Search receives the query")
    let view = ChipSearchField(
      selection: Binding(
        get: { model.selection },
        set: { model.selection = $0 }),
      isFocused: Binding(
        get: { model.isFocused },
        set: { model.isFocused = $0 }),
      prompt: "Search fruit",
      displayName: \ChipSearchFieldTestItem.name,
      search: { query in
        XCTAssertEqual(query, "p")
        searched.fulfill()
        return [ChipSearchFieldTestItem(id: "pear", name: "Pear")]
      })
    let hostingView = NSHostingView(rootView: view)
    hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 100)
    hostingView.layoutSubtreeIfNeeded()

    let field = try XCTUnwrap(firstSubview(of: NSTextField.self, in: hostingView))
    field.stringValue = "p"
    field.delegate?.controlTextDidChange?(
      Notification(name: NSControl.textDidChangeNotification, object: field))
    await fulfillment(of: [searched], timeout: 1)
    try await Task.sleep(for: .milliseconds(50))
    let handled = field.delegate?.control?(
      field,
      textView: NSTextView(),
      doCommandBy: #selector(NSResponder.insertNewline(_:)))

    XCTAssertEqual(handled, true)
    XCTAssertEqual(model.selection.map(\.name), ["Pear"])
    XCTAssertTrue(field.stringValue.isEmpty)
  }

  func testArrowsSelectActiveSearchResultOnReturn() async throws {
    _ = NSApplication.shared
    let model = ChipSearchFieldTestModel()
    let searched = expectation(description: "Search receives the query")
    let view = ChipSearchField(
      selection: Binding(
        get: { model.selection },
        set: { model.selection = $0 }),
      isFocused: Binding(
        get: { model.isFocused },
        set: { model.isFocused = $0 }),
      prompt: "Search fruit",
      displayName: \ChipSearchFieldTestItem.name,
      search: { query in
        XCTAssertEqual(query, "p")
        searched.fulfill()
        return [
          ChipSearchFieldTestItem(id: "pear", name: "Pear"),
          ChipSearchFieldTestItem(id: "peach", name: "Peach"),
        ]
      })
    let hostingView = NSHostingView(rootView: view)
    hostingView.frame = NSRect(x: 0, y: 0, width: 360, height: 100)
    hostingView.layoutSubtreeIfNeeded()

    let field = try XCTUnwrap(firstSubview(of: NSTextField.self, in: hostingView))
    field.stringValue = "p"
    field.delegate?.controlTextDidChange?(
      Notification(name: NSControl.textDidChangeNotification, object: field))
    await fulfillment(of: [searched], timeout: 1)
    try await Task.sleep(for: .milliseconds(50))
    for selector in [
      #selector(NSResponder.moveDown(_:)),
      #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
    ] {
      XCTAssertEqual(
        field.delegate?.control?(field, textView: NSTextView(), doCommandBy: selector), true)
    }
    let handled = field.delegate?.control?(
      field,
      textView: NSTextView(),
      doCommandBy: #selector(NSResponder.insertNewline(_:)))

    XCTAssertEqual(handled, true)
    XCTAssertEqual(model.selection.map(\.name), ["Peach"])
    XCTAssertTrue(field.stringValue.isEmpty)
  }

  func testMarkedTextKeepsSuggestionCommandsInInputMethod() {
    var submitted = false
    var navigated = false
    let field = ChipSearchNativeField(
      query: .constant("p"), isFocused: .constant(true), prompt: "Search",
      accessibilityLabel: "Search", onSubmit: { submitted = true },
      onEditingChange: { _ in }, onMoveFocus: { _ in },
      onMoveSuggestion: { _ in navigated = true })
    let coordinator = field.makeCoordinator()
    let editor = NSTextView()
    editor.setMarkedText(
      "p", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(editor.hasMarkedText())
    for selector in [
      #selector(NSResponder.moveDown(_:)),
      #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertNewline(_:)),
    ] {
      XCTAssertFalse(coordinator.control(NSTextField(), textView: editor, doCommandBy: selector))
    }
    XCTAssertFalse(submitted)
    XCTAssertFalse(navigated)
  }

  func testFlowLayoutWrapsAtAvailableWidth() {
    let view = ChipFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
      ForEach(0..<3) { _ in
        Color.clear.frame(width: 80, height: 20)
      }
    }
    .frame(width: 170)
    let hostingView = NSHostingView(rootView: view)
    hostingView.layoutSubtreeIfNeeded()

    XCTAssertEqual(hostingView.fittingSize.height, 45, accuracy: 1)
  }
}

private enum GitHubCreateDefaultLabelTestError: Error {
  case failed
}

@MainActor
private final class GitHubCreateDefaultLabelPendingSearch {
  private var continuation: CheckedContinuation<[GitHubCreateMetadataOption], Never>?
  private(set) var didStart = false

  func results(
    _ field: GitHubCreateMetadataField, _ query: String
  ) async -> [GitHubCreateMetadataOption] {
    XCTAssertEqual(field, .label)
    XCTAssertEqual(query, "enhancement")
    didStart = true
    return await withCheckedContinuation { continuation = $0 }
  }

  func complete(with results: [GitHubCreateMetadataOption]) {
    continuation?.resume(returning: results)
    continuation = nil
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
  let deadline = ContinuousClock.now.advanced(by: .seconds(1))
  while !predicate(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  XCTAssertTrue(predicate())
}

private struct ChipSearchFieldTestItem: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
}

@MainActor
private final class ChipSearchFieldTestModel {
  var selection: [ChipSearchFieldTestItem] = []
  var isFocused = false
}

@MainActor
private final class GitHubCreateMetadataSearchProbe {
  private var expectedField: GitHubCreateMetadataField?
  private var expectation: XCTestExpectation?
  private(set) var routedField: GitHubCreateMetadataField?

  func expect(_ field: GitHubCreateMetadataField) -> XCTestExpectation {
    expectedField = field
    routedField = nil
    let expectation = XCTestExpectation(description: "Search routes to \(field)")
    self.expectation = expectation
    return expectation
  }

  func search(
    _ field: GitHubCreateMetadataField,
    _ query: String
  ) async throws -> [GitHubCreateMetadataOption] {
    guard routedField == nil else { return [] }
    routedField = field
    if field == expectedField {
      expectation?.fulfill()
    }
    return []
  }
}

@MainActor
private func firstSubview<View: NSView>(of type: View.Type, in view: NSView) -> View? {
  if let match = view as? View {
    return match
  }
  return view.subviews.lazy.compactMap { firstSubview(of: type, in: $0) }.first
}

@MainActor
private func subviews<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
  let current = (view as? View).map { [$0] } ?? []
  return current + view.subviews.flatMap { subviews(of: type, in: $0) }
}
