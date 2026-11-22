import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

final class NativeChangesMutationActivityTests: XCTestCase {
  func testLocalHunkSuccessAndPrestartFailureKeepCapturedPaneAndOperation() throws {
    for lane in [DiffLaneIdentity.unstaged, .staged] {
      let mutation = hunk(lane)
      let success = try XCTUnwrap(draft(mutation, completion: .init(commandStartedDisposition: .succeeded)))
      XCTAssertEqual(success.actionID, lane == .staged ? "git.unstage_hunk" : "git.stage_hunk")
      XCTAssertEqual(success.status, .succeeded)
      XCTAssertEqual(success.context.paneID, "captured-pane")
      XCTAssertEqual(success.context.paneKind, .changes)
      XCTAssertEqual(success.context.repoPath, "/repo")
      XCTAssertEqual(success.metadata["command_start_observed"], .bool(true))
      let failure = try XCTUnwrap(draft(mutation, error: CancellationError()))
      XCTAssertEqual(failure.status, .failed)
      XCTAssertEqual(failure.metadata["command_start_observed"], .bool(false))
      XCTAssertEqual(failure.diagnosticCode, "git_changes_native_mutation_cancelled")
      XCTAssertEqual(failure.id, success.id, "An operation has one terminal Activity identity")
    }
  }

  func testAnchoredHunkActivityUsesHunkTerminology() throws {
    for lane in [DiffLaneIdentity.unstaged, .staged] {
      guard case .hunk(let file, let hunk, _) = hunk(lane) else { return XCTFail("Expected hunk") }
      let selected = try XCTUnwrap(hunk.lines.first { $0.kind == .addition || $0.kind == .deletion })
      let event = try XCTUnwrap(draft(.hunk(file, hunk, anchorLine: selected),
        completion: .init(commandStartedDisposition: .succeeded)))
      XCTAssertEqual(event.actionID, lane == .staged ? "git.unstage_hunk" : "git.stage_hunk")
      XCTAssertEqual(event.summary, lane == .staged ? "Unstaged one hunk." : "Staged one hunk.")
    }
  }

