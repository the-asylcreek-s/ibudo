import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@Suite("ChangesPaneActionSwiftPMTests")
@MainActor
struct ChangesPaneActionSwiftPMTests {
  @Test
  func dispatchesOnlyToFocusedChangesPane() {
    let recorder = ChangesActionRecorder()
    let handlers = ChangesPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      return .succeeded
    }

    let result = handlers.refresh(
      ActionRequest(id: "git.changes.refresh"),
      changesContext(paneID: "captured-changes", repoRoot: "/followed/elsewhere"))

    #expect(result == .succeeded(ActionDispatchReceipt(actionID: "git.changes.refresh")))
    #expect(recorder.actions == [.init(paneID: "captured-changes", action: .refresh)])
    #expect(
      handlers.refresh(
        ActionRequest(id: "git.changes.refresh"), terminalContext())
        == .unavailable(ChangesPaneActionHandlers.missingFocusedPane()))
  }

  @Test
  func validatesSelectedPathAndModeWithoutAcceptingRepositoryAuthority() throws {
    let recorder = ChangesActionRecorder()
    let handlers = ChangesPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      return .succeeded
    }
    let context = changesContext(paneID: "changes")

    #expect(
      handlers.selectFile(
        ActionRequest(
          id: "git.changes.select_file", payload: ["path": .string("Sources/App.swift")]),
        context)
        == .succeeded(ActionDispatchReceipt(actionID: "git.changes.select_file")))
    #expect(
      handlers.selectFile(
        ActionRequest(
          id: "git.changes.select_file",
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
    let recorder = ChangesActionRecorder()
    let handlers = ChangesPaneActionHandlers { paneID, action in
      recorder.record(paneID: paneID, action: action)
      return .succeeded
    }
    let context = changesContext(paneID: "changes")

    let invocations: [(ActionRequest, (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult)] = [
      (ActionRequest(id: "git.changes.mode_staged"), handlers.selectStagedMode),
      (ActionRequest(id: "git.changes.toggle_file_rail"), handlers.toggleFileRail),
      (ActionRequest(id: "git.changes.stage_selected_file"), handlers.stageSelectedFile),
      (ActionRequest(id: "git.changes.unstage_selected_file"), handlers.unstageSelectedFile),
      (ActionRequest(id: "git.changes.previous_file"), handlers.previousFile),
      (ActionRequest(id: "git.changes.next_file"), handlers.nextFile),
      (ActionRequest(id: "git.changes.previous_hunk"), handlers.previousHunk),
      (ActionRequest(id: "git.changes.next_hunk"), handlers.nextHunk),
    ]
    for (request, invoke) in invocations { _ = invoke(request, context) }

    #expect(recorder.actions.map(\.action) == [
      .selectMode(.staged), .toggleFileRail, .stageSelectedFile, .unstageSelectedFile,
      .navigate(.previousFile), .navigate(.nextFile), .navigate(.previousHunk),
      .navigate(.nextHunk),
    ])
  }

  private func changesContext(
    paneID: PaneContentID,
    repoRoot: String = "/captured/repo"
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      selectedPane: PaneActionContext(
        id: paneID, index: 0, kind: .changes, title: "Changes"),
      repo: RepoActionContext(root: repoRoot))
  }

  private func terminalContext() -> ActionContextSnapshot {
    ActionContextSnapshot(
      selectedPane: PaneActionContext(
        id: "terminal", index: 0, kind: .terminal, title: "Terminal"))
  }
}

private final class ChangesActionRecorder: @unchecked Sendable {
  struct Entry: Equatable {
    let paneID: PaneContentID
    let action: ChangesPaneAction
  }

  private let lock = NSLock()
  private var stored: [Entry] = []
  var actions: [Entry] { lock.withLock { stored } }

  func record(paneID: PaneContentID, action: ChangesPaneAction) {
    lock.withLock { stored.append(Entry(paneID: paneID, action: action)) }
  }
}

private extension ActionDispatchResult {
  var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }
}
