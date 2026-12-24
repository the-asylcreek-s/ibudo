import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class SharedPaneFieldCommandTests: XCTestCase {
  func testOpeningAndLoadingPreviewSendsOneMetadataCommand() async throws {
    let root = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("notes.txt")
    try "Preview".write(to: file, atomically: true, encoding: .utf8)
    let harness = try await StreamHarness()
    try await harness.start()
    let runtime = harness.viewer
    let channel = RecordingCommandChannel.attach(to: try XCTUnwrap(runtime.sessionCommands))
    let peer = try harness.peerStore()
    let paneID = try StreamFixtures.preview(peer, path: file.path)
    channel.createdPaneID = paneID.rawValue
    let request = ActionRequest(id: "file_preview.open", payload: ["path": .string(file.path)])
    let context = runtime.currentActionContext()
    let opening = Task { try await runtime.actionDispatcher.dispatchAsync(request, context: context) }
    try await eventually { channel.sent.first?.operation == "pane.create" }
    XCTAssertNil(runtime.filePreviewRuntimeStore.model(for: paneID))

    let opened = try harness.rows(of: peer)
    harness.send(harness.batch(2, "opened", from: harness.rows, to: opened))
    try await harness.waitForSequence(2)
    let result = try await opening.value
    assertSucceeded(result)

    try await eventually { channel.sent.count >= 2 }
    XCTAssertEqual(channel.sent.map(\.operation), ["pane.create", "file_preview.set_metadata"])
    struct Arguments: Decodable {
      let paneID: String
      let metadata: FilePreviewPersistedMetadata
    }
    let arguments = try JSONDecoder().decode(Arguments.self, from: channel.sentArguments[1])
    XCTAssertEqual(arguments.paneID, paneID.rawValue)
    XCTAssertEqual(arguments.metadata.displayName, "notes.txt")
    XCTAssertEqual(arguments.metadata.detectedType, .text)
    XCTAssertEqual(arguments.metadata.byteCount, 7)
    let tabs = harness.store.selectedTabStore
    XCTAssertNil(tabs.selectedTab?.paneContents.first { $0.id == paneID }?.filePreviewContext?.metadata)

    var pane = try XCTUnwrap(peer.selectedTabStore.selectedTab?.paneContents.first { $0.id == paneID })
    pane.filePreviewContext?.metadata = arguments.metadata
    peer.selectedTabStore.replacePaneContent(paneID, with: pane, in: "tab-a")
    harness.send(harness.batch(3, "metadata", from: opened, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(3)
    let refreshed = await runtime.filePreviewRuntimeStore.refresh(paneID: paneID)
    XCTAssertTrue(refreshed)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(channel.sent.map(\.operation), ["pane.create", "file_preview.set_metadata"])

    let accepted = try harness.rows(of: peer)
    let peerMetadata = FilePreviewPersistedMetadata(displayName: "peer notes", detectedType: .text)
    pane.filePreviewContext?.metadata = peerMetadata
    peer.selectedTabStore.replacePaneContent(paneID, with: pane, in: "tab-a")
    harness.send(harness.batch(4, "peer-metadata", from: accepted, to: try harness.rows(of: peer)))
    try await harness.waitForSequence(4)
    try await eventually { runtime.filePreviewRuntimeStore.model(for: paneID)?.context.metadata == peerMetadata }
    XCTAssertEqual(channel.sent.map(\.operation), ["pane.create", "file_preview.set_metadata"])
    try await harness.stop()
  }

  func testAFailedDiffSourcePickIsShownAndABackgroundWriteIsNot() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let commands = try XCTUnwrap(harness.writer.sessionCommands)
    let channel = RecordingCommandChannel.attach(to: commands)
    channel.refusal = "pane_not_found"
    var messages: [String] = []
    var instant = ContinuousClock.now
    let presenter = GestureFailurePresenter(now: {
      // Count every report, including repeats a production presenter would coalesce.
      instant += .seconds(3)
      return instant
    }) { _, message in messages.append(message) }
    try await GestureFailurePresenter.$override.withValue(presenter) {
      let sender = SharedPaneFieldSender { commands }
      XCTAssertTrue(sender.setDiffSource(.uncommitted, for: "pane-a", isUserGesture: true))
      try await eventually { messages.count == 1 }
      XCTAssertTrue(sender.setDiffSource(.uncommitted, for: "pane-a"))
      try await eventually { channel.sent.count == 2 }
      // Long enough for the refused background write to have reported, had it done so.
      try await Task.sleep(for: .milliseconds(50))
      XCTAssertEqual(messages.count, 1)

      let offline = SharedPaneFieldSender { nil }
      XCTAssertFalse(offline.setDiffSource(.uncommitted, for: "pane-a"))
      XCTAssertFalse(offline.setDiffSource(.uncommitted, for: "pane-a", isUserGesture: true))
    }
    XCTAssertEqual(
      messages,
      ["The item you acted on is no longer available.", "The workspace connection is unavailable."])
    try await harness.stop()
  }
}

@MainActor
extension ForwardedPaneOwnershipTests {
  func testViewerPreviewFieldsFollowTheStreamWithoutWritingBack() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))

    let expected = try RemoteFileLocation(
      sourcePaneContentID: "old-ssh", launchIdentity: .testProfile(address: "book"),
      rootPath: "/repo", path: "/repo/a.txt")
    let recovered = try XCTUnwrap(expected.reconnecting(
      sourcePaneContentID: "new-ssh", launchIdentity: expected.launchIdentity, rootPath: expected.rootPath))
    let peerTabs = stream.peer.selectedTabStore
    guard case .created(let paneID) = peerTabs.createOrFocusLocalFilePreviewPane(
      context: .init(location: .remote(expected)), in: "tab-a")
    else { return XCTFail("Could not add the peer preview") }
    try await stream.sendPeerChange()

    let previews = stream.graph.files.previews
    let owner = try XCTUnwrap(stream.graph.workspaceStore.workspace(containingPaneContentID: paneID))
    func previewContext() -> FilePreviewPaneContext? {
      stream.tab("tab-a")?.paneContents.first { $0.id == paneID }?.filePreviewContext
    }
    let metadata = FilePreviewPersistedMetadata(displayName: "a.txt", detectedType: .text)
    var update = FilePreviewRuntimeContextUpdate(
      workspaceID: owner.workspaceID, tabID: "tab-a", paneID: paneID,
      context: .init(location: .remote(expected), metadata: metadata))
    previews.contextUpdateHandler(update)
    try await eventually { channel.sent.count == 1 }
    XCTAssertNil(previewContext()?.metadata)

    update.context.location = .remote(recovered)
    XCTAssertTrue(previews.recoveryContextUpdateHandler(update, .remote(expected)))
    try await eventually { channel.sent.count == 2 }
    XCTAssertEqual(channel.sent.map(\.operation), ["file_preview.set_metadata", "file_preview.set_location"])
    XCTAssertEqual(channel.sent[1].arguments["expectedSSHPaneID"], "old-ssh")
    XCTAssertEqual(previewContext()?.location, .remote(expected))

    var row = try XCTUnwrap(peerTabs.selectedTab?.paneContents.first { $0.id == paneID })
    row.filePreviewContext = update.context
    peerTabs.replacePaneContent(paneID, with: row, in: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertEqual(previewContext(), update.context)
    XCTAssertFalse(previews.recoveryContextUpdateHandler(update, .remote(expected)))
    previews.contextUpdateHandler(update)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(channel.sent.count, 2)
  }
}
