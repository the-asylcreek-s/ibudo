import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class ComposerSourceCommentSummaryRuntimeTests: XCTestCase {
  func testDeleteUsesOwningTabWithoutOriginalPreviewAndIgnoresStaleComment() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "first"))
    XCTAssertEqual(addition, .updated)
    let secondAddition = await fixture.actions.add(fixture.addRequest(commentText: "second"))
    XCTAssertEqual(secondAddition, .updated)
    let store = try XCTUnwrap(fixture.runtime.tabStore(containing: fixture.tabID))
    let ids = try XCTUnwrap(store.tabs.first { $0.id == fixture.tabID })
      .composerState.composerDraft.sourceComments.map(\.id)
    let other = try fixture.addOtherTabSamePathPane()
    _ = store.updateComposerDraftBody("preserve body", for: fixture.tabID)
    try fixture.replacePreviewLocation(LocalFileLocation(path: "/repo/Other.swift"))
    var refreshed = 0
    for tabID in [other.tabID, WorkspaceTabID("missing"), fixture.tabID, fixture.tabID] {
      removeWorkspaceTabComposerSourceComment(
        tabID: tabID, commentID: ids[0], runtime: fixture.runtime,
        refresh: { refreshed += 1 })
    }
    let draft = try XCTUnwrap(store.tabs.first { $0.id == fixture.tabID })
      .composerState.composerDraft
    XCTAssertEqual(draft.sourceComments.map(\.id), [ids[1]])
    XCTAssertEqual(draft.bodyText, "preserve body")
    XCTAssertEqual(refreshed, 1)
  }

  func testOpenRecreatesPreviewInOwningNonselectedTabWithoutChangingDraft() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "comment"))
    XCTAssertEqual(addition, .updated)
    let store = try XCTUnwrap(fixture.runtime.tabStore(containing: fixture.tabID))
    let draft = try XCTUnwrap(store.tabs.first { $0.id == fixture.tabID })
      .composerState.composerDraft
    let other = try fixture.addOtherTabSamePathPane()
    let otherPanes = try XCTUnwrap(store.tabs.first { $0.id == other.tabID }).paneContents
    try fixture.replacePreviewLocation(LocalFileLocation(path: "/repo/Other.swift"))
    fixture.projection.refresh()
    _ = fixture.runtime.paneCreateServer
    openWorkspaceTabComposerSourceComment(
      tabID: fixture.tabID, commentID: try XCTUnwrap(draft.sourceComments.first?.id),
      runtime: fixture.runtime, projection: fixture.projection)
    try await waitForPaneArrival {
      store.tabs.first { $0.id == fixture.tabID }?.paneContents.contains {
        $0.filePreviewContext?.location.path == fixture.location.path
      } == true
    }
    let owner = try XCTUnwrap(store.tabs.first { $0.id == fixture.tabID })
    XCTAssertTrue(
      owner.paneContents.contains {
        $0.filePreviewContext?.location.path == fixture.location.path
      })
    XCTAssertEqual(owner.composerState.composerDraft, draft)
    // Loading the new preview may add metadata to another tab's preview; the panes stay the same.
    XCTAssertEqual(
      store.tabs.first { $0.id == other.tabID }?.paneContents.map(\.id), otherPanes.map(\.id))
  }
}
