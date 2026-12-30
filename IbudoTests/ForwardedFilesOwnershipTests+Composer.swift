import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

extension ForwardedFilesOwnershipTests {
  func testForwardedComposerPastesToOwnerAndRetriesOnlySubmittedIDs() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: rows)),
      .layout("reconnected", .init(rows: rows)),
    ])
    let socket = try TerminalAttachFixture(
      owner: owner.identity, capturesInput: true, holdPasteReplies: true)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: ServerComposerService.methods, remoteAdapter: adapter,
      usesSystemPasteboard: true)

    var notices: [String] = []
    graph.notifyComposerFailure = { notices.append($0) }
    graph.notifyCommentRemovalFailure = { notices.append($0) }
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let terminalID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    let ownerStore = try composerStore(rows)
    let ownerObserver = ComposerCommentObserver(
      service: composerService(owner), workspaceStore: ownerStore, didChange: {})
    ownerObserver.observe([tabID])
    defer { ownerObserver.observe([]) }
    ownerStore.selectedTabStore.updateComposerDraftBody("owner body", for: tabID)

    func dispatch(_ actionID: ActionID, payload: [String: ActionPayload] = [:])
      -> ActionDispatchResult
    {
      viewer.actionDispatcher.dispatch(
        .init(id: actionID, payload: payload), context: graph.actionContext())
    }
    XCTAssertEqual(
      dispatch("composer.set_draft", payload: ["text": .string("viewer body")]),
      .succeeded(.init(actionID: "composer.set_draft")))
    let sent = try composerComment(id: "sent", text: "Please review.")
    try await SharedComposerComments(service: composerService(owner)).add(sent, tabID: tabID)
    try await waitForFiles {
      self.composerDraft(ownerStore).sourceComments == [sent]
        && graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [sent]
    }
    XCTAssertEqual(composerDraft(ownerStore).bodyText, "owner body")
    XCTAssertEqual(graph.composerProjection(for: tabID)?.composerDraft.bodyText, "viewer body")

    _ = try XCTUnwrap(graph.selectedSurface())
    let handle = try XCTUnwrap(adapter.handles[terminalID])
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView?.addSubview(handle.view)
    handle.view.frame = try XCTUnwrap(window.contentView?.bounds)
    defer { handle.view.removeFromSuperview() }
    try await waitForFiles { handle.localServerSession?.acceptsInput == true }
    handle.localServerSession?.retryDelayUnit = .milliseconds(20)

    backUpGeneralPasteboard()
    let expected = try XCTUnwrap(graph.composerProjection(for: tabID)).composerDraft.renderableText
    adapter.confirmProgrammaticPaste = { _ in false }
    guard case .failed = dispatch("composer.send") else {
      return XCTFail("Declining Ghostty's paste confirmation did not fail delivery")
    }
    XCTAssertEqual(graph.composerProjection(for: tabID)?.composerDraft.renderableText, expected)
    XCTAssertTrue(socket.input(for: terminalID.rawValue).isEmpty)
    let declinedRemovals = await owner.composerRemovals
    XCTAssertTrue(declinedRemovals.isEmpty)

    let input = expected.replacingOccurrences(of: "\n", with: "\r")
    let sendRequest = ActionRequest(id: "composer.send")
    adapter.confirmProgrammaticPaste = { _ in true }
    let dropped = Task { try await viewer.actionDispatcher.dispatchAsync(sendRequest, context: graph.actionContext()) }
    try await waitForFiles { socket.input(for: terminalID.rawValue) == input }
    socket.finishPaste(.disconnect)
    guard case .failed(let failure) = try await dropped.value else {
      return XCTFail("Dropping the owner connection should leave the paste outcome unknown")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, ComposerSendDiagnosticCode.terminalPasteOutcomeUnknown.rawValue)
    let retained = try XCTUnwrap(graph.composerProjection(for: tabID))
    XCTAssertEqual(retained.composerDraft.bodyText, "viewer body")
    XCTAssertEqual(retained.composerDraft.sourceComments, [sent])
    XCTAssertEqual(AppShellComposerModel(projection: retained).inlineErrorText,
      "Paste outcome unknown. Check the terminal before resending.")
    XCTAssertEqual(notices.last, AppShellComposerModel(projection: retained).inlineErrorText)
    let droppedRemovals = await owner.composerRemovals
    XCTAssertTrue(droppedRemovals.isEmpty)
    try await waitForFiles { handle.localServerSession?.canTrackPaste == true }

    await owner.failNextComposerRemoval()
    await owner.pauseComposerRemoval()
    let acknowledged = Task {
      try await viewer.actionDispatcher.dispatchAsync(sendRequest, context: graph.actionContext())
    }
    try await waitForFiles { socket.input(for: terminalID.rawValue) == input + input }
    XCTAssertEqual(graph.composerProjection(for: tabID)?.composerDraft, retained.composerDraft)
    let preAckRemovals = await owner.composerRemovals
    XCTAssertTrue(preAckRemovals.isEmpty)
    socket.finishPaste(.acknowledge)
    let acknowledgedResult = try await acknowledged.value
    XCTAssertEqual(acknowledgedResult, .succeeded(.init(actionID: "composer.send")))
    try await owner.waitForComposer { $0.composerRemovals.count == 1 }
    let concurrent = try composerComment(id: "concurrent", text: "Another note.")
    try await SharedComposerComments(service: composerService(owner)).add(concurrent, tabID: tabID)
    guard case .unavailable(let pending) = dispatch("composer.send") else {
      return XCTFail("Composer sent again while removal was pending")
    }
    XCTAssertEqual(
      pending.diagnosticCode, ComposerSendDiagnosticCode.commentRemovalPending.rawValue)

    XCTAssertEqual(graph.composerProjection(for: tabID)?.composerDraft.bodyText, "")
    XCTAssertEqual(
      dispatch("composer.set_draft", payload: ["text": .string("next draft")]),
      .succeeded(.init(actionID: "composer.set_draft")))
    let row = try XCTUnwrap(viewer.remoteServers.snapshot?.servers.first)
    viewer.remoteServers.apply(
      try makeListing(owner, id: row.id, socketPath: "/fixture/reconnected.sock"),
      identity: .init(serverID: "viewer", epoch: "viewer-run"))
    try await waitForFiles {
      viewer.remoteServers.connectedGraph(for: owner.identity.serverID) != nil
    }
    let reconnected = try XCTUnwrap(viewer.remoteServers.activeGraph)
    XCTAssertTrue(reconnected === graph)
    XCTAssertEqual(composerDraft(reconnected.workspaceStore).bodyText, "next draft")
    XCTAssertTrue(reconnected.composerCommentObserver?.isRemoving(from: tabID) == true)
    try await owner.waitForComposer { $0.composerRemovals.count == 2 }
    await owner.resumeRequests()
    try await waitForFiles {
      self.composerDraft(ownerStore).sourceComments == [concurrent]
        && reconnected.composerProjection(for: tabID)?.composerDraft
          == .init(bodyText: "next draft", sourceComments: [concurrent])
    }
    let removals = await owner.composerRemovals
    XCTAssertEqual(removals, [["sent"], ["sent"]])
    XCTAssertTrue(notices.contains("Paste was delivered. Retrying removal of the sent comments."))
    XCTAssertEqual(
      socket.input(for: terminalID.rawValue), input + input)
    XCTAssertEqual(composerDraft(ownerStore).bodyText, "owner body")

    reconnected.workspaceStore.selectedTabStore.updateComposerDraftBody("clear me", for: tabID)
    XCTAssertEqual(
      reconnected.dispatch(.init(id: "composer.clear")),
      .succeeded(.init(actionID: "composer.clear")))
    try await waitForFiles {
      self.composerDraft(ownerStore).sourceComments.isEmpty
        && reconnected.composerProjection(for: tabID)?.composerDraft == .init()
    }
    let allRemovals = await owner.composerRemovals
    XCTAssertEqual(allRemovals, [["sent"], ["sent"], ["concurrent"]])
  }

  func testLateComposerAcknowledgementClearsWarningAndOnlySubmittedContent() async throws {
    try await withAcknowledgedComposer(
      pasteAcknowledgementTimeout: .milliseconds(50)
    ) { graph, socket, terminalID, tabID, owner in
      let send = ActionRequest(id: "composer.send")
      let sent = try composerComment(id: "sent", text: "Sent note")
      let new = try composerComment(id: "new", text: "New note")
      let comments = SharedComposerComments(service: composerService(owner))
      var expectedInput = ""
      for editedBody in [nil, "edited while waiting"] {
        graph.workspaceStore.selectedTabStore.updateComposerDraftBody("submitted", for: tabID)
        try await comments.add(sent, tabID: tabID)
        try await waitForFiles {
          graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [sent]
        }
        let draft = try XCTUnwrap(graph.composerProjection(for: tabID)?.composerDraft)
        expectedInput += draft.renderableText.replacingOccurrences(of: "\n", with: "\r")
        let expected = expectedInput
        let delivery = Task { try await graph.dispatchAsync(send) }
        try await waitForFiles { socket.input(for: terminalID.rawValue) == expected }
        if let editedBody {
          graph.workspaceStore.selectedTabStore.updateComposerDraftBody(editedBody, for: tabID)
          try await comments.add(new, tabID: tabID)
        }
        try await waitForFiles {
          graph.composerProjection(for: tabID)?.presentation.sendError
            == .deliveryFailed(diagnosticCode: .terminalPasteOutcomeUnknown)
        }
        let waiting = try XCTUnwrap(graph.composerProjection(for: tabID))
        XCTAssertEqual(
          AppShellComposerModel(projection: waiting).inlineErrorText,
          ComposerSendDiagnosticCode.pasteOutcomeUnknownMessage)
        XCTAssertTrue(waiting.presentation.sendPending)
        guard case .unavailable(let reason) = graph.dispatch(send) else {
          return XCTFail("A second send was allowed while the paste was pending")
        }
        XCTAssertEqual(reason.diagnosticCode, ComposerSendDiagnosticCode.sendPending.rawValue)
        XCTAssertEqual(socket.input(for: terminalID.rawValue), expected)
        socket.finishPaste(.acknowledge)
        let result = try await delivery.value
        XCTAssertEqual(result, .succeeded(.init(actionID: send.id)))
        let remaining = ComposerDraft(
          bodyText: editedBody ?? "", sourceComments: editedBody == nil ? [] : [new])
        try await waitForFiles {
          guard let projection = graph.composerProjection(for: tabID) else { return false }
          return projection.composerDraft == remaining && projection.presentation.sendError == nil
            && !projection.presentation.sendPending
        }
      }
      let removals = await owner.composerRemovals
      XCTAssertEqual(removals, [["sent"], ["sent"]])
    }
  }

  func testOversizedComposerPasteKeepsDraftAndTerminalStream() async throws {
    try await withAcknowledgedComposer { graph, socket, terminalID, tabID, owner in
      let store = graph.workspaceStore.selectedTabStore
      let comment = try composerComment(id: "sent", text: "Keep this note")
      try await SharedComposerComments(service: composerService(owner)).add(comment, tabID: tabID)
      try await waitForFiles {
        graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [comment]
      }
      store.updateComposerDraftBody(String(repeating: "x", count: 3 * 1024 * 1024), for: tabID)
      let draft = try XCTUnwrap(graph.composerProjection(for: tabID)?.composerDraft)
      let send = ActionRequest(id: "composer.send")
      guard case .failed(let failure) = try await graph.dispatchAsync(send) else {
        return XCTFail("An oversized paste should fail before reaching the owner")
      }
      XCTAssertEqual(
        failure.diagnostic.diagnosticCode, ComposerSendDiagnosticCode.terminalPasteTooLarge.rawValue)
      let rejected = try XCTUnwrap(graph.composerProjection(for: tabID))
      XCTAssertTrue(rejected.composerDraft == draft)
      XCTAssertEqual(
        AppShellComposerModel(projection: rejected).inlineErrorText, "Paste is too large to send.")
      let removals = await owner.composerRemovals
      XCTAssertTrue(removals.isEmpty)
      XCTAssertTrue(socket.input(for: terminalID.rawValue).isEmpty)
      XCTAssertEqual(socket.detaches, 0)
      let attachCount = socket.attaches.count

      store.updateComposerDraftBody("small", for: tabID)
      XCTAssertEqual(graph.dispatch(send), .succeeded(.init(actionID: send.id)))
      try await waitForFiles { !socket.input(for: terminalID.rawValue).isEmpty }
      socket.finishPaste(.acknowledge)
      try await waitForFiles { graph.composerProjection(for: tabID)?.composerDraft == .init() }
      XCTAssertEqual(socket.attaches.count, attachCount)
    }
  }

  private func withAcknowledgedComposer(
    pasteAcknowledgementTimeout: Duration = .seconds(5),
    _ run: (
      ForwardedWorkspaceGraph, TerminalAttachFixture, PaneContentID, WorkspaceTabID, FilesOwnerFixture
    ) async throws -> Void
  ) async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: try Self.workspaceRows()))
    ])
    let socket = try TerminalAttachFixture(
      owner: owner.identity, capturesInput: true, holdPasteReplies: true)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: ServerComposerService.methods, remoteAdapter: adapter,
      usesSystemPasteboard: true)
    graph.notifyComposerFailure = { _ in }
    graph.notifyCommentRemovalFailure = { _ in }
    adapter.confirmProgrammaticPaste = { _ in true }
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    store.updateComposerPresentation(.init(isVisible: true), for: tabID)
    let terminalID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    _ = try XCTUnwrap(graph.selectedSurface())
    let handle = try XCTUnwrap(adapter.handles[terminalID])
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView?.addSubview(handle.view)
    handle.view.frame = try XCTUnwrap(window.contentView?.bounds)
    defer { handle.view.removeFromSuperview() }
    try await waitForFiles { handle.localServerSession?.canTrackPaste == true }
    handle.localServerSession?.pasteAcknowledgementTimeout = pasteAcknowledgementTimeout
    backUpGeneralPasteboard()
    try await run(graph, socket, terminalID, tabID, owner)
  }

  func testForwardedComposerKeepsDraftAndDrawerAcrossOwnerEpochChange() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(replies: [.layout("remote", .init(rows: rows))])
    let restarted = FilesOwnerFixture(
      replies: [.layout("restarted", .init(rows: rows))],
      identity: .init(serverID: owner.identity.serverID, epoch: "new-epoch"))
    let methods = ServerComposerService.methods
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: methods, reconnect: (restarted, methods))
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    let presentation = ComposerPresentationState(
      isVisible: true, drawerState: .expanded, focusRequestNonce: 1)
    store.updateComposerDraftBody("unsent", for: tabID)
    store.updateComposerPresentation(presentation, for: tabID)
    let oldComment = try composerComment(id: "old", text: "Old epoch")
    let newComment = try composerComment(id: "new", text: "New epoch")
    try await SharedComposerComments(service: composerService(owner)).add(oldComment, tabID: tabID)
    try await SharedComposerComments(service: composerService(restarted)).add(newComment, tabID: tabID)
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [oldComment] }

    let row = try XCTUnwrap(viewer.remoteServers.snapshot?.servers.first)
    viewer.remoteServers.apply(
      try makeListing(restarted, id: row.id),
      identity: .init(serverID: "viewer", epoch: "viewer-run"))
    try await waitForFiles { viewer.remoteServers.activeGraph.map { $0 !== graph } == true }
    let replacement = try XCTUnwrap(viewer.remoteServers.activeGraph)
    try await waitForFiles {
      self.composerDraft(replacement.workspaceStore).sourceComments == [newComment]
    }
    XCTAssertEqual(composerDraft(replacement.workspaceStore).bodyText, "unsent")
    XCTAssertEqual(replacement.composerProjection(for: tabID)?.presentation, presentation)
  }

  func testForwardedComposerDisablesSendUntilReselectedTabLoadsComments() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: try SessionRestoreFixture.validTwoTabRows()))
    ])
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: ServerComposerService.methods)
    var notices: [String] = []
    graph.notifyComposerFailure = { notices.append($0) }
    graph.notifyCommentRemovalFailure = { _ in }
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    store.updateComposerDraftBody("unsent", for: tabID)
    let comment = try composerComment(id: "shared", text: "Owner comment")
    try await SharedComposerComments(service: composerService(owner)).add(comment, tabID: tabID)
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [comment] }

    await owner.pauseComposerList()
    _ = store.selectTab("tab-b")
    graph.refreshProjection()
    _ = store.selectTab(tabID)
    graph.refreshProjection()
    try await owner.waitForComposer { $0.isComposerListPaused }
    XCTAssertTrue(composerDraft(graph.workspaceStore).sourceComments.isEmpty)

    let request = ActionRequest(id: "composer.send")
    graph.claimComposerFocus(in: tabID)
    let context = graph.actionContext()
    XCTAssertTrue(context.composerFocused)
    guard case .unavailable(let reason) = viewer.actionDispatcher.availability(request, context: context)
    else { return XCTFail("Send was available before the owner returned the comment list") }
    XCTAssertEqual(reason.diagnosticCode, ComposerSendDiagnosticCode.commentsLoading.rawValue)
    let pendingProjection = try XCTUnwrap(graph.composerProjection(for: tabID))
    XCTAssertFalse(AppShellComposerModel(projection: pendingProjection).canSend)

    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
      characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    let key = try XCTUnwrap(ShortcutEventAdapter.keyEvent(from: event))
    var result: ActionDispatchResult?
    XCTAssertEqual(
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: event, keyEvent: key, runtime: viewer.commandRoutingRuntime,
        routeContext: .init(
          activeContexts: [.composer, .workspaceTab, .workspace], composerFocused: true,
          actionContext: context),
        postDispatchObserver: { _, dispatched in result = dispatched }),
      .dispatch(request, context))
    try await waitForFiles { result == .unavailable(reason) }
    XCTAssertEqual(notices, ["Composer comments are still loading."])
    XCTAssertEqual(composerDraft(graph.workspaceStore).bodyText, "unsent")

    await owner.resumeRequests()
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [comment] }
    let readyProjection = try XCTUnwrap(graph.composerProjection(for: tabID))
    XCTAssertTrue(AppShellComposerModel(projection: readyProjection).canSend)
    XCTAssertEqual(
      viewer.actionDispatcher.availability(request, context: graph.actionContext()), .available)
  }

  func testAnOfflineForwardedComposerKeepsItsCommentsAndTakesTheKeyboard() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: try SessionRestoreFixture.validTwoTabRows()))
    ])
    let (_, graph) = try await makeRuntime(owner: owner, methods: ServerComposerService.methods)
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let comment = try composerComment(id: "shared", text: "Owner comment")
    try await SharedComposerComments(service: composerService(owner)).add(comment, tabID: tabID)
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [comment] }

    graph.suspend()

    let projection = try XCTUnwrap(graph.composerProjection(for: tabID))
    XCTAssertEqual(projection.composerDraft.sourceComments, [comment])
    XCTAssertTrue(projection.commentsReady)
    let model = AppShellComposerModel(projection: projection)
    XCTAssertFalse(model.canSend)
    XCTAssertEqual(model.targetDetail, "Linked server offline.")
    graph.claimComposerFocus(in: tabID)
    XCTAssertTrue(graph.actionContext().composerFocused)
    XCTAssertTrue(graph.showsContent(for: "composer.toggle"))
    graph.removeComposerSourceComments([comment.id], tabID: tabID)
    XCTAssertEqual(graph.composerCommentObserver?.isRemoving(from: tabID), false)
  }

  func testForwardedComposerAppliesOwnerCommentEditKeepingIDAndPosition() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: try SessionRestoreFixture.validTwoTabRows()))
    ])
    let (_, graph) = try await makeRuntime(owner: owner, methods: ServerComposerService.methods)
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    let first = try composerComment(id: "first", text: "One")
    let second = try composerComment(id: "second", text: "Two")
    let comments = SharedComposerComments(service: composerService(owner))
    try await comments.add(first, tabID: tabID)
    try await comments.add(second, tabID: tabID)
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [first, second] }

    try await comments.update(id: first.id, commentText: "Edited", tabID: tabID)
    let edited = try first.updatingCommentText("Edited")
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [edited, second] }
    let updates = await owner.composerUpdates
    XCTAssertEqual(updates, [["first", "Edited"]])
  }

  func testForwardedComposerDropsListReplyAfterSwitchAndCancelsOnRetire() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: try Self.workspaceRows()))
    ])
    let comments = SharedComposerComments(service: composerService(owner))
    let tabID: WorkspaceTabID = "files-tab"
    let stale = try composerComment(id: "stale", text: "Old selection")
    let fresh = try composerComment(id: "fresh", text: "Current selection")
    try await comments.add(stale, tabID: tabID)
    await owner.pauseComposerList()
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: ServerComposerService.methods)
    let store = graph.workspaceStore.selectedTabStore
    var projected: [[ComposerSourceComment]] = []
    let token = store.observeComposerComments { _ in
      projected.append(self.composerDraft(graph.workspaceStore).sourceComments)
    }
    defer { store.removeComposerCommentObserver(token) }
    try await owner.waitForComposer { $0.isComposerListPaused }
    viewer.remoteServers.activateLocal()
    try await comments.remove(ids: [stale.id], tabID: tabID)
    try await comments.add(fresh, tabID: tabID)
    await owner.resumeRequests()
    graph.isDisplayed = true
    try await waitForFiles { self.composerDraft(graph.workspaceStore).sourceComments == [fresh] }
    XCTAssertFalse(projected.contains([stale]))
    try await owner.waitForComposer { $0.requests.contains("changes.wait") }
    graph.retire()
    try await owner.waitForComposer { $0.composerWaitCancelled }
  }

  func testForwardedComposerKeepsCommentsWhenPasteFailsAndRestoresOnlyDisplayedFocus() async throws
  {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", .init(rows: try Self.workspaceRows()))
    ])
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: ServerComposerService.methods, remoteAdapter: adapter)
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    graph.notifyComposerFailure = { _ in }
    graph.notifyCommentRemovalFailure = { _ in }
    let paneID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    let comment = try composerComment(id: "shared", text: "Owner comment")
    try await SharedComposerComments(service: composerService(owner)).add(comment, tabID: tabID)
    try await waitForFiles {
      graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [comment]
    }
    let send = graph.dispatch(.init(id: "composer.send"))
    guard case .unavailable = send else { return XCTFail("Paste unexpectedly succeeded") }
    XCTAssertEqual(graph.composerProjection(for: tabID)?.composerDraft.sourceComments, [comment])
    let removals = await owner.composerRemovals
    XCTAssertTrue(removals.isEmpty)

    _ = graph.dispatch(.init(id: "composer.toggle"))
    XCTAssertTrue(graph.actionContext().composerFocused)
    XCTAssertFalse(graph.paneHasKeyboardFocus(paneID, in: tabID))
    _ = graph.dispatch(.init(id: "composer.toggle"))
    XCTAssertFalse(graph.actionContext().composerFocused)
    XCTAssertTrue(graph.paneHasKeyboardFocus(paneID, in: tabID))
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, paneID)
    _ = graph.dispatch(.init(id: "composer.toggle"))
    viewer.remoteServers.activateLocal()
    let before = adapter.focusedPaneContentIDs
    graph.restoreComposerFocus(in: tabID)
    XCTAssertEqual(adapter.focusedPaneContentIDs, before)
  }

  func testCommentsThatCannotBeListedAreNotShownAsLoading() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(replies: [.layout("remote", .init(rows: rows))])
    await owner.setUnreachable()
    let store = try composerStore(rows)
    let observer = ComposerCommentObserver(
      service: composerService(owner), workspaceStore: store, didChange: {})
    let projection = try XCTUnwrap(store.selectedTabStore.selectedTabComposerProjection)
    XCTAssertFalse(observer.updatingCommentReadiness(projection).commentsFailed)
    observer.observe([projection.workspaceTabID])
    defer { observer.observe([]) }
    try await waitForFiles { observer.updatingCommentReadiness(projection).commentsFailed }
  }

  func testComposerRemovalWithEqualIDsIsScopedToOneOwner() async throws {
    let rows = try Self.workspaceRows()
    let ownerA = FilesOwnerFixture(replies: [.layout("remote", .init(rows: rows))])
    let ownerB = FilesOwnerFixture(replies: [], identity: .init(serverID: "other", epoch: "epoch"))
    let (viewer, graph) = try await makeRuntime(
      owner: ownerA, methods: ServerComposerService.methods)
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let otherStore = try composerStore(rows)
    let otherObserver = ComposerCommentObserver(
      service: composerService(ownerB), workspaceStore: otherStore, didChange: {})
    otherObserver.observe([tabID])
    defer { otherObserver.observe([]) }
    let a = try composerComment(id: "same", text: "Owner A")
    let b = try composerComment(id: "same", text: "Owner B")
    try await SharedComposerComments(service: composerService(ownerA)).add(a, tabID: tabID)
    try await SharedComposerComments(service: composerService(ownerB)).add(b, tabID: tabID)
    try await waitForFiles {
      graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [a]
        && self.composerDraft(otherStore).sourceComments == [b]
    }
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        .init(id: "command_palette.open"), context: graph.actionContext()),
      .succeeded(.init(actionID: "command_palette.open")))
    let palette = viewer.commandPaletteController
    palette.updateQuery("Owner A")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.title, "Owner A")
    XCTAssertEqual(palette.selectedRow?.secondaryActions.first?.actionID, "composer.comment.delete")
    palette.openActionList()
    palette.runActionListSelected()
    try await waitForFiles {
      graph.composerProjection(for: tabID)?.composerDraft.sourceComments == []
    }
    XCTAssertEqual(composerDraft(otherStore).sourceComments, [b])
    let otherRemovals = await ownerB.composerRemovals
    XCTAssertTrue(otherRemovals.isEmpty)
  }

  func testForwardedSnippetPasteAppendsToTheFocusedComposerOnly() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", .init(rows: try SessionRestoreFixture.validTwoTabRows()))],
      snippetTitle: "Owner snippet")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedWorkspacePanels.snippetsMethods.union(
        ForwardedWorkspacePanels.snippetReadMethods))
    try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    store.updateComposerDraftBody("draft ", for: tabID)
    let request = ActionRequest(
      id: "snippet.paste", payload: ["snippet_id": .string("same-snippet")])
    func paste(_ context: ActionContextSnapshot) async throws -> ActionDispatchResult {
      try await viewer.actionDispatcher.dispatchAsync(request, context: context)
    }

    graph.claimComposerFocus(in: tabID)
    let focused = graph.actionContext()
    XCTAssertTrue(focused.composerFocused)
    let pasted = try await paste(focused)
    XCTAssertEqual(pasted, .succeeded(.init(actionID: "snippet.paste")))
    XCTAssertEqual(composerDraft(graph.workspaceStore).bodyText, "draft body")

    let paneID = try XCTUnwrap(focused.selectedPane?.id)
    _ = graph.claimFocus(paneID, in: tabID)
    let released = try await paste(focused)
    guard case .unavailable(let releasedReason) = released else {
      return XCTFail("Paste reached a composer that no longer had focus")
    }
    XCTAssertEqual(releasedReason.diagnosticCode, "missing_composer_target")

    graph.claimComposerFocus(in: tabID)
    let stale = graph.actionContext()
    _ = store.selectTab("tab-b")
    graph.refreshProjection()
    let switched = try await paste(stale)
    guard case .unavailable(let switchedReason) = switched else {
      return XCTFail("Paste reached a composer on a tab that is no longer selected")
    }
    XCTAssertEqual(switchedReason.diagnosticCode, "missing_composer_target")
    XCTAssertEqual(store.tabs.first { $0.id == tabID }?.composerState.composerDraft.bodyText, "draft body")
  }

  private func composerStore(_ rows: SessionRowSnapshot) throws -> WorkspaceStore {
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/remote-home")
      .plan(from: rows)
    return WorkspaceStore(
      restoredWorkspaces: try XCTUnwrap(AppShellRestorer.restoredWorkspaceRecords(from: plan)),
      selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID)
  }

  private func composerService(_ owner: FilesOwnerFixture) -> ServerComposerService {
    ServerComposerService(client: .init(transport: owner), identity: owner.identity)
  }

  private func composerDraft(_ store: WorkspaceStore) -> ComposerDraft {
    store.selectedTabStore.selectedTabComposerState?.composerDraft ?? .init()
  }

  private func composerComment(id: String, text: String) throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: .init(id), location: .ownerFile(.init(path: "/repo/file", rootPath: "/repo")),
      lineRange: .init(startLine: 1, endLine: 1), selectedText: "line", commentText: text)
  }
}
