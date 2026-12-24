import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class GestureFailurePresenterTests: ForwardedGitWorkspaceTestCase {
  func testGestureFailureUsesSafeCopyAndCoalescesRepeats() {
    var instant = ContinuousClock.now
    var titles: [String] = []
    var messages: [String] = []
    let presenter = GestureFailurePresenter(now: { instant }) { title, message in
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
      instant += .seconds(3)
      GestureFailurePresenter.report("timeout")
    }
    XCTAssertEqual(
      titles, ["Action not confirmed", "Action failed", "Action failed", "Action not confirmed"])
    XCTAssertEqual(messages, [
      "The server did not confirm the action in time. It may still finish.",
      "The workspace connection is unavailable.",
      "The action could not be completed.",
      "The server did not confirm the action in time. It may still finish.",
    ])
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

  func testGestureCompletionReportsOnceOnOwnerAndViewer() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let runtime = harness.viewer
    let context = runtime.currentActionContext()
    let request = ActionRequest(id: "workspace_tab.create")
    let commands = try XCTUnwrap(harness.writer.sessionCommands)
    let channel = RecordingCommandChannel.attach(to: commands)

    var messages: [String] = []
    var instant = ContinuousClock.now
    let presenter = GestureFailurePresenter(now: {
      // Count every delivery attempt, including repeats a production presenter would coalesce.
      instant += .seconds(3)
      return instant
    }) { _, message in messages.append(message) }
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
