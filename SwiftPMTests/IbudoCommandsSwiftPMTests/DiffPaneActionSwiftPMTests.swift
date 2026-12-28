import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@Suite("DiffPaneActionSwiftPMTests")
@MainActor
struct DiffPaneActionSwiftPMTests {
  @Test
  func dispatchesOnlyToFocusedDiffPane() {
    let recorder = DiffPaneActionRecorder()
    let handlers = DiffPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      return .succeeded
    }

    let result = handlers.refresh(
      ActionRequest(id: "git.diff_pane.refresh"),
      diffContext(paneID: "captured-changes", repoRoot: "/followed/elsewhere"))

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "git.diff_pane.refresh")))
    #expect(recorder.actions == [.init(paneID: "captured-changes", action: .refresh)])
    #expect(
      handlers.refresh(
        ActionRequest(id: "git.diff_pane.refresh"), terminalContext())
        == .unavailable(DiffPaneActionHandlers.missingFocusedPane()))
  }

  @Test
  func validatesSelectedPathWithoutAcceptingRepositoryAuthority() throws {
    let recorder = DiffPaneActionRecorder()
    let handlers = DiffPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      return .succeeded
    }
    let context = diffContext(paneID: "changes")

    #expect(
      handlers.selectFile(
        ActionRequest(
          id: "git.diff_pane.select_file", payload: ["path": .string("Sources/App.swift")]),
        context)
        == .succeeded(ActionDispatchReceipt(actionID: "git.diff_pane.select_file")))
    #expect(
      handlers.selectFile(
        ActionRequest(
          id: "git.diff_pane.select_file",
          payload: ["path": .string("../outside"), "repo_root": .string("/forged")]),
        context).isFailed)
    #expect(
      recorder.actions == [
        .init(
          paneID: "changes",
          action: .selectFile(try RepositoryRelativePath("Sources/App.swift")))
      ])
  }

  @Test
  func routesFileAndReadOnlyNavigationFamiliesWithoutHunkMutation() {
    let recorder = DiffPaneActionRecorder()
    let handlers = DiffPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      return .succeeded
    }
    let context = diffContext(paneID: "changes")

    let invocations: [(ActionRequest, (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult)] = [
      (ActionRequest(id: "git.diff_pane.scope_uncommitted"), handlers.showUncommitted),
      (ActionRequest(id: "git.diff_pane.scope_branch"), handlers.showBranchChanges),
      (ActionRequest(id: "git.diff_pane.toggle_file_rail"), handlers.toggleFileRail),
      (ActionRequest(id: "git.diff_pane.toggle_all_files"), handlers.toggleAllFiles),
      (ActionRequest(id: "git.diff_pane.stage_selected_file"), handlers.stageSelectedFile),
      (ActionRequest(id: "git.diff_pane.unstage_selected_file"), handlers.unstageSelectedFile),
      (ActionRequest(id: "git.diff_pane.stage_all"), handlers.stageAll),
      (ActionRequest(id: "git.diff_pane.unstage_all"), handlers.unstageAll),
      (ActionRequest(id: "git.diff_pane.previous_file"), handlers.previousFile),
      (ActionRequest(id: "git.diff_pane.next_file"), handlers.nextFile),
      (ActionRequest(id: "git.diff_pane.previous_hunk"), handlers.previousHunk),
      (ActionRequest(id: "git.diff_pane.next_hunk"), handlers.nextHunk),
    ]
    for (request, invoke) in invocations { _ = invoke(request, context) }

    #expect(recorder.actions.map(\.action) == [
      .showUncommitted, .showBranchChanges, .toggleFileRail, .toggleAllFiles, .stageSelectedFile,
      .unstageSelectedFile,
      .stageAll, .unstageAll,
      .navigate(.previousFile), .navigate(.nextFile), .navigate(.previousHunk),
      .navigate(.nextHunk),
    ])
  }

  @Test
  func revertAllReturnsTheConfirmationPromptBeforeReverting() async throws {
    let recorder = DiffPaneActionRecorder()
    let prompt = ActionConfirmationPrompt(
      id: "revert", title: "Revert", message: "Sure?", destructive: true)
    let handlers = DiffPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      if case .revertAll(confirmed: false) = action { return .requiresConfirmation(prompt) }
      return .succeeded
    }
    let request = ActionRequest(id: "git.diff_pane.revert_all")
    let context = diffContext(paneID: "changes")

    let first = try await handlers.revertAll(request, context, .none) { $0() }
    let second = try await handlers.revertAll(request, context, .confirmed("revert")) { $0() }

    #expect(first == .requiresConfirmation(prompt))
    #expect(second == .succeeded(ActionDispatchReceipt(actionID: "git.diff_pane.revert_all")))
    #expect(
      recorder.actions.map(\.action) == [.revertAll(confirmed: false), .revertAll(confirmed: true)])
  }

  private func diffContext(
    paneID: PaneContentID,
    repoRoot: String = "/captured/repo"
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      selectedPane: PaneActionContext(
        id: paneID, index: 0, kind: .diff, title: "Changes"),
      repo: RepoActionContext(root: repoRoot))
  }

  private func terminalContext() -> ActionContextSnapshot {
    ActionContextSnapshot(
      selectedPane: PaneActionContext(
        id: "terminal", index: 0, kind: .terminal, title: "Terminal"))
  }
}

private final class DiffPaneActionRecorder: @unchecked Sendable {
  struct Entry: Equatable {
    let paneID: PaneContentID
    let action: DiffPaneAction
  }

  private let lock = NSLock()
  private var stored: [Entry] = []
  var actions: [Entry] { lock.withLock { stored } }

  func record(paneID: PaneContentID, action: DiffPaneAction) {
    lock.withLock { stored.append(Entry(paneID: paneID, action: action)) }
  }
}

private extension ActionDispatchResult {
  var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }
}
