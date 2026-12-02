import IbudoCore
import XCTest
@testable import IbudoAppShell

final class GitSidebarRevertSelectionTests: XCTestCase {
  func testTrackedOnlySelectionDoesNotMentionDeletion() {
    XCTAssertEqual(
      selection([GitChangedFile(path: "ibd360-multi.txt")]).message,
      "Discard unstaged changes to ibd360-multi.txt? Staged changes will be kept. This cannot be undone.")
  }

  func testSelectionWithUntrackedFilesNamesWhatIsDeleted() {
    XCTAssertEqual(
      selection([GitChangedFile(path: "new.txt", status: .untracked, bucket: .untracked)]).message,
      "Discard unstaged changes to new.txt? Untracked file new.txt will be deleted. This cannot be undone.")
    XCTAssertEqual(
      selection([
        GitChangedFile(path: "a.txt"),
        GitChangedFile(path: "b.txt", status: .untracked, bucket: .untracked),
        GitChangedFile(path: "c.txt", status: .untracked, bucket: .untracked),
      ]).message,
      "Discard unstaged changes to 3 files? Staged changes will be kept. 2 untracked files will be deleted. "
        + "This cannot be undone.")
  }

  func testRevertAllUsesRepoFolderName() {
    XCTAssertEqual(
      selection(
        [GitChangedFile(path: "a.txt"), GitChangedFile(path: "b.txt", status: .untracked, bucket: .untracked)],
        isAll: true
      ).message,
      "Discard all unstaged changes in project? Staged changes will be kept. "
        + "All untracked files in the list will be deleted. This cannot be undone.")
  }

  private func selection(_ files: [GitChangedFile], isAll: Bool = false) -> GitSidebarRevertSelection {
    let repositoryID = GitRepositoryID(root: "/Users/me/src/project")
    let context = GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane", sourcePaneTitle: "Changes",
      sourcePaneIndex: 0, localCWD: repositoryID.root, cwdSource: .requested, repositoryID: repositoryID,
      repoRoot: repositoryID.root, resolvedAt: .distantPast, requestID: GitRequestID("request-1"),
      contextGeneration: 1)
    return GitSidebarRevertSelection(context: context, files: files, isAll: isAll)
  }
}
