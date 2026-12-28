import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class GestureFailurePresenterTests: ForwardedGitWorkspaceTestCase {
  func testGestureFailureUsesSafeCopyAndReportsEveryAttempt() {
    var titles: [String] = []
    var messages: [String] = []
    let presenter = GestureFailurePresenter { title, message in
      titles.append(title)
      messages.append(message)
    }
    GestureFailurePresenter.$override.withValue(presenter) {
      let refusal = ServerServiceError.remote(code: "timeout", message: "/private/secret")
      GestureFailurePresenter.report(TerminalLinkOpener.reason(refusal))
      GestureFailurePresenter.report("timeout")
      GestureFailurePresenter.report("session_unavailable")
      GestureFailurePresenter.report("disconnected")
      GestureFailurePresenter.report("unknown https://example.invalid/private")
      GestureFailurePresenter.report("timeout")
    }
    XCTAssertEqual(
      titles,
      [
        "Action not confirmed", "Action not confirmed", "Action failed", "Action not confirmed",
        "Action failed", "Action not confirmed",
      ])
    XCTAssertEqual(messages, [
      "The server did not confirm the action in time. It may still finish.",
      "The server did not confirm the action in time. It may still finish.",
      "The workspace connection is unavailable.",
      "The connection dropped before the server confirmed the action. Check before you repeat it.",
      "The action could not be completed.",
      "The server did not confirm the action in time. It may still finish.",
    ])
  }

  func testAFailedOpenNamesWhatWasClicked() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    GestureFailurePresenter.$override.withValue(presenter) {
      GestureFailurePresenter.report("link_not_found", link: "src/main.go")
      GestureFailurePresenter.report("link_is_directory", link: "src/main.go")
      GestureFailurePresenter.report("link_folder_outside_root", link: "/repo/docs/")
      GestureFailurePresenter.report("timeout", link: "main.go")
      GestureFailurePresenter.report("invalid_location", opening: "/repo/main.go")
      GestureFailurePresenter.report("source_pane_not_found", opening: "/repo/main.go")
      GestureFailurePresenter.report("command_failed", opening: "/repo/main.go")
      GestureFailurePresenter.report("timeout", opening: "/repo/main.go")
    }
    let unconfirmed = "The server did not confirm the action in time. It may still finish."
    XCTAssertEqual(messages, [
      "“main.go” was not found.",
      "“main.go” could not be opened as a file.",
      "“docs” is outside this pane's folder.",
      unconfirmed,
      "“main.go” could not be opened: its location is unavailable.",
      "“main.go” could not be opened: the pane or tab it came from was closed.",
      "“main.go” could not be opened.",
      unconfirmed,
    ])
  }

  func testCancellingFromThePaletteIsNotReported() {
    var reports: [String] = []
    let presenter = GestureFailurePresenter { title, message in reports.append("\(title): \(message)") }
    GestureFailurePresenter.$override.withValue(presenter) {
      GestureFailurePresenter.reportPaletteRefusal("Cancelled.", "ssh_secret_insertion_cancelled")
      GestureFailurePresenter.reportPaletteRefusal("Check the branch.", "github_checkout_cancelled")
      GestureFailurePresenter.reportPaletteRefusal("Still open?", "close_not_applied")
    }
    XCTAssertEqual(
      reports, ["Action not confirmed: Check the branch.", "Action not confirmed: Still open?"])
  }

  func testUnwaitedWorkSaysWhatFailedUnlessOnlyTheReplyWasLost() async {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    await GestureFailurePresenter.$override.withValue(presenter) {
      let sentence = "The remote helper could not be restarted."
      await GestureFailurePresenter.reporting(sentence) {}
      await GestureFailurePresenter.reporting(sentence) {
        throw ServerServiceError.remote(code: "ssh_failed", message: "/private/secret")
      }
      await GestureFailurePresenter.reporting(sentence) { throw ServerServiceError.timeout }
    }
    XCTAssertEqual(messages, [
      "The remote helper could not be restarted.",
      "The server did not confirm the action in time. It may still finish.",
    ])
  }

  /// Menus and the tab strip show a failed close themselves. A key has nobody else to say it.
  func testACloseFromAKeyThatTheServerDoesNotConfirmIsReported() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    GestureFailurePresenter.$override.withValue(presenter) {
      for (action, source, code) in [
        ("workspace_tab.close", "shortcut", "timeout"),
        ("pane.close", "shortcut", "close_not_applied"),
        ("workspace_tab.close", "shortcut", "last_workspace_tab"),
        ("workspace_tab.close", "menu", "disconnected"),
      ] {
        GestureFailurePresenter.reportDispatch(
          .unavailable(ActionUnavailable(reason: "", diagnosticCode: code)),
          action: ActionID(action), source: source, reportsRemoteRefusal: false)
      }
    }
    XCTAssertEqual(
      messages,
      [
        "The server did not confirm the action in time. It may still finish.",
        ImagePasteNotificationService.closeUnconfirmed,
      ])
  }

  func testARenameFromAKeyThatCannotHappenSaysWhy() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    GestureFailurePresenter.$override.withValue(presenter) {
      for (action, code) in [
        ("workspace.open_rename_modal", "protected_default_workspace"),
        ("pane.rename", "workspace_tab_not_found"),
      ] {
        GestureFailurePresenter.reportDispatch(
          .unavailable(ActionUnavailable(reason: "", diagnosticCode: code)),
          action: ActionID(action), source: "shortcut", reportsRemoteRefusal: false)
      }
    }
    XCTAssertEqual(
      messages,
      [
        "The default workspace cannot be renamed or deleted.",
        "The item you acted on is no longer available.",
      ])
  }

  /// The palette reports what its dispatch returned, so only a later failure is left to report.
  func testWorkStartedFromThePaletteStillReportsItsLaterFailure() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let runtime = harness.viewer
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    await GestureFailurePresenter.$override.withValue(presenter) {
      for source in ["command_palette", "local_control"] {
        var work: Task<Void, Never>?
        _ = RuntimeLaunchBootstrap.dispatchWithTrace(
          ActionRequest(id: "ssh.retry_remote_helper"), context: runtime.currentActionContext(),
          runtime: runtime.commandRoutingRuntime, source: source,
          perform: {
            GestureFailurePresenter.report("internal_error")
            work = Task {
              await GestureFailurePresenter.reporting("Later, from \(source).") {
                throw ServerServiceError.remote(code: "ssh_failed", message: "")
              }
            }
            return .succeeded(ActionDispatchReceipt(actionID: "ssh.retry_remote_helper"))
          })
        await work?.value
      }
    }
    XCTAssertEqual(messages, ["Later, from command_palette."])
  }

  func testOnlyAFailedReconnectFromAKeyIsReported() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    GestureFailurePresenter.$override.withValue(presenter) {
      for code in ["ssh_reconnect_unavailable", "ssh_reconnect_failed"] {
        GestureFailurePresenter.reportDispatch(
          .unavailable(ActionUnavailable(reason: "", diagnosticCode: code)),
          action: "ssh.reconnect_pane", source: "shortcut", reportsRemoteRefusal: false)
      }
    }
    XCTAssertEqual(messages, [SSHReconnectFailure.message])
  }

  func testARefusalTheWorkspaceReportsIsNotReportedAgain() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    let refusal = ForwardedWorkspaceGraph.gitUnavailable
    XCTAssertTrue(refusal.isRemoteWorkspaceRefusal)
    GestureFailurePresenter.$override.withValue(presenter) {
      GestureFailurePresenter.reportDispatch(
        .unavailable(refusal), action: "git.commit", source: "shortcut", reportsRemoteRefusal: true)
    }
    XCTAssertEqual(messages, [])
  }

  func testLocalPreconditionFromADispatchStaysSilent() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    GestureFailurePresenter.$override.withValue(presenter) {
      for code in ["pane_adjacent_target_missing", "session_unavailable", "internal_error"] {
        GestureFailurePresenter.reportDispatch(
          .unavailable(ActionUnavailable(reason: "", diagnosticCode: code)),
          action: "pane.move_left", source: "shortcut", reportsRemoteRefusal: false)
      }
    }
    XCTAssertEqual(
      messages, ["The workspace connection is unavailable.", "The action could not be completed."])
  }

  func testARefusedCommitOrPushShowsItsReason() {
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    GestureFailurePresenter.$override.withValue(presenter) {
      for action: ActionID in ["git.commit", "git.push"] {
        GestureFailurePresenter.reportDispatch(
          .unavailable(ActionUnavailable(
            reason: "A Git file operation is pending.", diagnosticCode: "git_file_operation_pending")),
          action: action, source: "git_panel", reportsRemoteRefusal: false)
      }
    }
    XCTAssertEqual(
      messages, ["A Git file operation is pending.", "A Git file operation is pending."])
  }

  func testAnUnconfirmedPullRequestResultIsNotCalledAFailure() {
    var titles: [String] = []
    let presenter = GestureFailurePresenter { title, _ in titles.append(title) }
    GestureFailurePresenter.$override.withValue(presenter) {
      for code in ["github_merge_unresolved", "github_checkout_uncertain", "github_merge_not_applied"] {
        GestureFailurePresenter.reportAfterReturn(
          .unavailable(ActionUnavailable(reason: "Reason.", diagnosticCode: code)))
      }
    }
    XCTAssertEqual(titles, ["Action not confirmed", "Action not confirmed", "Action failed"])
  }

  func testGestureCompletionReportsOnceOnOwnerAndViewer() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let runtime = harness.viewer
    let context = runtime.currentActionContext()
    let request = ActionRequest(id: "workspace_tab.create")
    let commands = try XCTUnwrap(harness.writer.sessionCommands)
    let channel = RecordingCommandChannel.attach(to: commands)

    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    try await GestureFailurePresenter.$override.withValue(presenter) {
      harness.writer.sessionCommands = nil
      let unsent = RuntimeLaunchBootstrap.dispatchWithTrace(
        request, context: context, runtime: runtime.commandRoutingRuntime,
        source: "workspace_tab_strip")
      guard case .unavailable = unsent else { return XCTFail("Expected an unsent command") }
      XCTAssertTrue(channel.sent.isEmpty)
      XCTAssertEqual(messages, ["The workspace connection is unavailable."])

      harness.writer.sessionCommands = commands
      channel.refusal = "cwd_unavailable"
      assertSuccess(RuntimeLaunchBootstrap.dispatchWithTrace(
        request, context: context, runtime: runtime.commandRoutingRuntime,
        source: "workspace_tab_strip"))
      try await eventually { messages.count >= 2 }
      XCTAssertEqual(channel.sent.count, 1)
      XCTAssertEqual(messages.last, "The folder or file location is unavailable.")

      let fixture = try await makeLocalGitFixture()
      let graph = try fixture.activateRemote()
      assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
      try await waitUntil { graph.actionContext().repo?.hasUnstagedChanges == true }
      let device = graph.serveDiffOpens()
      device.reply = .failure(ServerServiceError.remote(code: "git_timeout", message: "/private/repo"))
      let viewerActivity = try fixture.runtime.activityEventStore.recent(limit: 50)
      let diff = ActionRequest(id: "git.open_diff_pane")
      assertSuccess(graph.dispatch(diff))
      try await eventually { messages.count >= 3 }
      XCTAssertEqual(device.requests.count, 1)
      XCTAssertEqual(try fixture.runtime.activityEventStore.recent(limit: 50), viewerActivity)

      device.reply = .success(DiffOpenResult(paneID: "missing-pane", slotID: "slot", reused: false))
      var result: ActionDispatchResult?
      dispatchCapturedGitPanelAction(
        diff, context: graph.actionContext(), runtime: fixture.runtime,
        tracing: ActionDispatchTraceContext(), completion: { result = $0 })
      try await eventually { result != nil }
      guard case .unavailable = result else { return XCTFail("Expected a missing pane") }
      XCTAssertEqual(device.requests.count, 2)
      XCTAssertEqual(messages, [
        "The workspace connection is unavailable.",
        "The folder or file location is unavailable.",
        "The diff could not be opened.",
        "The new item has not appeared yet. It may still arrive.",
      ])
    }
    try await harness.stop()
  }

  func testExistingFeedbackPathsDoNotPostAgain() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let runtime = harness.viewer
    let context = runtime.currentActionContext()
    let refusal = ActionDispatchResult.unavailable(
      ActionUnavailable(reason: "/private/path", diagnosticCode: "timeout"))
    var messages: [String] = []
    let presenter = GestureFailurePresenter { _, message in messages.append(message) }
    try await GestureFailurePresenter.$override.withValue(presenter) {
      let exclusions: [(String, ActionID)] = [
        ("command_palette", "workspace_tab.create"), ("local_control", "workspace_tab.create"),
        ("ssh_ui", "ssh.connect_profile"), ("menu", "pane.close"), ("menu", "workspace.delete"),
      ]
      for (source, id) in exclusions {
        let result = RuntimeLaunchBootstrap.dispatchWithTrace(
          ActionRequest(id: id), context: context, runtime: runtime.commandRoutingRuntime,
          source: source, perform: {
            if source == "command_palette" || source == "local_control" {
              GestureFailurePresenter.report(refusal)
            }
            return refusal
          })
        XCTAssertEqual(result, refusal)
      }

      runtime.paneCreateServer.refusal = "stale_revision"
      let sshResult = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
        SSHProfileActionFixture.request(), context: context, runtime: runtime.commandRoutingRuntime,
        source: "ssh_ui")
      guard case .unavailable(let sshRefusal) = sshResult else {
        return XCTFail("Expected the SSH panel's inline refusal")
      }
      XCTAssertEqual(sshRefusal.diagnosticCode, "stale_revision")

      let offline = ForwardedWorkspaceGraph.offlineAction
      let result = RuntimeLaunchBootstrap.dispatchWithTrace(
        ActionRequest(id: "workspace_tab.create"), context: context,
        runtime: runtime.commandRoutingRuntime, source: "shortcut", reportsRemoteRefusal: true,
        perform: { .unavailable(offline) })
      XCTAssertEqual(result, .unavailable(offline))
      GestureFailurePresenter.report(TerminalLinkOpener.reason(CancellationError()))
      XCTAssertTrue(messages.isEmpty, "\(messages)")
    }
    try await harness.stop()
  }
}
