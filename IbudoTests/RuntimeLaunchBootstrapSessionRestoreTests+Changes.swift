import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import IbudoWebAssets
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapSessionRestoreTests {
  func testChangesIntentRestoresThenFreshlyAcquiresWithoutPersistingLiveAuthority() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    try Data("let restored = true\n".utf8).write(to: repo.appendingPathComponent("Restored.swift"))
    let paneID = PaneContentID("pane-changes")
    let context = ChangesPaneContext(
      repoRoot: canonicalPath(repo),
      sourceWorkspaceID: SessionRestoreFixture.workspaceID,
      sourceWorkspaceTabID: "tab-b",
      sourcePaneContentID: "pane-a",
      selectedFile: "Restored.swift",
      diffMode: .workingTree,
      fileRailState: try ChangesPaneFileRailState(isVisible: false, filterText: "Restored"),
      rendererRestoreState: ChangesPaneRendererRestoreState(values: [
        "focused_file": "unstaged:1:untracked:0",
        "focused_hunk": "unstaged:1:untracked:0:hunk:0",
      ]))
    let payload = SessionPanePayloadV1(
      workspaceTabID: "tab-b",
      paneContentID: paneID.rawValue,
      kind: PaneKind.changes.rawValue,
      generatedTitle: "Changes",
      lastProgramTitle: nil,
      terminalContext: nil,
      sanitizedEnvironmentOverrides: [:],
      browserContext: nil,
      filePreviewContext: nil,
      changesContext: context,
      capturedPanelContext: nil,
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now)
    let rows = try Self.multiWorkspaceRowsWithPaneC(payload, paneC: paneID)
    let harness = try Self.harness(
      restoreOnStartup: .lastSession,
      savedRows: rows,
      diffAssetCatalog: { try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self)) })
    let restoredPane = try XCTUnwrap(
      harness.runtime.workspaceStore.workspace(containingPaneContentID: paneID)?.tabStore.tabs
        .flatMap(\.paneContents).first { $0.id == paneID })

    XCTAssertEqual(restoredPane.changesContext, context)
    let render = harness.runtime.diffRuntimeCoordinator.paneContentRenderer(
      claimPaneFocus: { $0 == paneID })
    _ = render(
      PaneContentRenderRequest(
        paneContentID: paneID,
        displayIndex: restoredPane.displayIndex,
        title: restoredPane.fallbackTitle,
        kind: .changes,
        paneContent: restoredPane,
        isKeyboardFocused: true))
    for _ in 0..<1_000 {
      let state = harness.runtime.diffRuntimeCoordinator.changesPresentationState(for: paneID)
      if [ChangesPanePresentationState.ready, .clean, .failure].contains(state) { break }
      try await Task.sleep(for: .milliseconds(20))
    }

    XCTAssertTrue(
      [.ready, .clean].contains(
        harness.runtime.diffRuntimeCoordinator.changesPresentationState(for: paneID)),
      "presentation=\(String(describing: harness.runtime.diffRuntimeCoordinator.changesPresentationState(for: paneID))) traces=\(harness.traceLines.lines.suffix(20))"
    )
    XCTAssertEqual(
      harness.runtime.diffRuntimeCoordinator.changesContext(for: paneID)?.repoRoot,
      canonicalPath(repo))
    XCTAssertEqual(
      harness.runtime.diffRuntimeCoordinator.changesContext(for: paneID)?.diffMode, .workingTree)
    XCTAssertEqual(
      harness.runtime.diffRuntimeCoordinator.changesContext(for: paneID)?.fileRailState,
      context.fileRailState)
    XCTAssertEqual(
      harness.runtime.diffRuntimeCoordinator.changesContext(for: paneID)?.rendererRestoreState,
      context.rendererRestoreState)
    let persisted = try XCTUnwrap(rows.paneTabs.first { $0.id == paneID.rawValue }?.payload)
    XCTAssertFalse(persisted.contains("pendingOperation"))
    XCTAssertFalse(persisted.contains("stageAction"))
    XCTAssertFalse(persisted.contains("documentID"))
  }
}
