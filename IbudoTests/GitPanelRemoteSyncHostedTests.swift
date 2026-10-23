import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelRemoteSyncHostedTests: XCTestCase {
  func testActionCursorTracksEnabledState() {
    let button = CursorRecordingGitButton()
    button.frame = NSRect(x: 0, y: 0, width: 80, height: 24)
    button.resetCursorRects()
    XCTAssertTrue(button.recordedCursor === NSCursor.pointingHand)
    button.isEnabled = false
    button.resetCursorRects()
    XCTAssertTrue(button.recordedCursor === NSCursor.operationNotAllowed)
    button.isEnabled = true
    button.resetCursorRects()
    XCTAssertTrue(button.recordedCursor === NSCursor.pointingHand)
  }

  func testCustomButtonSizesFromCustomContentWithoutNativeCellContent() {
    let button = GitPanelRemoteSyncButtonView()
    button.configureContent(
      title: "Cancel", systemImageName: nil)

    XCTAssertEqual(button.title, "")
    XCTAssertNil(button.image)
    XCTAssertGreaterThan(button.intrinsicContentSize.width, 0)
    XCTAssertGreaterThan(button.intrinsicContentSize.height, 0)
  }

  func testHostedRowRendersAdaptiveAccessibleControlsAndUsesPointerAndKeyboardPaths()
    async throws
  {
    let remote = try GitRemoteName("team")
    var requests: [ActionRequest] = []
    let fixture = host(
      model: model(
        remotes: [remote], hasTrackingAuthority: true,
        aheadCount: 5, behindCount: 7,
        availability: GitRemoteSyncActionAvailability(
          fetch: .available(.fetch(remote)), pull: .available(.pull),
          push: .available(.push), publish: .unavailable(.upstreamAlreadyConfigured))),
      dispatch: { requests.append($0) })
    defer { fixture.window.close() }

    let fetch = try await button("git.remote.fetch", in: fixture.window)
    let menu = try await button("git.remote.menu", in: fixture.window)
    XCTAssertEqual(fetch.accessibilityLabel(), "Fetch")
    XCTAssertEqual(menu.accessibilityLabel(), "Git network actions")
    XCTAssertNil(findButton("git.remote.pull", in: fixture.window))
    XCTAssertNil(findButton("git.remote.push", in: fixture.window))
    let fetchFrame = fetch.convert(fetch.bounds, to: fixture.host)
    let menuFrame = menu.convert(menu.bounds, to: fixture.host)
    XCTAssertLessThan(fetchFrame.minX, menuFrame.minX)
    XCTAssertEqual(menuFrame.maxX, fixture.host.bounds.maxX, accuracy: 1)

    postPointerClick(fetch, in: fixture.window)
    try await waitUntil { requests.count == 1 }
    XCTAssertEqual(requests, [ActionRequest(id: "git.fetch")])

    let push = try await menuButton("git.remote.push", in: fixture.window)
    let pull = try await button(inAnyWindow: "git.remote.pull.menu")
    XCTAssertEqual(pull.accessibilityLabel(), "Pull 7")
    XCTAssertEqual(push.accessibilityLabel(), "Push 5")
    let menuWindow = try XCTUnwrap(push.window)
    XCTAssertTrue(menuWindow.makeFirstResponder(push))
    push.keyDown(with: keyEvent(" ", keyCode: 49, in: menuWindow))
    try await waitUntil { requests.count == 2 }
    XCTAssertEqual(requests.last, ActionRequest(id: "git.push"))
  }

  func testHostedRowShowsPendingActionAsTextAndDisablesNetworkActions() async throws {
    let remote = try GitRemoteName("team")
    let repositoryID = GitRepositoryID(root: "/repo")
    let fixture = host(
      model: model(
        remotes: [remote], hasTrackingAuthority: true,
        availability: GitRemoteSyncActionAvailability(
          fetch: .unavailable(.busy), pull: .unavailable(.busy),
          push: .unavailable(.busy), publish: .unavailable(.busy)),
        projection: GitPanelRemoteSyncProjection(
          contextGeneration: 1,
          projection: GitRemoteSyncProjection(
            repositoryID: repositoryID,
            pending: GitRemoteSyncPendingOperation(
              operationID: GitOperationID("operation"), action: .fetch(remote))))),
      dispatch: { _ in })
    defer { fixture.window.close() }

    let fetchButton = try await button("git.remote.fetch", in: fixture.window)
    let pullButton = try await menuButton("git.remote.pull", in: fixture.window)
    let pushButton = try await button(inAnyWindow: "git.remote.push.menu")
    let fetch = try XCTUnwrap(fetchButton as? GitPanelRemoteSyncButtonView)
    let pull = try XCTUnwrap(pullButton as? GitPanelRemoteSyncButtonView)
    let push = try XCTUnwrap(pushButton as? GitPanelRemoteSyncButtonView)
    XCTAssertFalse(fetch.isEnabled)
    XCTAssertFalse(pull.isEnabled)
    XCTAssertFalse(push.isEnabled)
    XCTAssertEqual(fetch.accessibilityLabel(), "Fetching…")
    XCTAssertNotNil(findStaticText("Fetching…", in: fixture.host))
  }

  func testHostedPickerOpenCancelAndExactSelectionDispatchOnlyOnSelection() async throws {
    let remotes = try ["origin", "--all", "-evil"].map(GitRemoteName.init)
    var requests: [ActionRequest] = []
    let fixture = host(
      model: model(
        remotes: remotes, hasTrackingAuthority: false,
        availability: GitRemoteSyncActionAvailability(
          fetch: .requiresRemoteSelection(.fetch, remotes),
          pull: .unavailable(.noUpstream), push: .unavailable(.noUpstream),
          publish: .requiresRemoteSelection(.publish, remotes))),
      dispatch: { requests.append($0) })
    defer { fixture.window.close() }

    let fetch = try await button("git.remote.fetch", in: fixture.window)
    XCTAssertNil(findButton("git.remote.push", in: fixture.window))

    postPointerClick(fetch, in: fixture.window)
    let cancel = try await button(inAnyWindow: "git.remote.picker.cancel")
    XCTAssertEqual(cancel.accessibilityLabel(), "Cancel remote selection")
    XCTAssertTrue(requests.isEmpty)
    postPointerClick(cancel, in: try XCTUnwrap(cancel.window))
    try await waitUntil { self.findButton(inAnyWindow: "git.remote.picker.cancel") == nil }
    XCTAssertTrue(requests.isEmpty)

    postPointerClick(fetch, in: fixture.window)
    let all = try await button(inAnyWindow: "git.remote.picker.fetch.1")
    XCTAssertEqual(all.accessibilityLabel(), "Fetch using remote --all")
    XCTAssertTrue(requests.isEmpty)
    postPointerClick(all, in: try XCTUnwrap(all.window))
    try await waitUntil { requests.count == 1 }
    XCTAssertEqual(
      requests.last,
      ActionRequest(id: "git.fetch", payload: ["remote": .string("--all")]))

    let publish = try await menuButton("git.remote.publish", in: fixture.window)
    let menuWindow = try XCTUnwrap(publish.window)
    XCTAssertTrue(menuWindow.makeFirstResponder(publish))
    publish.keyDown(with: keyEvent("\r", keyCode: 36, in: menuWindow))
    let evil = try await button(inAnyWindow: "git.remote.picker.publish.2")
    XCTAssertEqual(requests.count, 1)
    postPointerClick(evil, in: try XCTUnwrap(evil.window))
    try await waitUntil { requests.count == 2 }
    XCTAssertEqual(
      requests.last,
      ActionRequest(id: "git.publish", payload: ["remote": .string("-evil")]))
  }

  func testPickerRoutesWindowEventsWithoutReachingPriorResponder() async throws {
    let remotes = try ["origin", "backup"].map(GitRemoteName.init)
    var requests: [ActionRequest] = []
    let fixture = host(
      model: model(
        remotes: remotes, hasTrackingAuthority: false,
        availability: GitRemoteSyncActionAvailability(
          fetch: .requiresRemoteSelection(.fetch, remotes),
          pull: .unavailable(.noUpstream), push: .unavailable(.noUpstream),
          publish: .requiresRemoteSelection(.publish, remotes))),
      dispatch: { requests.append($0) })
    defer { fixture.window.close() }
    let priorResponder = RemotePickerPriorResponder(frame: .zero)
    let container = NSView(frame: fixture.host.frame)
    fixture.window.contentView = container
    container.addSubview(fixture.host)
    container.addSubview(priorResponder)
    fixture.window.makeKeyAndOrderFront(nil)
    XCTAssertTrue(fixture.window.makeFirstResponder(priorResponder))
    let publish = try await menuButton("git.remote.publish", in: fixture.window)
    postPointerClick(publish, in: try XCTUnwrap(publish.window))
    let first = try await button(inAnyWindow: "git.remote.picker.publish.0")
    let second = try await button(inAnyWindow: "git.remote.picker.publish.1")
    let pickerWindow = try XCTUnwrap(first.window)
    try await settle()
    XCTAssertTrue(pickerWindow.canBecomeKey)
    XCTAssertTrue(pickerWindow.firstResponder === first)

    pickerWindow.sendEvent(keyEvent("\t", keyCode: 48, in: pickerWindow))
    XCTAssertTrue(pickerWindow.firstResponder === second)
    pickerWindow.sendEvent(keyEvent("\u{1b}", keyCode: 53, in: pickerWindow))
    try await waitUntil { self.findButton(inAnyWindow: "git.remote.picker.cancel") == nil }
    XCTAssertTrue(requests.isEmpty)
    XCTAssertTrue(priorResponder.keys.isEmpty)
    XCTAssertTrue(fixture.window.firstResponder === priorResponder)

    fixture.window.sendEvent(keyEvent("x", keyCode: 7, in: fixture.window))
    XCTAssertEqual(priorResponder.keys, ["x"])

    let reopenedPublish = try await menuButton("git.remote.publish", in: fixture.window)
    postPointerClick(reopenedPublish, in: try XCTUnwrap(reopenedPublish.window))
    let reopenedFirst = try await button(inAnyWindow: "git.remote.picker.publish.0")
    let reopenedWindow = try XCTUnwrap(reopenedFirst.window)
    try await settle()
    XCTAssertTrue(reopenedWindow.firstResponder === reopenedFirst)
    reopenedWindow.sendEvent(keyEvent("\t", keyCode: 48, in: reopenedWindow))
    reopenedWindow.sendEvent(keyEvent("\r", keyCode: 36, in: reopenedWindow))
    try await waitUntil { requests.count == 1 }
    XCTAssertEqual(
      requests, [ActionRequest(id: "git.publish", payload: ["remote": .string("backup")])])
    XCTAssertEqual(priorResponder.keys, ["x"])
    XCTAssertTrue(fixture.window.firstResponder === priorResponder)
  }

  func testHostedPickerInvalidatesCapturedSessionAcrossRepositoryRetarget() async throws {
    let remotes = try ["shared", "backup"].map(GitRemoteName.init)
    let availability = GitRemoteSyncActionAvailability(
      fetch: .requiresRemoteSelection(.fetch, remotes),
      pull: .unavailable(.noUpstream), push: .unavailable(.noUpstream),
      publish: .requiresRemoteSelection(.publish, remotes))
    let state = HostedRemoteSyncRowState(
      model: model(
        root: "/repo-a", generation: 1, remotes: remotes,
        hasTrackingAuthority: false, availability: availability),
      context: actionContext(root: "/repo-a", generation: 1))
    var capturedDispatches: [(ActionRequest, ActionContextSnapshot)] = []
    let fixture = host(
      state: state,
      dispatchCaptured: { request, context, completion in
        capturedDispatches.append((request, context))
        completion(.succeeded(ActionDispatchReceipt(actionID: request.id)))
      })
    defer { fixture.window.close() }

    let fetch = try await button("git.remote.fetch", in: fixture.window)
    postPointerClick(fetch, in: fixture.window)
    let staleSelection = try await button(inAnyWindow: "git.remote.picker.fetch.0")

    state.context = actionContext(root: "/repo-b", generation: 2)
    state.model = model(
      root: "/repo-b", generation: 2, remotes: remotes,
      hasTrackingAuthority: false, availability: availability)
    try await waitUntil {
      self.findButton(inAnyWindow: "git.remote.picker.fetch.0") == nil
    }

    staleSelection.performClick(nil)
    try await settle()
    XCTAssertTrue(capturedDispatches.isEmpty)
    XCTAssertNil(findButton(inAnyWindow: "git.remote.picker.cancel"))
  }

  func testHostedDirectActionsDoNotRetargetRenderedRepository() async throws {
    let remote = try GitRemoteName("shared")
    let state = HostedRemoteSyncRowState(
      model: model(
        root: "/repo-a", generation: 1, remotes: [remote],
        hasTrackingAuthority: true,
        availability: GitRemoteSyncActionAvailability(
          fetch: .available(.fetch(remote)), pull: .available(.pull),
          push: .available(.push), publish: .unavailable(.upstreamAlreadyConfigured))),
      context: actionContext(root: "/repo-b", generation: 2))
    var capturedDispatches: [(ActionRequest, ActionContextSnapshot)] = []
    let fixture = host(
      state: state,
      dispatchCaptured: { request, context, completion in
        capturedDispatches.append((request, context))
        completion(.succeeded(ActionDispatchReceipt(actionID: request.id)))
      })
    defer { fixture.window.close() }

    for identifier in ["git.remote.fetch", "git.remote.menu"] {
      postPointerClick(try await button(identifier, in: fixture.window), in: fixture.window)
      try await settle()
    }
    XCTAssertNil(findButton(inAnyWindow: "git.remote.fetch.menu"))

    XCTAssertTrue(capturedDispatches.isEmpty)
  }

  private func host(
    model: GitPanelRemoteSyncModel,
    dispatch: @escaping (ActionRequest) -> Void
  ) -> (window: NSWindow, host: NSHostingView<GitPanelRemoteSyncRow>) {
    _ = NSApplication.shared
    let host = NSHostingView(
      rootView: GitPanelRemoteSyncRow(
        model: model,
        currentActionContext: {
          self.actionContext(root: model.repositoryID.root, generation: model.contextGeneration)
        },
        dispatchCaptured: { request, _, completion in
          dispatch(request)
          completion(.succeeded(ActionDispatchReceipt(actionID: request.id)))
        }))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 160)
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 420, height: 160),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    host.layoutSubtreeIfNeeded()
    return (window, host)
  }

  private func host(
    state: HostedRemoteSyncRowState,
    dispatchCaptured: @escaping GitPanelRemoteSyncDispatch
  ) -> (window: NSWindow, host: NSHostingView<HostedDynamicRemoteSyncRow>) {
    _ = NSApplication.shared
    let host = NSHostingView(
      rootView: HostedDynamicRemoteSyncRow(
        state: state, dispatchCaptured: dispatchCaptured))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 160)
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 420, height: 160),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    host.layoutSubtreeIfNeeded()
    return (window, host)
  }

  private func model(
    root: String = "/repo", generation: Int = 1,
    remotes: [GitRemoteName], hasTrackingAuthority: Bool,
    aheadCount: Int = 0, behindCount: Int = 0,
    availability: GitRemoteSyncActionAvailability,
    projection: GitPanelRemoteSyncProjection? = nil
  ) -> GitPanelRemoteSyncModel {
    let repositoryID = GitRepositoryID(root: root)
    return GitPanelRemoteSyncModel(
      context: GitFocusedRepoContext(
        workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
        sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: root,
        cwdSource: .shellReported, repositoryID: repositoryID, repoRoot: root,
        pathKind: .directory,
        snapshot: GitRepositorySnapshot(
          repositoryID: repositoryID, displayName: "repo",
          branch: GitBranchSnapshot(
            currentName: "main", aheadCount: aheadCount, behindCount: behindCount),
          configuredRemoteNames: remotes,
          availability: GitRepositoryAvailability(state: .available)),
        resolvedAt: .distantPast, requestID: GitRequestID("request"),
        contextGeneration: generation),
      availability: availability, hasTrackingAuthority: hasTrackingAuthority,
      projection: projection)
  }

  private func actionContext(root: String, generation: Int) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
      lastTerminalLikePane: TerminalLikeActionContext(
        id: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
        localCWD: root),
      repo: RepoActionContext(root: root, contextGeneration: generation))
  }

  private func menuButton(_ identifier: String, in window: NSWindow) async throws -> NSButton {
    if let existing = findButton(inAnyWindow: identifier + ".menu") { return existing }
    postPointerClick(try await button("git.remote.menu", in: window), in: window)
    return try await button(inAnyWindow: identifier + ".menu")
  }

  private func button(_ identifier: String, in window: NSWindow) async throws -> NSButton {
    try await waitUntil { self.findButton(identifier, in: window) != nil }
    return try XCTUnwrap(findButton(identifier, in: window))
  }

  private func button(inAnyWindow identifier: String) async throws -> NSButton {
    try await waitUntil { self.findButton(inAnyWindow: identifier) != nil }
    return try XCTUnwrap(findButton(inAnyWindow: identifier))
  }

  private func waitUntil(
    file: StaticString = #filePath, line: UInt = #line,
    _ condition: @escaping @MainActor () -> Bool
  ) async throws {
    for _ in 0..<100 {
      for window in NSApp.windows {
        window.contentView?.layoutSubtreeIfNeeded()
      }
      if condition() { return }
      await Task.yield()
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for hosted remote-sync UI", file: file, line: line)
    throw HostedRemoteSyncFailure.timeout
  }

  private func settle() async throws {
    for _ in 0..<10 {
      await Task.yield()
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func findButton(_ identifier: String, in window: NSWindow) -> NSButton? {
    findButton(identifier, in: window.contentView)
  }

  private func findButton(inAnyWindow identifier: String) -> NSButton? {
    NSApp.windows.lazy.filter(\.isVisible)
      .compactMap { self.findButton(identifier, in: $0) }.first
  }

  private func findButton(_ identifier: String, in view: NSView?) -> NSButton? {
    guard let view else { return nil }
    if let button = view as? NSButton,
      button.accessibilityIdentifier() == identifier
    {
      return button
    }
    return view.subviews.lazy.compactMap { self.findButton(identifier, in: $0) }.first
  }

  private func findStaticText(_ text: String, in view: NSView?) -> NSTextField? {
    guard let view else { return nil }
    if let field = view as? NSTextField, field.stringValue == text {
      return field
    }
    return view.subviews.lazy.compactMap { self.findStaticText(text, in: $0) }.first
  }

  private func postPointerClick(_ button: NSButton, in window: NSWindow) {
    let location = button.convert(
      NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    let mouseDown = NSEvent.mouseEvent(
      with: .leftMouseDown, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1,
      clickCount: 1, pressure: 1)
    let mouseUp = NSEvent.mouseEvent(
      with: .leftMouseUp, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
      windowNumber: window.windowNumber, context: nil, eventNumber: 2,
      clickCount: 1, pressure: 1)
    guard let mouseDown, let mouseUp else { return }
    NSApp.postEvent(mouseUp, atStart: false)
    window.sendEvent(mouseDown)
  }

  private func keyEvent(_ characters: String, keyCode: UInt16, in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: keyCode)!
  }
}

private enum HostedRemoteSyncFailure: Error {
  case timeout
}

@MainActor
private final class HostedRemoteSyncRowState: ObservableObject {
  @Published var model: GitPanelRemoteSyncModel
  @Published var context: ActionContextSnapshot

  init(model: GitPanelRemoteSyncModel, context: ActionContextSnapshot) {
    self.model = model
    self.context = context
  }
}

@MainActor
private struct HostedDynamicRemoteSyncRow: View {
  @ObservedObject var state: HostedRemoteSyncRowState
  let dispatchCaptured: GitPanelRemoteSyncDispatch

  var body: some View {
    GitPanelRemoteSyncRow(
      model: state.model,
      currentActionContext: { state.context },
      dispatchCaptured: dispatchCaptured)
  }
}

@MainActor
private final class RemotePickerPriorResponder: NSView {
  var keys: [String] = []
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) {
    keys.append(event.charactersIgnoringModifiers ?? "")
  }
}

@MainActor
private final class CursorRecordingGitButton: GitPanelActionButton {
  var recordedCursor: NSCursor?

  override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
    recordedCursor = cursor
    super.addCursorRect(rect, cursor: cursor)
  }
}
