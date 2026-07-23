import Foundation
import IbudoCore
import Testing

@Suite("ChangesPaneContract")
struct ChangesPaneContractSwiftPMTests {
  @Test
  func removedCombinedContextIsRejected() throws {
    let data = Data(
      """
      {"repoRoot":"/workspace/project","repositoryID":{"root":"/workspace/project"},"sourceWorkspaceID":"workspace-1","sourceWorkspaceTabID":"tab-1","sourcePaneContentID":"pane-1","openedFromPanelMode":"git","selectedFile":null,"diffMode":"working_tree_combined","displayMode":"unified","rendererRestoreState":{"values":{}}}
      """.utf8
    )

    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(ChangesPaneContext.self, from: data)
    }
  }

  @Test
  func sourceModesHaveStablePersistenceValuesAndPresentationLabels() throws {
    #expect(ChangesPaneDiffMode.allCases == [.workingTree, .staged])
    #expect(
      ChangesPaneDiffMode.allCases.map(\.rawValue) == [
        "working_tree", "staged",
      ])
    #expect(
      ChangesPaneDiffMode.allCases.map(\.presentationLabel) == [
        "Unstaged", "Staged",
      ])
    #expect(ChangesPaneDisplayMode.allCases == [.unified])
    for mode in ChangesPaneDiffMode.allCases {
      #expect(
        try JSONDecoder().decode(ChangesPaneDiffMode.self, from: JSONEncoder().encode(mode)) == mode
      )
    }
  }

  @Test
  func newContextsDefaultToUnstaged() {
    #expect(context().diffMode == .workingTree)
  }

  @Test
  func stableIdentityExcludesMutableIntentAndSourcePane() throws {
    let original = context()
    let changed = ChangesPaneContext(
      repoRoot: "/workspace/project/./",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-99",
      openedFromPanelMode: .files,
      selectedFile: "Sources/Feature.swift",
      diffMode: .staged,
      fileRailState: try ChangesPaneFileRailState(isVisible: false, filterText: "Feature"),
      rendererRestoreState: ChangesPaneRendererRestoreState(values: ["focus": "file-2"])
    )

    #expect(original.hasSameStableIdentity(as: changed))
    #expect(!original.hasSameStableIdentity(as: context(tabID: "tab-2")))
    #expect(!original.hasSameStableIdentity(as: context(repoRoot: "/workspace/other")))
  }

  @Test
  func immutableReplacementsRetainCapturedIdentity() throws {
    let original = context()
    let rail = try ChangesPaneFileRailState(isVisible: false, filterText: "swift")
    let hints = ChangesPaneRendererRestoreState(values: ["focused_file": "file-2"])
    let changed =
      original
      .replacingSelectedFile("Sources/Feature.swift")
      .replacingDiffMode(.workingTree)
      .replacingFileRailState(rail)
      .replacingRendererRestoreState(hints)

    #expect(changed.repoRoot == original.repoRoot)
    #expect(changed.repositoryID == original.repositoryID)
    #expect(changed.sourceWorkspaceID == original.sourceWorkspaceID)
    #expect(changed.sourceWorkspaceTabID == original.sourceWorkspaceTabID)
    #expect(changed.sourcePaneContentID == original.sourcePaneContentID)
    #expect(changed.selectedFile == "Sources/Feature.swift")
    #expect(changed.diffMode == .workingTree)
    #expect(changed.fileRailState == rail)
    #expect(changed.rendererRestoreState == hints)
  }

  @Test
  func fileRailFilterIsBoundedAndRejectsControlCharacters() throws {
    #expect(
      try ChangesPaneFileRailState(isVisible: true, filterText: "  Feature.swift  ").filterText
        == "Feature.swift")
    #expect(throws: (any Error).self) {
      try ChangesPaneFileRailState(isVisible: true, filterText: String(repeating: "a", count: 257))
    }
    #expect(throws: (any Error).self) {
      try ChangesPaneFileRailState(isVisible: true, filterText: "bad\u{0000}filter")
    }
  }

  @Test
  func fileRailStartsVisibleOnlyAboveTwentyFiles() {
    #expect(!ChangesPaneFileRailState.initial(fileCount: 20).isVisible)
    #expect(ChangesPaneFileRailState.initial(fileCount: 21).isVisible)
  }

  private func context(
    repoRoot: String = "/workspace/project",
    tabID: WorkspaceTabID = "tab-1"
  ) -> ChangesPaneContext {
    ChangesPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: tabID,
      sourcePaneContentID: "pane-1"
    )
  }
}
