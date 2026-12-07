import IbudoCore
import Testing

@Suite("ComposerContractSwiftPMTests")
struct ComposerContractSwiftPMTests {

  @Test
  func sourceCommentsCountAsAuthorContentWithoutChangingBodyText() throws {
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("comment-1"),
      location: LocalFileLocation(path: "/workspace/Sources/App.swift"),
      lineRange: ComposerSourceLineRange(startLine: 10, endLine: 10),
      selectedText: "let value = 1",
      commentText: "rename this value"
    )
    let draft = ComposerDraft(bodyText: " \n", sourceComments: [comment])

    #expect(draft.hasAuthorContent)
    #expect(draft.bodyText == " \n")
    #expect(draft.renderableBodyText == " \n")
    #expect(ComposerDraft().sourceComments == [])
  }

  @Test
  func terminalLikePaneKindsShareInitialCapabilityMatrix() {
    let expected = ComposerTargetCapabilities(
      acceptsText: true,
      acceptsPaste: true,
      needsTerminalPasteEncoding: true,
      canAppendReturn: true,
      canClearPendingInput: false
    )

    #expect(ComposerTargetCapabilities.forPaneKind(.terminal) == expected)
    #expect(ComposerTargetCapabilities.forPaneKind(.sshTerminal) == expected)
    #expect(ComposerTargetCapabilities.forPaneKind(.browser) == nil)
    #expect(ComposerTargetCapabilities.forPaneKind(.filePreview) == nil)
    #expect(ComposerTargetCapabilities.forPaneKind(.diff) == nil)
    #expect(ComposerTargetCapabilities.forPaneKind(.capturedPanel) == nil)
  }
}
