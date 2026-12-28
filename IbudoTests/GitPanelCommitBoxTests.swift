import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelCommitBoxTests: XCTestCase {
  func testCommitDraftProviderEvaluatesLiveDraftAndCommitRequests() throws {
    final class DraftBox {
      var text = ""
    }
    let box = DraftBox()
    let repoID = GitRepositoryID(root: "/repo")
    let stagedSnapshot = GitRepositorySnapshot(
      repositoryID: repoID,
      displayName: "repo",
      branch: GitBranchSnapshot(
        currentName: "main",
        latestCommit: GitHistoryEntry(
          objectID: try GitObjectID(String(repeating: "a", count: 40)),
          shortHash: "aaaaaaa", authorName: "Dev",
          authoredAt: Date(timeIntervalSince1970: 100), subject: "Initial")),
      workingTree: GitWorkingTreeSnapshot(changedFiles: [
        GitChangedFile(path: "Sources/App.swift", stagedState: .modified, bucket: .staged)
      ]),
      availability: GitRepositoryAvailability(state: .available))
    let context = GitFocusedRepoContext(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: "/repo",
      cwdSource: .shellReported, terminalProviderGeneration: 1, repositoryID: repoID,
      repoRoot: "/repo", pathKind: .directory, snapshot: stagedSnapshot,
      resolvedAt: Date(timeIntervalSince1970: 1), requestID: GitRequestID("request"),
      contextGeneration: 1)
    let model = GitPanelModel(
      state: .resolved(context),
      transient: GitPanelTransientState(
        commitDraftProvider: GitCommitDraftProvider(owner: box) { box.text }))

    XCTAssertEqual(model.liveCommitDraft, "")
    XCTAssertFalse(model.isLiveCommitEnabled)
    XCTAssertNil(model.liveCommitRequest(for: "git.commit"))

    box.text = "  Ship it  "
    XCTAssertEqual(model.liveCommitDraft, "  Ship it  ")
    XCTAssertTrue(model.isLiveCommitEnabled)
    XCTAssertEqual(
      model.liveCommitRequest(for: "git.commit"),
      ActionRequest(id: "git.commit", payload: ["message": .string("Ship it")]))
    XCTAssertEqual(
      model.liveCommitRequest(for: "git.amend"),
      ActionRequest(id: "git.amend", payload: ["message": .string("Ship it")]))

    // A running commit must also make the models unequal, or the panel keeps the enabled button.
    let committing = GitPanelModel(
      state: .resolved(context),
      transient: GitPanelTransientState(
        commitDraftProvider: GitCommitDraftProvider(owner: box) { box.text }, isCommitPending: true))
    XCTAssertFalse(committing.isLiveCommitEnabled)
    XCTAssertNotEqual(committing, model)
  }

  func testRestoringFocusKeepsAFieldsCursorAndSkipsARemovedField() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let field = NSTextField(string: "hello world")
    window.contentView?.addSubview(field)
    window.makeFirstResponder(field)
    let origin = GitPanelFocusOrigin(window: window, responder: field)
    let cursor = NSRange(location: 8, length: 0)
    try XCTUnwrap(field.currentEditor()).selectedRange = cursor

    XCTAssertTrue(origin.restore())
    XCTAssertEqual(field.currentEditor()?.selectedRange, cursor)

    field.removeFromSuperview()
    XCTAssertFalse(origin.restore())
  }
}
