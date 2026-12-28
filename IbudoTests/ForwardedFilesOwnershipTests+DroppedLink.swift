import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// An action still running on another Mac when its link drops, or when the user goes back to this Mac.
extension ForwardedFilesOwnershipTests {
  private enum Leaving: CaseIterable { case linkDrops, userSwitches }

  private func leave(
    _ leaving: Leaving, _ viewer: IbudoRuntime, _ owner: FilesOwnerFixture
  ) throws {
    guard leaving == .linkDrops else { return viewer.remoteServers.activateLocal() }
    let row = try XCTUnwrap(viewer.remoteServers.snapshot?.servers.first)
    viewer.remoteServers.apply(
      try makeListing(owner, id: row.id, status: "offline"),
      identity: .init(serverID: "viewer", epoch: "viewer-run"))
  }

  func testAPaletteActionIsSettledWhenItsServerIsLeftWhileItRuns() async throws {
    for leaving in Leaving.allCases {
      for refusal in ["storage_unavailable", nil] {
        let label = "\(leaving), \(refusal ?? "succeeds")"
        let owner = FilesOwnerFixture(replies: [
          .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
        ])
        let (viewer, graph) = try await makeRuntime(owner: owner)
        _ = try XCTUnwrap(graph.selectedSurface())
        let server = try XCTUnwrap(paneServer)
        server.refusal = refusal
        server.holdsReplies = true
        let palette = await openForwardedPalette(viewer, query: "Split Right")
        let refusals = PaletteRefusals(palette)
        XCTAssertEqual(palette.selectedRow?.actionID, "pane.split_right")

        palette.runSelected()
        try await waitForFiles { !server.received.isEmpty }
        try leave(leaving, viewer, owner)
        server.releaseReplies()
        await palette.waitForPendingDispatchForTesting()

        XCTAssertEqual(refusals.messages.count, refusal == nil ? 0 : 1, label)
        XCTAssertFalse(palette.isOpen, label)
        if refusal == nil {
          try await waitForFiles {
            (try? viewer.commandUsageStore.usageEntry(actionID: "pane.split_right"))?.useCount == 1
          }
        }
      }
    }
  }

  /// Tells when the action's result is in, just before the code under test decides whether to show it.
  private func finishing(_ finished: XCTestExpectation) -> ActionDispatchTraceContext {
    ActionDispatchTraceContext(appendActivity: { _, _, _, _ in
      finished.fulfill()
      return nil
    })
  }

