import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelRemoteSyncTests: XCTestCase {
  func testMismatchedGenerationDoesNotLeakOutcomeIntoNewContext() throws {
    let repositoryID = GitRepositoryID(root: "/repo")
    let stale = GitPanelRemoteSyncProjection(
      contextGeneration: 1,
      projection: GitRemoteSyncProjection(
        repositoryID: repositoryID, lastInlineOutcome: .unresolved))
    let model = GitPanelRemoteSyncModel(
      context: context(generation: 3),
      projection: stale)

    XCTAssertNil(model.outcomeTitle)
    XCTAssertNil(model.outcomeDetail)
  }

  func testSuccessfulOutcomeIsSilentAndEveryFailureHasConciseCopy() throws {
    let outcomes: [(GitRemoteSyncOutcome, String?)] = [
      (.succeeded, nil),
      (.notApplied(.rejected), "Remote operation was rejected."),
      (.authenticationRequired, "Authentication is required."),
      (.needsUserAction, "The operation needs your attention."),
      (.cancelled, "Remote operation cancelled."),
      (.timedOut, "Remote operation timed out."),
      (.stale, "Repository state changed before the operation could continue."),
      (.unresolved, "The remote result could not be confirmed."),
    ]
    let repositoryID = GitRepositoryID(root: "/repo")
    for (outcome, title) in outcomes {
      let projection = GitPanelRemoteSyncProjection(
        contextGeneration: 1,
        projection: GitRemoteSyncProjection(
          repositoryID: repositoryID, lastInlineOutcome: outcome))
      let model = GitPanelRemoteSyncModel(
        context: context(),
        projection: projection)
      XCTAssertEqual(model.outcomeTitle, title)
    }
  }

  func testRejectedCopyDoesNotOfferAutomaticRecovery() throws {
    let repositoryID = GitRepositoryID(root: "/repo")
    let model = GitPanelRemoteSyncModel(
      context: context(),
      projection: GitPanelRemoteSyncProjection(
        contextGeneration: 1,
        projection: GitRemoteSyncProjection(
          repositoryID: repositoryID,
          lastInlineOutcome: .notApplied(.rejected))))

    let detail = try XCTUnwrap(model.outcomeDetail)
    XCTAssertTrue(detail.contains("Inspect the remote or hook output"))
    XCTAssertFalse(detail.localizedCaseInsensitiveContains("retry"))
    XCTAssertFalse(detail.localizedCaseInsensitiveContains("force"))
    XCTAssertFalse(detail.localizedCaseInsensitiveContains("publish"))
  }

  func testOutcomeDetailUsesOperationSpecificDiagnosticCopy() throws {
    let repositoryID = GitRepositoryID(root: "/repo")
    let remote = try GitRemoteName("team")
    let cases: [(GitRemoteSyncAction, GitRemoteSyncOutcome, String, String)] = [
      (
        .fetch(remote), .notApplied(.rejected), "git_remote_sync_failed",
        "Inspect the remote or hook output before taking another action."
      ),
      (
        .pull, .needsUserAction, "git_remote_pull_needs_user_action",
        "Complete or abort the current merge or rebase in Git."
      ),
      (
        .push, .notApplied(.rejected), "git_remote_push_destination_absent",
        "Inspect the intended remote branch and upstream, then restore them explicitly outside this action."
      ),
      (
        .push, .notApplied(.rejected), "git_remote_push_non_fast_forward",
        "Fetch the remote changes and integrate them into the local branch before pushing again."
      ),
      (
        .publish(remote), .notApplied(.rejected), "git_remote_push_non_fast_forward",
        "Fetch the remote changes and integrate them into the local branch before pushing again."
      ),
      (
        .push, .notApplied(.rejected), "git_remote_push_rejected",
        "Inspect remote protection or hook output before taking another action."
      ),
      (
        .push, .authenticationRequired, "git_remote_authentication_required",
        "Check the configured Git credential helper or askpass integration."
      ),
      (
        .push, .unresolved, "git_remote_push_unresolved",
        "Fetch the affected exact remote to establish remote truth."
      ),
      (
        .push, .needsUserAction, "git_remote_refresh_reconciliation_failed",
        "The remote outcome was recorded, but refreshed local truth requires attention."
      ),
    ]
    for (action, outcome, code, expected) in cases {
      let model = GitPanelRemoteSyncModel(
        context: context(),
        projection: GitPanelRemoteSyncProjection(
          contextGeneration: 1,
          projection: GitRemoteSyncProjection(
            repositoryID: repositoryID, lastInlineOutcome: outcome,
            lastInlineAction: action, lastInlineDiagnosticCode: code,
            lastInlineDiagnosticMessage: "Service detail.")))

      XCTAssertEqual(model.outcomeDetail, expected, code)
      XCTAssertFalse(expected.localizedCaseInsensitiveContains("retry"), code)
      XCTAssertFalse(expected.localizedCaseInsensitiveContains("force"), code)
      XCTAssertFalse(expected.localizedCaseInsensitiveContains("publish"), code)
    }
  }

  private func context(generation: Int = 1) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: "/repo")
    return GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: "/repo",
      cwdSource: .shellReported, repositoryID: repositoryID, repoRoot: "/repo",
      pathKind: .directory,
      snapshot: GitRepositorySnapshot(
        repositoryID: repositoryID, displayName: "repo",
        branch: GitBranchSnapshot(currentName: "main"),
        availability: GitRepositoryAvailability(state: .available)),
      resolvedAt: .distantPast, requestID: GitRequestID("request"),
      contextGeneration: generation)
  }
}
