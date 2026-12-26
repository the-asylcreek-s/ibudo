import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension ForwardedPaneOwnershipTests {
  func testTitleOrderActionsSendOneCommandEachFromAViewerAndLeaveItsStoreAlone() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let before = TitleOrderCase.shape(of: stream.graph.workspaceStore)
    var expected: [RecordingCommandChannel.Sent] = []
    for useCase in TitleOrderCase.all {
      expected.append(useCase.command)
      let sync = stream.graph.dispatch(useCase.request)
      XCTAssertEqual(sync, .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)))
      try await eventually { channel.sent.count == expected.count }

      expected.append(useCase.command)
      let async = try await stream.graph.dispatchAsync(useCase.request)
      XCTAssertEqual(async, .succeeded(ActionDispatchReceipt(actionID: useCase.request.id)))
      XCTAssertEqual(channel.sent.count, expected.count)
    }
    XCTAssertEqual(channel.sent, expected)
    XCTAssertEqual(TitleOrderCase.shape(of: stream.graph.workspaceStore), before)

    for request in TitleOrderCase.refused {
      for result in [stream.graph.dispatch(request), try await stream.graph.dispatchAsync(request)] {
        if case .succeeded = result { XCTFail("\(request) was not refused") }
      }
    }
    XCTAssertEqual(channel.sent, expected)

    channel.refusal = "workspace_not_found"
    let refused = try await stream.graph.dispatchAsync(TitleOrderCase.all[4].request)
    XCTAssertEqual(TitleOrderCase.diagnostic(of: refused), "workspace_not_found")
  }

  func testUntitledTerminalIsNamedAfterItsFolderOnTheOwner() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let store = stream.graph.workspaceStore.selectedTabStore
    let paneID = try XCTUnwrap(store.selectedTab?.focusState.selectedPaneContentID)

    for (folder, program, title) in [
      ("/owner", nil, "~"), ("/owner/repo", nil, "repo"), ("/owner/repo", "vim", "vim"),
      ("/owner/repo", nil, "repo"),
    ] {
      stream.graph.terminalMetadata.applyServerMetadata(
        .init(terminal: [paneID.rawValue: .init(cwd: folder, title: program)]))
      XCTAssertEqual(store.selectedTab?.actionContextTitle, title)
    }
  }
}