  func testACloseThatFailsIsToldWhenTheLinkDropsButNotAfterASwitch() async throws {
    for leaving in Leaving.allCases {
      let owner = FilesOwnerFixture(replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true)))
      ])
      let (viewer, graph) = try await makeRuntime(owner: owner)
      let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
      channel.refusal = "storage_unavailable"
      channel.holdReplies()
      let finished = expectation(description: "\(leaving)")
      var told: [String] = []
      XCTAssertNotNil(dispatchCloseActionIfAsync(
        ActionRequest(id: "pane.close"), context: graph.actionContext(), runtime: viewer,
        source: "menu", tracing: finishing(finished), refresh: {},
        showFailure: { told.append($0) }))
      try await waitForFiles { !channel.sent.isEmpty }
      try leave(leaving, viewer, owner)
      channel.releaseReplies()
      await fulfillment(of: [finished], timeout: 2)
      XCTAssertEqual(told.count, leaving == .linkDrops ? 1 : 0, "\(leaving)")
    }
  }

  func testAnNvimOpenThatFailsIsToldWhenTheLinkDropsButNotAfterASwitch() async throws {
    for leaving in Leaving.allCases {
      let owner = FilesOwnerFixture(replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
      ])
      await owner.refuseToolOpen("/repo/other.txt")
      await owner.pauseToolActions()
      let (viewer, graph) = try await makeRuntime(
        owner: owner, methods: Self.fileMethods.union(["tools.read", "tools.action"]))
      assertSucceeded(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar")))
      await owner.publishTools(hostToolSnapshot())
      try await waitForFiles { viewer.fileTreePanelPresentation().nvimOpenPayload != nil }
      let nvim = try XCTUnwrap(viewer.fileTreePanelPresentation().nvimOpenPayload)
      let finished = expectation(description: "\(leaving)")
      var told: [String] = []
      XCTAssertNotNil(dispatchFilesPanelNvimOpenIfAsync(
        ActionRequest(
          id: RemoteToolActions.openNvim,
          payload: nvim.merging([
            "remote_path": .string("/repo/other.txt"), "open_mode": .string("vertical_split"),
          ]) { _, new in new }),
        context: graph.actionContext(), runtime: viewer, tracing: finishing(finished),
        showFailure: { told.append($0) }))
      let sent = try await owner.waitForToolAction()
      XCTAssertTrue(sent, "\(leaving)")
      try leave(leaving, viewer, owner)
      await owner.resumeRequests()
      await fulfillment(of: [finished], timeout: 2)
      XCTAssertEqual(told.count, leaving == .linkDrops ? 1 : 0, "\(leaving)")
    }
  }

  func testASavedSnippetOrSSHProfileIsNotCalledAFailureWhenItsServerIsLeft() async throws {
    let panels = ForwardedWorkspacePanels.self
    for leaving in Leaving.allCases {
      for savesProfile in [true, false] {
        let owner = FilesOwnerFixture(
          replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
          snippetTitle: "Owner snippet")
        let (viewer, graph) = try await makeRuntime(
          owner: owner,
          methods: panels.profileListMethods.union(panels.snippetsMethods)
            .union(["ssh.profiles.create", "snippets.read", "snippets.update"]))
        try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }
        var request = ActionRequest(id: "snippet.update", payload: [
          "snippet_id": .string("same-snippet"), "title": .string("New"), "body": .string("body"),
        ])
        if savesProfile {
          assertSucceeded(graph.dispatch(ActionRequest(id: "ssh.open_create_profile_modal")))
          let editor = try XCTUnwrap(graph.panels.profileState.editor)
          editor.form.displayName = "New"
          editor.form.address = "fixture.invalid"
          request = try editor.actionRequest()
        }
        await owner.session.pauseNextPage(for: savesProfile ? "ssh.profiles.create" : "update")
        let action = request
        let saving = Task { try await graph.dispatchAsync(action) }
        for _ in 0..<200 where await owner.session.pausedPageMethod == nil {
          try await Task.sleep(for: .milliseconds(5))
        }
        let held = await owner.session.pausedPageMethod
        XCTAssertNotNil(held, "\(request.id) was not running")
        try leave(leaving, viewer, owner)
        await owner.session.resumePage()

        let saved = try await saving.value
        XCTAssertEqual(
          saved, .succeeded(ActionDispatchReceipt(actionID: request.id)), "\(leaving), \(request.id)")
      }
    }
  }

  /// A shortcut reports only this refusal for another Mac, so the failure's own code would be silent.
  func testAnSSHProfileActionThatFailsAfterItsServerIsLeftIsARemoteRefusal() async throws {
    let owner = FilesOwnerFixture(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
    ])
    let (viewer, graph) = try await makeRuntime(owner: owner)
    let handler = try XCTUnwrap(graph.panels.scopedHandler({ [self] request, _, _, _ in
      try leave(.linkDrops, viewer, owner)
      return .failed(
        ActionDispatchFailure(
          message: "Not confirmed.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id, domain: .ssh, severity: .error, recovery: .retryable,
            message: "Not confirmed.", diagnosticCode: "ssh_profile_action_failed")))
    }, for: "ssh.delete_profile"))

    let result = try await handler(
      ActionRequest(id: "ssh.delete_profile"), graph.actionContext(), .none, { $0() })

    XCTAssertEqual(result, .unavailable(ForwardedWorkspacePanels.unavailable))
  }
}
