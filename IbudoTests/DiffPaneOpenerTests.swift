import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class DiffPaneOpenerTests: XCTestCase {
  private let tab = WorkspaceTabID("tab-a")
  private let pane = PaneContentID("diff-1")

  private func diffContext(file: String? = nil) -> DiffPaneContext {
    DiffPaneContext(
      repoRoot: "/repo", repositoryID: GitRepositoryID(root: "/repo"),
      sourceWorkspaceID: "ws", sourceWorkspaceTabID: tab, sourcePaneContentID: "term",
      selectedFile: file, capturedSource: .uncommitted)
  }

  private func intent() -> CapturedDiffUserReadIntent {
    CapturedDiffUserReadIntent(
      actionID: "git.open_commit_diff", sourceKind: "commit", opaqueSourceFingerprint: "f",
      repositoryIdentity: "r", surfaceReceipt: "s", contextGeneration: 1)
  }

  private func device(reused: Bool = false, present: Bool = true) -> DiffOpenDevice {
    let device = DiffOpenDevice()
    device.reply = .success(DiffOpenResult(paneID: pane.rawValue, slotID: "s1", reused: reused))
    device.isPresent = { [pane] id, _ in present && id == pane }
    return device
  }

  func testTheGuardIsMadeAtTheClickAndOneCommandCarriesTheContextAndSourcePane() async {
    let device = device()
    let context = diffContext(file: "a.swift")

    let outcome = await device.opener().open(
      context, in: tab, sourcePaneID: "term", userReadIntent: intent())

    XCTAssertEqual(outcome, .opened(pane))
    XCTAssertEqual(device.steps, ["guard", "send"])
    XCTAssertEqual(
      device.requests, [DiffPaneOpenRequest(tabID: tab, sourcePaneID: "term", context: context)])
    XCTAssertEqual(device.focused, [pane])
    XCTAssertEqual(device.registered, [pane])
    XCTAssertEqual(device.activated, ["a.swift"])
  }

  func testAReusedPaneIsFocusedAndGetsItsFileButNoReadIntent() async {
    let device = device(reused: true)

    let outcome = await device.opener().open(
      diffContext(file: "b.swift"), in: tab, sourcePaneID: nil, userReadIntent: intent())

    XCTAssertEqual(outcome, .opened(pane))
    XCTAssertEqual(device.focused, [pane])
    XCTAssertTrue(device.registered.isEmpty)
    XCTAssertEqual(device.activated, ["b.swift"])
  }

  func testAMacThatDidNotAskReceivesThePaneAndFocusesNothing() async {
    let device = device()
    device.mayFocus = false

    let outcome = await device.opener().open(diffContext(), in: tab, sourcePaneID: "term")

    XCTAssertEqual(outcome, .opened(pane))
    XCTAssertTrue(device.focused.isEmpty)
  }

  func testAPaneThatNeverArrivesIsRefusedWithNoFocusAndNoFile() async {
    let device = device(present: false)

    let outcome = await device.opener().open(
      diffContext(file: "a.swift"), in: tab, sourcePaneID: nil, userReadIntent: intent())

    XCTAssertEqual(outcome, .refused("pane_not_received"))
    XCTAssertTrue(device.focused.isEmpty)
    XCTAssertTrue(device.registered.isEmpty)
    XCTAssertTrue(device.activated.isEmpty)
  }

  func testRefusalsCarryTheServersCodeAndNoStreamSendsNothing() async {
    let device = device()
    device.reply = .failure(ServerServiceError.remote(code: "stash_not_found", message: ""))
    let refused = await device.opener().open(diffContext(), in: tab, sourcePaneID: nil)
    XCTAssertEqual(refused, .refused("stash_not_found"))
    XCTAssertTrue(device.focused.isEmpty)

    let offline = DiffOpenDevice()
    offline.hasSender = false
    let unavailable = await offline.opener().open(diffContext(), in: tab, sourcePaneID: nil)
    XCTAssertEqual(unavailable, .refused("session_stream_unavailable"))
    XCTAssertTrue(offline.requests.isEmpty)
  }

  /// The wire form, and that opening writes neither the layout nor the session: the arriving row
  /// is the only change.
  func testTheCommandGoesOverTheStreamAndNothingIsWrittenLocally() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let commands = try XCTUnwrap(harness.writer.sessionCommands)
    let channel = RecordingCommandChannel.attach(to: commands)
    channel.created = ["paneID": "N1", "slotID": "s1", "outcome": "created"]
    let before = TitleOrderCase.shape(of: harness.store)
    let tabID = harness.store.selectedTabStore.selectedTabID
    var opener = harness.viewer.diffPaneOpener
    // No row arrives in this test, so the wait ends the open.
    opener.paneWait = .milliseconds(50)
    let context = DiffPaneContext(
      repoRoot: "/repo", repositoryID: GitRepositoryID(root: "/repo"),
      sourceWorkspaceID: "ws", sourceWorkspaceTabID: tabID, sourcePaneContentID: "term",
      selectedFile: "a.swift", capturedSource: .stash(
        ref: "stash@{0}", objectID: try GitObjectID(String(repeating: "a", count: 40))))

    let outcome = await opener.open(context, in: tabID, sourcePaneID: "term")

    XCTAssertEqual(outcome, .refused("pane_not_received"))
    XCTAssertEqual(channel.sent.map(\.operation), ["diff.open"])
    let arguments = try XCTUnwrap(
      JSONSerialization.jsonObject(with: try XCTUnwrap(channel.sentArguments.first))
        as? [String: Any])
    XCTAssertEqual(arguments["workspaceTabID"] as? String, tabID.rawValue)
    XCTAssertEqual(arguments["sourcePaneID"] as? String, "term")
    let diff = try XCTUnwrap(arguments["diff"] as? [String: Any])
    XCTAssertEqual(diff["repoRoot"] as? String, "/repo")
    XCTAssertEqual(diff["selectedFile"] as? String, "a.swift")
    XCTAssertEqual((diff["capturedSource"] as? [String: Any])?["kind"] as? String, "stash")
    XCTAssertEqual(TitleOrderCase.shape(of: harness.store), before)
    let replaces = await harness.replaces()
    XCTAssertTrue(replaces.isEmpty)
    for id: ActionID in ["git.open_diff_pane", "git.open_commit_diff", "git.open_stash_diff"] {
      XCTAssertFalse(SessionLayoutActionReplay.supports(id))
      XCTAssertFalse(harness.coordinator.isDurableSessionAction(id))
    }
    try await harness.stop()
  }
}
