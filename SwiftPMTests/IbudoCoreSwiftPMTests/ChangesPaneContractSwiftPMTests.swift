import Foundation
import IbudoCore
import Testing

@Suite("ChangesPaneContract")
struct ChangesPaneContractSwiftPMTests {
  @Test
  func uncommittedLanesListStagedBeforeUnstagedOncePerPath() {
    let cases: [(GitChangedFile, [DiffLaneIdentity])] = [
      (GitChangedFile(path: "a", stagedState: .modified, unstagedState: .none), [.staged]),
      (GitChangedFile(path: "b", stagedState: .none, unstagedState: .modified), [.unstaged]),
      (GitChangedFile(path: "c", stagedState: .modified, unstagedState: .modified), [.staged, .unstaged]),
      (GitChangedFile(path: "d", status: .untracked, stagedState: .none, unstagedState: .none), [.unstaged]),
      (
        GitChangedFile(
          path: "e", status: .conflicted, stagedState: .conflicted, unstagedState: .conflicted),
        [.unstaged]
      ),
      (
        GitChangedFile(
          path: "f", status: .ignored, stagedState: .ignored, unstagedState: .ignored,
          bucket: .ignored),
        []
      ),
    ]

    for (file, lanes) in cases {
      #expect(file.uncommittedLanes == lanes, "\(file.path)")
      #expect(file.isInUncommittedScope == !lanes.isEmpty, "\(file.path)")
    }
  }

  @Test
  func displayModesStayUnified() {
    #expect(ChangesPaneDisplayMode.allCases == [.unified])
  }

  @Test
  func newContextsDefaultToUncommitted() {
    #expect(context().capturedSource == .uncommitted)
  }

  @Test
  func legacyStagedContextDecodesAsUncommittedWithoutLosingRestoreIntent() throws {
    let data = Data(
      """
      {"repoRoot":"/workspace/project","repositoryID":{"root":"/workspace/project"},"sourceWorkspaceID":"workspace-1","sourceWorkspaceTabID":"tab-1","sourcePaneContentID":"pane-1","openedFromPanelMode":"git","selectedFile":"Sources/App.swift","diffMode":"staged","displayMode":"unified","fileRailState":{"isVisible":true,"filterText":"App"},"rendererRestoreState":{"values":{"focused_file":"file-1"}}}
      """.utf8
    )

    let decoded = try JSONDecoder().decode(ChangesPaneContext.self, from: data)

    #expect(decoded.capturedSource == .uncommitted)
    #expect(decoded.selectedFile == "Sources/App.swift")
    #expect(decoded.fileRailState.isVisible)
    #expect(decoded.fileRailState.filterText == "App")
    #expect(decoded.displayMode == .unified)
    #expect(decoded.rendererRestoreState.values == ["focused_file": "file-1"])
  }

  @Test(arguments: ["working_tree", "staged"])
  func legacyWorkingTreeCapturedSourceMigratesToUncommitted(mode: String) throws {
    let data = Data(
      """
      {"repoRoot":"/workspace/project","repositoryID":{"root":"/workspace/project"},"sourceWorkspaceID":"workspace-1","sourceWorkspaceTabID":"tab-1","sourcePaneContentID":"pane-1","openedFromPanelMode":"git","selectedFile":null,"diffMode":"\(mode)","displayMode":"unified","rendererRestoreState":{"values":{}},"capturedSource":{"kind":"working_tree","mode":"\(mode)"}}
      """.utf8
    )

    let decoded = try JSONDecoder().decode(ChangesPaneContext.self, from: data)
    let reencoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)

    #expect(decoded.capturedSource == .uncommitted)
    #expect(reencoded.contains(#""kind":"uncommitted""#))
    #expect(!reencoded.contains("working_tree"))
    #expect(!reencoded.contains("diffMode"))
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
      .replacingFileRailState(rail)
      .replacingRendererRestoreState(hints)

    #expect(changed.repoRoot == original.repoRoot)
    #expect(changed.repositoryID == original.repositoryID)
    #expect(changed.sourceWorkspaceID == original.sourceWorkspaceID)
    #expect(changed.sourceWorkspaceTabID == original.sourceWorkspaceTabID)
    #expect(changed.sourcePaneContentID == original.sourcePaneContentID)
    #expect(changed.selectedFile == "Sources/Feature.swift")
    #expect(changed.fileRailState == rail)
    #expect(changed.rendererRestoreState == hints)
    #expect(changed.capturedSource == original.capturedSource)
  }

  @Test
  func stableIdentityIncludesCapturedSourceKindAndFullObjectIdentity() throws {
    let firstObjectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let secondObjectID = try GitObjectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    let commit = context(
      source: .commit(objectID: firstObjectID)
    )
    let sameCommit = context(
      source: .commit(objectID: firstObjectID)
    )
    let otherCommit = context(
      source: .commit(objectID: secondObjectID)
    )
    let stash = context(
      source: .stash(
        ref: "stash@{0}",
        objectID: firstObjectID
      )
    )
    let renumberedStash = context(
      source: .stash(
        ref: "stash@{7}",
        objectID: firstObjectID
      )
    )

    #expect(commit.hasSameStableIdentity(as: sameCommit))
    #expect(!commit.hasSameStableIdentity(as: otherCommit))
    #expect(!commit.hasSameStableIdentity(as: stash))
    #expect(stash.hasSameStableIdentity(as: renumberedStash))
    #expect(!commit.hasSameStableIdentity(as: context()))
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
  func fileRailStartsVisibleOnlyAboveThirtyFiveFiles() {
    #expect(!ChangesPaneFileRailState.initial(fileCount: 35).isVisible)
    #expect(ChangesPaneFileRailState.initial(fileCount: 36).isVisible)
  }

  private func context(
    repoRoot: String = "/workspace/project",
    tabID: WorkspaceTabID = "tab-1",
    source: CapturedDiffSource? = nil
  ) -> ChangesPaneContext {
    ChangesPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: tabID,
      sourcePaneContentID: "pane-1",
      capturedSource: source
    )
  }
}
