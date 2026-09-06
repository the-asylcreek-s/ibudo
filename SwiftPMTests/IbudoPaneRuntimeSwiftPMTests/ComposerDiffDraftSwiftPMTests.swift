import IbudoCore
import IbudoPaneRuntime
import Testing

@MainActor
@Suite("ComposerDiffDraftSwiftPMTests")
struct ComposerDiffDraftSwiftPMTests {
  @Test func diffCommentsRemainTabScopedAndSnapshotSafe() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("diff"), location: LocalFileLocation(path: "/repo/deleted.swift"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 2), selectedText: "old\nsource",
      commentText: "explain", diffSide: .old)
    #expect(store.addComposerSourceComment(comment, for: "tab-1") == .updated("tab-1"))
    let submitted = try #require(store.selectedTabComposerState?.composerDraft)
    #expect(store.createTab() == .created("tab-2"))
    #expect(store.selectedTabComposerState?.composerDraft.sourceComments.isEmpty == true)
    #expect(
      store.updateComposerSourceComment(comment.id, commentText: "newer", for: "tab-1")
        == .updated("tab-1"))
    store.clearComposerDraft(matchingSubmittedDraft: submitted, forSubmittedTabID: "tab-1")
    let newer = try #require(
      store.tabs.first(where: { $0.id == "tab-1" })?.composerState.composerDraft)
    #expect(newer.sourceComments.first?.commentText == "newer")
    #expect(newer.sourceComments.first?.diffSide == .old)
    store.clearComposerDraft(matchingSubmittedDraft: newer, forSubmittedTabID: "tab-1")
    #expect(
      store.tabs.first(where: { $0.id == "tab-1" })?.composerState.composerDraft.sourceComments
        .isEmpty == true)
    store.addComposerSourceComment(comment, for: "tab-2")
    store.clearComposerDraft(for: "tab-2")
    #expect(store.selectedTabComposerState?.composerDraft.sourceComments.isEmpty == true)
  }
}