  func testHunkDetailsMatchTraceAcrossLanesOutcomesAndEndpoints() throws {
    for lane in [DiffLaneIdentity.unstaged, .staged] {
      let patch = "diff --git a/private-file b/private-file\n--- a/private-file\n+++ b/private-file\n"
        + "@@ -10,4 +10,5 @@\n before\n-private-old\n+private-new\n+private-extra\n unchanged\n-private-tail\n+private-tail-new\n"
      let file = try XCTUnwrap(GitUnifiedPatchParser().parse(Data(patch.utf8), lane: lane, generation: 0,
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0)).files.first)
      let hunk = try XCTUnwrap(file.hunks?.first)
      for repository in [GitRepositoryID(root: "/repo"), try remoteRepository()] {
        for failed in [false, true] {
          let event = try XCTUnwrap(draft(.hunk(file, hunk, anchorLine: hunk.lines[3]), repository: repository,
            completion: failed ? nil : .init(commandStartedDisposition: .succeeded),
            error: failed ? CancellationError() : nil))
          let expected: [String: ActivityMetadataValue] = [
            "diff.surface": .string("changes_pane"), "hunk.scope": .string("change_block"),
            "diff.mode": .string(lane == .staged ? "staged" : "unstaged"),
            "hunk.old.start": .number(11), "hunk.old.count": .number(1),
            "hunk.new.start": .number(11), "hunk.new.count": .number(2),
            "hunk.additions": .number(2), "hunk.deletions": .number(1),
            "git_hunk.old.start": .number(10), "git_hunk.old.count": .number(4),
            "git_hunk.new.start": .number(10), "git_hunk.new.count": .number(5)]
          for (key, value) in expected { XCTAssertEqual(event.metadata[key], value, key) }
          let trace = NativeChangesMutationActivity.traceAttributes(for: event)
          for (key, value) in GitHunkMutationDiagnostics.traceAttributes(expected) {
            XCTAssertEqual(trace[key], value, key)
          }
          XCTAssertEqual(trace["operation.id"], .string("operation"))
          XCTAssertEqual(trace["request.id"], .string("operation"))
          XCTAssertEqual(trace["pane.kind"], .string("changes"))
          XCTAssertEqual(trace["diagnostic.code"], failed ? .string("git_changes_native_mutation_cancelled") : nil)
          XCTAssertFalse(String(describing: event.metadata).contains("private-old"))
          if repository.endpoint != .local {
            XCTAssertNil(event.metadata["file.path"])
            XCTAssertNil(event.context.repoPath)
            XCTAssertFalse(String(describing: trace).contains("private-"))
          } else { XCTAssertEqual(event.metadata["file.path"], .string("private-file")) }
        }
      }
    }
  }

  func testLocalRevertRecordsOnlySuccessfulCompletionAndBulkStaysTraceOnly() throws {
    let file = GitChangedFile(path: "private-file", status: .modified)
    XCTAssertNotNil(draft(.revert([file]), completion: .init(commandStartedDisposition: .succeeded)))
    XCTAssertNil(draft(.revert([file]), error: CancellationError()))
    XCTAssertNil(draft(.all(.unstaged), completion: .init(commandStartedDisposition: .succeeded)))
    XCTAssertNil(draft(.all(.staged), error: CancellationError()))
  }

  func testRemoteBulkAndRevertRecordTerminalOutcomesWithoutProtectedContext() throws {
    let repository = try remoteRepository()
    let error = GitContractError(code: .commandFailed, repoRoot: repository.root,
      originalPath: "private-file", diagnosticCode: "git_outcome_uncertain",
      retrySuitability: .notRetryable, message: "private-stderr", redactedCommandSummary: "private-command")
    for mutation in [NativeChangesMutation.all(.unstaged), .all(.staged),
      .revert([GitChangedFile(path: "private-file", status: .modified)])] {
      let success = try XCTUnwrap(draft(mutation, repository: repository,
        completion: .init(commandStartedDisposition: .succeeded)))
      XCTAssertEqual(success.status, .succeeded)
      let uncertain = try XCTUnwrap(draft(mutation, repository: repository,
        completion: .init(commandStartedDisposition: .failed(error), commandStartObserved: true, outcomeUncertain: true)))
      XCTAssertEqual(uncertain.status, .failed)
      XCTAssertEqual(uncertain.metadata["outcome_uncertain"], .bool(true))
      XCTAssertEqual(uncertain.metadata["command_start_observed"], .bool(true))
      XCTAssertEqual(uncertain.diagnosticCode, "git_outcome_uncertain")
      XCTAssertNil(uncertain.context.cwd)
      XCTAssertNil(uncertain.context.repoPath)
      XCTAssertNil(uncertain.context.hostAlias)
      XCTAssertNil(uncertain.context.remoteContext)
      XCTAssertFalse(String(describing: uncertain).contains("private-"))
    }
  }

  func testRemotePrestartFailureRecordsFailureWithoutClaimingCommandStarted() throws {
    let failure = try XCTUnwrap(draft(.all(.unstaged), repository: remoteRepository(), error: CancellationError()))
    XCTAssertEqual(failure.status, .failed)
    XCTAssertEqual(failure.metadata["command_start_observed"], .bool(false))
    XCTAssertEqual(failure.metadata["outcome_uncertain"], .bool(false))
    XCTAssertEqual(failure.context.paneID, "captured-pane")
  }

  private func draft(_ mutation: NativeChangesMutation,
    repository: GitRepositoryID = GitRepositoryID(root: "/repo"),
    completion: GitOperationCompletion? = nil, error: Error? = nil) -> ActivityEventDraft? {
    NativeChangesMutationActivity.draft(for: mutation, paneID: "captured-pane",
      repositoryID: repository, operationID: GitOperationID("operation"), completion: completion, error: error)
  }

  private func remoteRepository() throws -> GitRepositoryID {
    let profile = try SSHProfileEditableDraft(displayName: "private-profile", address: "private-host.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    return GitRepositoryID(root: "/private-repository", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
  }

  private func hunk(_ lane: DiffLaneIdentity) -> NativeChangesMutation {
    let hunk = DiffHunk(hunkID: "hunk", header: "", oldRange: DiffRange(start: 1, count: 0),
      newRange: DiffRange(start: 1, count: 1), lines: [
        DiffLine(lineID: "line", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: "added")])
    let file = DiffFile(fileID: "file", displayPath: "private-file", oldDisplayPath: nil,
      status: .modified, stats: DiffStats(additions: 1, deletions: 0), language: nil,
      isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: [hunk], fallback: nil, lane: lane)
    return .hunk(file, hunk)
  }
}
