import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import Observation
import XCTest
import os

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testSidebarDiagnosticsProjectContextAndSuppressStaleActivity() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let original = runtime.gitFocusedRepoRuntimeStore
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    var activity: [ActivityEventDraft] = []
    let lines = OSAllocatedUnfairLock(initialState: [String]())
    let store = GitFocusedRepoRuntimeStore(
      resolver: original.resolver, cacheLookup: original.cacheLookup,
      refresher: original.refresher, stageFile: original.stageFile,
      unstageFile: original.unstageFile,
      stageFiles: original.stageFiles, unstageFiles: original.unstageFiles,
      stageAll: original.stageAll, unstageAll: original.unstageAll, commit: original.commit,
      traceRecorder: RuntimeTraceRecorder(lineSink: { line in lines.withLock { $0.append(line) } }),
      recordActivity: { activity.append($0) })
    let repositoryStore = GitRepositoryStore()
    model.executionBundle = try GitRepositoryServiceBundle(
      localRepositoryID: context.repositoryID, repositoryStore: repositoryStore,
      operationQueue: GitOperationQueue(repositoryStore: repositoryStore),
      contextGeneration: { _ in nil })
    store.models[context.workspaceTabID] = model
    var event = GitSidebarDiagnostic(.load, path: "private-file.swift")
    event.outcome = .failed
    event.needsAttention = true
    event.retainedStaleData = true
    store.recordSidebarDiagnostic(context, event)
    XCTAssertEqual(activity.count, 1)
    XCTAssertEqual(activity.first?.eventType, "git.sidebar.load.failed")
    XCTAssertFalse(String(describing: activity).contains("private-file.swift"))
    for outcome in [GitSidebarDiagnostic.Outcome.cancelled, .stale, .fallback, .succeeded] {
      event.outcome = outcome
      store.recordSidebarDiagnostic(context, event)
    }
    XCTAssertEqual(activity.count, 1)
    model.markUnavailable(
      .noTerminalContext, workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID)
    event.outcome = .failed
    store.recordSidebarDiagnostic(context, event)
    XCTAssertEqual(activity.count, 1, "An obsolete repository must not create an Activity alert")
    let profile = try SSHProfileEditableDraft(
      displayName: "Secret host", address: "secret.invalid", username: "secret-user"
    )
    .makeProfile(id: UUID(), createdAt: .distantPast, updatedAt: .distantPast)
    let remote = GitRepositoryID(
      root: "/secret-root", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    let remoteContext = GitFocusedRepoContext(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID, sourcePaneTitle: "secret-pane",
      sourcePaneIndex: 0,
      localCWD: "/secret-root", cwdSource: context.cwdSource, repositoryID: remote,
      repoRoot: remote.root,
      resolvedAt: Date(), requestID: context.requestID, contextGeneration: context.contextGeneration
    )
    store.recordSidebarDiagnostic(remoteContext, event)
    let trace = try XCTUnwrap(lines.withLock { $0.last })
    XCTAssertTrue(trace.contains("git.sidebar.load.failed"))
    XCTAssertTrue(trace.contains("stale_data.retained"))
    XCTAssertFalse(trace.contains("private-file"))
    XCTAssertFalse(trace.contains("secret"))
  }

  func testLocalRevertSuccessCreatesOneActivityEntry() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    var activity: [ActivityEventDraft] = []
    let model = GitFocusedRepoRuntimeModel(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      resolver: { _, _ in fatalError() }, cacheLookup: { _ in nil },
      refresher: { _ in fatalError() },
      stageFile: { _ in fatalError() }, unstageFile: { _ in fatalError() },
      stageFiles: { _ in fatalError() }, unstageFiles: { _ in fatalError() },
      stageAll: { _ in fatalError() }, unstageAll: { _ in fatalError() },
      commit: { _ in fatalError() },
      traceRecorder: nil, recordActivity: { activity.append($0) })
    let mutation = GitFocusedRepoMutation.revert(
      GitFocusedRepoRevertMutation(
        context: context,
        files: [GitChangedFile(path: "private-file.swift")],
        operationID: GitOperationID("revert-test"), requestID: GitRequestID("revert-test")))
    model.recordMutationActivity(
      mutation,
      execution: .succeeded(
        GitOperationCompletion(
          refreshDomains: [.status],
          commandStartedDisposition: .succeeded, commandStartObserved: true)))
    XCTAssertEqual(activity.count, 1)
    XCTAssertEqual(activity.first?.eventType, "git.revert_file.succeeded")
    XCTAssertFalse(String(describing: activity).contains("private-file.swift"))
  }

  func testHunkActivityAndTracesCoverBothLanesAndEndpointsWithoutDuplicates() throws {
    let profile = try SSHProfileEditableDraft(
      displayName: "private-host", address: "private.invalid", username: "private-user"
    )
    .makeProfile(id: UUID(), createdAt: .distantPast, updatedAt: .distantPast)
    let remote = GitRepositoryID(
      root: "/private-remote-root", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    for repository in [GitRepositoryID(root: "/local-repo"), remote] {
      for lane in [DiffLaneIdentity.unstaged, .staged] {
        for outcome in ["success", "failure", "uncertain", "not-started"] {
          var activity: [ActivityEventDraft] = []
          let lines = OSAllocatedUnfairLock(initialState: [String]())
          let model = GitFocusedRepoRuntimeModel(
            workspaceID: "workspace", workspaceTabID: "tab",
            resolver: { _, _ in fatalError() }, cacheLookup: { _ in nil },
            refresher: { _ in fatalError() },
            stageFile: { _ in fatalError() }, unstageFile: { _ in fatalError() },
            stageFiles: { _ in fatalError() }, unstageFiles: { _ in fatalError() },
            stageAll: { _ in fatalError() }, unstageAll: { _ in fatalError() },
            commit: { _ in fatalError() },
            traceRecorder: RuntimeTraceRecorder(lineSink: { line in
              lines.withLock { $0.append(line) }
            }),
            recordActivity: { activity.append($0) })
          let context = GitFocusedRepoContext(
            workspaceID: "workspace", workspaceTabID: "tab",
            sourcePaneContentID: "pane", sourcePaneTitle: "private-pane", sourcePaneIndex: 0,
            localCWD: repository.root, cwdSource: .shellReported, repositoryID: repository,
            repoRoot: repository.root,
            resolvedAt: Date(), requestID: GitRequestID("context-request"), contextGeneration: 1)
          let file = try XCTUnwrap(
            GitUnifiedPatchParser().parse(
              Data(
                "diff --git a/private-file.swift b/private-file.swift\n--- a/private-file.swift\n+++ b/private-file.swift\n@@ -4,3 +4,3 @@\n-private-before\n+private-after\n context\n-private-tail\n+private-tail-after\n"
                  .utf8),
              lane: lane, generation: 0, renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0)
            ).files.first)
          let mutation = GitFocusedRepoMutation.hunk(
            GitFocusedRepoHunkMutation(
              context: context,
              file: file, hunk: try XCTUnwrap(file.hunks?.first),
              anchorLine: file.hunks?.first?.lines.first,
              operationID: GitOperationID("hunk-operation"),
              requestID: GitRequestID("hunk-request")))
          let isStage = lane == .unstaged
          let action = isStage ? "git.stage_hunk" : "git.unstage_hunk"
          model.publishMutationRequested(mutation)
          if outcome == "success" {
            model.recordMutationActivity(
              mutation,
              execution: .succeeded(
                GitOperationCompletion(
                  refreshDomains: [.status],
                  commandStartedDisposition: .succeeded, commandStartObserved: true)))
            model.publishSuccessfulMutation(mutation)
          } else {
            let failure = GitContractError(
              code: .commandFailed, operationFamily: isStage ? .stage : .unstage,
              diagnosticCode: outcome == "uncertain" ? "git_outcome_uncertain" : "git_hunk_changed",
              retrySuitability: .retryAfterUserAction, message: "private-error token=private-token")
            let execution: GitFocusedRepoMutationExecution =
              outcome == "not-started"
              ? .failed(failure)
              : .succeeded(
                GitOperationCompletion(
                  refreshDomains: [.status], commandStartedDisposition: .failed(failure),
                  commandStartObserved: true, outcomeUncertain: outcome == "uncertain"))
            model.recordMutationActivity(mutation, execution: execution)
            model.publishFailedMutation(mutation, error: failure)
          }
          XCTAssertEqual(activity.count, 1, "\(lane) \(repository.endpoint) \(outcome)")
          let event = try XCTUnwrap(activity.first)
          XCTAssertEqual(
            event.eventType, "\(action).\(outcome == "success" ? "succeeded" : "failed")")
          XCTAssertEqual(event.actionID, mutation.actionID)
          XCTAssertEqual(event.metadata["operation_id"], .string("hunk-operation"))
          XCTAssertEqual(event.metadata["request_id"], .string("hunk-request"))
          XCTAssertEqual(event.metadata["diff.surface"], .string("git_panel"))
          XCTAssertEqual(event.metadata["hunk.scope"], .string("change_block"))
          XCTAssertEqual(event.metadata["hunk.old.start"], .number(4))
          XCTAssertEqual(event.metadata["hunk.old.count"], .number(1))
          XCTAssertEqual(event.metadata["hunk.new.start"], .number(4))
          XCTAssertEqual(event.metadata["hunk.new.count"], .number(1))
          XCTAssertEqual(event.metadata["git_hunk.old.count"], .number(3))
          XCTAssertEqual(event.metadata["hunk.additions"], .number(1))
          XCTAssertEqual(event.metadata["hunk.deletions"], .number(1))
          XCTAssertEqual(event.status, outcome == "success" ? .succeeded : .failed)
          XCTAssertEqual(event.attentionState, outcome == "success" ? .none : .unread)
          if outcome == "success" {
            XCTAssertEqual(event.summary, isStage ? "Staged one hunk." : "Unstaged one hunk.")
          } else if outcome != "uncertain" {
            XCTAssertEqual(
              event.summary,
              "Could not \(isStage ? "stage" : "unstage") the hunk. Refresh the diff before retrying."
            )
          } else {
            XCTAssertTrue(event.summary.contains("unknown") || event.summary.contains("uncertain"))
          }
          let trace = lines.withLock { $0.joined(separator: "\n") }
          XCTAssertTrue(trace.contains("\(action).requested"))
          XCTAssertTrue(
            trace.contains("\(action).\(outcome == "success" ? "succeeded" : "failed")"))
          XCTAssertTrue(trace.contains("hunk-operation"))
          XCTAssertTrue(trace.contains("hunk-request"))
          XCTAssertTrue(trace.contains("hunk.old.start"))
          XCTAssertTrue(trace.contains("hunk.new.count"))
          for line in lines.withLock({ $0 }) where line.contains("\"hunk.scope\"") {
            let record = try XCTUnwrap(
              JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
            XCTAssertEqual(attributes["hunk.old.count"] as? Int, 1)
            XCTAssertEqual(attributes["hunk.new.count"] as? Int, 1)
            XCTAssertEqual(attributes["git_hunk.old.count"] as? Int, 3)
            XCTAssertEqual(attributes["hunk.additions"] as? Int, 1)
          }
          XCTAssertFalse(trace.contains("private-before"))
          XCTAssertFalse(trace.contains("private-after"))
          XCTAssertFalse(String(describing: activity).contains("private-error"))
          XCTAssertFalse(String(describing: activity).contains("private-token"))
          if repository.endpoint != .local {
            XCTAssertFalse(trace.contains("private-"))
            XCTAssertFalse(String(describing: activity).contains("private-"))
            XCTAssertEqual(
              event.metadata["command_start_observed"], .bool(outcome != "not-started"))
            XCTAssertEqual(event.metadata["outcome_uncertain"], .bool(outcome == "uncertain"))
          }
          let count = activity.count
          model.publishStaleMutation(mutation)
          XCTAssertEqual(activity.count, count, "Discarding a stale UI result is trace-only")
          let stale = try XCTUnwrap(lines.withLock { $0.last })
          XCTAssertTrue(stale.contains("\(action).stale_result_discarded"))
          XCTAssertTrue(stale.contains("hunk-operation"))
          XCTAssertTrue(stale.contains("hunk-request"))
          if repository.endpoint != .local { XCTAssertFalse(stale.contains("private-")) }
        }
      }
    }
  }

  func testLocalHunkFailureRemainsInActivityAfterRetargetDuringExecution() async throws {
    var activity: [ActivityEventDraft] = []
    let completed = expectation(description: "Mutation completed after retarget")
    let lines = OSAllocatedUnfairLock(initialState: [String]())
    var model: GitFocusedRepoRuntimeModel!
    model = GitFocusedRepoRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab",
      resolver: { _, _ in fatalError() }, cacheLookup: { _ in nil },
      refresher: { _ in fatalError() },
      beginCoordinatedMutation: { _, _ in
        model.markUnavailable(.noTerminalContext, workspaceID: "workspace", workspaceTabID: "tab")
      }, endCoordinatedMutation: { _, _ in completed.fulfill() },
      stageFile: { _ in fatalError() }, unstageFile: { _ in fatalError() },
      stageFiles: { _ in fatalError() }, unstageFiles: { _ in fatalError() },
      stageAll: { _ in fatalError() }, unstageAll: { _ in fatalError() },
      commit: { _ in fatalError() },
      traceRecorder: RuntimeTraceRecorder(lineSink: { line in lines.withLock { $0.append(line) } }),
      recordActivity: { activity.append($0) })
    let context = GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: "/local-repo", cwdSource: .shellReported,
      repositoryID: GitRepositoryID(root: "/local-repo"), repoRoot: "/local-repo",
      resolvedAt: Date(), requestID: GitRequestID("context"), contextGeneration: 0)
    model.replaceStateForTesting(.resolved(context))
    let file = try XCTUnwrap(
      GitUnifiedPatchParser().parse(
        Data(
          "diff --git a/file.swift b/file.swift\n--- a/file.swift\n+++ b/file.swift\n@@ -1 +1 @@\n-old\n+new\n"
            .utf8),
        lane: .unstaged, generation: 0, renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0)
      ).files.first)
    let mutation = GitFocusedRepoMutation.hunk(
      GitFocusedRepoHunkMutation(
        context: context,
        file: file, hunk: try XCTUnwrap(file.hunks?.first),
        operationID: GitOperationID("retargeted-hunk"),
        requestID: GitRequestID("retargeted-request")))
    // A missing execution bundle fails after the mutation boundary has retargeted the model.
    XCTAssertEqual(model.startMutation(.started(mutation)), .succeeded)
    await fulfillment(of: [completed], timeout: 2)
    XCTAssertNil(
      model.lastInlineFailure, "Do not show the old repository's failure in the new sidebar")
    XCTAssertEqual(activity.count, 1)
    XCTAssertEqual(activity.first?.eventType, "git.stage_hunk.failed")
    XCTAssertEqual(activity.first?.metadata["operation_id"], .string("retargeted-hunk"))
    XCTAssertEqual(activity.first?.context.paneID, "pane")
    let traces = lines.withLock { $0 }
    XCTAssertEqual(traces.filter { $0.contains("git.stage_hunk.failed") }.count, 1)
    XCTAssertEqual(traces.filter { $0.contains("git.stage_hunk.stale_result_discarded") }.count, 1)
  }

  func testHunkCapturedSelectionRefusesRetargetAndClearsBusyState() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let changed = snapshot(
      repoRoot: canonicalPath(repo),
      files: [
        GitChangedFile(
          path: "sample.txt", status: .modified, unstagedState: .modified, bucket: .unstaged),
        GitChangedFile(
          path: "sibling.txt", status: .modified, unstagedState: .modified, bucket: .unstaged),
      ])
    let refresher = RecordingGitRefreshService(snapshots: [changed])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path, gitRepositoryRefresh: { await refresher.refresh($0) })
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = try resolvedContext(in: runtime)
    let parsed = GitUnifiedPatchParser().parse(
      Data(
        "diff --git a/sample.txt b/sample.txt\n--- a/sample.txt\n+++ b/sample.txt\n@@ -1 +1 @@\n-old\n+new\n"
          .utf8),
      lane: .unstaged, generation: 0, renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0))
    let file = try XCTUnwrap(parsed.files.first)
    let hunk = try XCTUnwrap(file.hunks?.first)
    let coordinator = model.mutationCoordinator
    guard
      case .started(let mutation) = coordinator.prepareHunk(
        context: context, file: file, hunk: hunk)
    else {
      return XCTFail("Hunk should prepare the captured selection")
    }
    XCTAssertEqual(mutation.actionID, "git.stage_hunk")
    XCTAssertFalse(model.isBulkOperationPending)
    guard
      case .started(let sibling) = coordinator.prepareFile(
        context: context, path: "sibling.txt", operation: .stage)
    else {
      return XCTFail("An unrelated file must remain stageable during hunk staging")
    }
    coordinator.finish(sibling)
    guard case .refused = coordinator.prepareHunk(context: context, file: file, hunk: hunk),
      case .refused = coordinator.prepareBulk(context: context, operation: .stage)
    else {
      return XCTFail("Mutations must not overlap a pending hunk")
    }
    coordinator.finish(mutation)
    XCTAssertFalse(model.isBulkOperationPending)
    guard
      case .started(let retry) = coordinator.prepareHunk(context: context, file: file, hunk: hunk)
    else {
      return XCTFail("Hunk controls should be available after completion")
    }
    coordinator.finish(retry)
    let provider = runtime.gitFocusedRepoRuntimeStore.sidebarDiffProvider
    model.markUnavailable(
      .noTerminalContext, workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID)
    XCTAssertNotNil(provider.applyHunk?(context, file, hunk, nil))
  }

  func testRevertCapturedSelectionRefusesRetargetAndBusyState() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let file = repo.appendingPathComponent("keep.txt")
    try "keep\n".write(to: file, atomically: true, encoding: .utf8)
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = try resolvedContext(in: runtime)
    let files = try XCTUnwrap(context.snapshot?.workingTree.changedFiles)
    XCTAssertFalse(files.isEmpty)
    guard
      case .started(let mutation) = model.mutationCoordinator.prepareRevert(
        context: context, files: files)
    else {
      return XCTFail("Revert should prepare the captured unstaged selection")
    }
    XCTAssertTrue(model.isBulkOperationPending)
    guard case .refused = model.mutationCoordinator.prepareBulk(context: context, operation: .stage)
    else {
      return XCTFail("Staging must not overlap Revert")
    }
    model.mutationCoordinator.finish(mutation)
    XCTAssertFalse(model.isBulkOperationPending)
    let provider = runtime.gitFocusedRepoRuntimeStore.sidebarDiffProvider
    model.markUnavailable(
      .noTerminalContext, workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID)
    XCTAssertNotNil(provider.revert?(context, files))
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "keep\n")
  }

  func testCommitCompletionPreservesDraftEditedWhilePending() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let staged = snapshot(
      repoRoot: canonicalPath(repo),
      files: [
        GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
      ])
    let refresher = RecordingGitRefreshService(snapshots: [staged])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { await refresher.refresh($0) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    model.updateCommitDraft("  first commit  ")
    guard
      case .started(let mutation) = model.mutationCoordinator.prepareCommit(
        context: model.state.resolvedContext, message: model.commitDraft
      )
    else { return XCTFail("Commit should start") }
    model.updateCommitDraft("next commit")
    model.publishSuccessfulMutation(mutation)
    XCTAssertEqual(model.commitDraft, "next commit")
    model.mutationCoordinator.finish(mutation)

    guard
      case .started(let unchanged) = model.mutationCoordinator.prepareCommit(
        context: model.state.resolvedContext, message: model.commitDraft
      )
    else { return XCTFail("Second commit should start") }
    let target = try XCTUnwrap(model.target)
    model.markUnavailable(
      .noTerminalContext, workspaceID: target.workspaceID, workspaceTabID: target.workspaceTabID)
    model.clearSubmittedCommitDraft(unchanged)
    _ = await model.retargetAndResolve(target)
    XCTAssertEqual(model.commitDraft, "")
  }

  func testMutationFailureShowsSanitizedDetailOnlyInline() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = try resolvedContext(in: runtime)
    let mutation = GitFocusedRepoMutation.bulk(
      GitFocusedRepoBulkMutation(
        context: context, operation: .stage,
        operationID: GitOperationID("failure-detail"), requestID: GitRequestID("failure-detail")
      ))
    let detail = "The index is locked by another Git process. token=private-token-value"
    model.publishFailedMutation(
      mutation,
      error: GitContractError(
        code: .commandFailed, operationFamily: .stage, diagnosticCode: "git_index_locked",
        retrySuitability: .retryAfterUserAction, message: detail
      ))
    XCTAssertEqual(model.lastInlineFailure?.message, GitDiagnosticText.domainMessage(detail))
    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertFalse(events.contains { $0.draft.message?.contains("index is locked") == true })
    model.publishFailedMutation(
      mutation,
      error: GitErrorClassifier.uncertainOutcome(
        repoRoot: context.repoRoot, family: .stage
      ))
    XCTAssertEqual(
      model.lastInlineFailure?.recovery,
      "Refresh Git status and inspect the result before another operation.")
  }

  func testSuccessfulMutationWithFailedReadbackOffersRefreshWithoutReplay() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(snapshots: [
      snapshot(repoRoot: canonicalPath(repo), files: [])
    ])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { await refresher.refresh($0) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = try resolvedContext(in: runtime)
    let mutation = GitFocusedRepoMutation.bulk(
      GitFocusedRepoBulkMutation(
        context: context, operation: .stage,
        operationID: GitOperationID("readback"), requestID: GitRequestID("readback")
      ))
    model.publishSuccessfulMutation(mutation)
    await model.refreshAfterMutation(
      mutation, completion: GitOperationCompletion(refreshDomains: [.status]))
    XCTAssertEqual(model.lastInlineFailure?.diagnosticCode, "git_mutation_refresh_failed")
    XCTAssertEqual(
      model.lastInlineFailure?.message,
      "Git completed the operation, but the panel could not refresh.")
    XCTAssertEqual(
      model.lastInlineFailure?.recovery,
      "Refresh Git status to see the result. Do not repeat the operation.")
    let requests = await refresher.requests()
    XCTAssertEqual(requests.count, 2)
  }

  func testSuccessfulMutationWithRejectedCoordinatedReadbackRecordsRefreshFailure() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let target = try XCTUnwrap(try focusedGitModel(in: runtime).target)
    let profile = try SSHProfileEditableDraft(
      displayName: "Private profile", address: "private-host.invalid", username: "private-user"
    ).makeProfile(id: UUID(), createdAt: .distantPast, updatedAt: .distantPast)
    let remote = GitRepositoryEndpoint.ssh(try SSHPaneLaunchIdentity(profile: profile))
    for endpoint in [GitRepositoryEndpoint.local, remote] {
      for acceptance in [GitFocusedRepoRefreshAcceptance.unavailable, .superseded] {
        var activity: [ActivityEventDraft] = []
        let model = GitFocusedRepoRuntimeModel(
          workspaceID: target.workspaceID, workspaceTabID: target.workspaceTabID,
          resolver: { path, _ in
            .resolved(root: path, originalPath: path, pathKind: .repositoryRoot, endpoint: endpoint)
          },
          cacheLookup: { _ in nil },
          refresher: { _ in fatalError("Coordinated refresh must own readback") },
          coordinatedRefresh: { _, _, _, _ in acceptance },
          stageFile: { _ in fatalError("Never replay a mutation") },
          unstageFile: { _ in fatalError("Never replay a mutation") },
          stageFiles: { _ in fatalError("Never replay a mutation") },
          unstageFiles: { _ in fatalError("Never replay a mutation") },
          stageAll: { _ in fatalError("Never replay a mutation") },
          unstageAll: { _ in fatalError("Never replay a mutation") },
          commit: { _ in fatalError("Never replay a mutation") },
          traceRecorder: nil, recordActivity: { activity.append($0) }
        )
        _ = await model.retargetAndResolve(target)
        let context = try XCTUnwrap(model.state.resolvedContext)
        let mutation = GitFocusedRepoMutation.bulk(
          GitFocusedRepoBulkMutation(
            context: context, operation: .stage,
            operationID: GitOperationID("coordinated-readback"),
            requestID: GitRequestID("coordinated-readback")
          ))
        await model.refreshAfterMutation(
          mutation, completion: GitOperationCompletion(refreshDomains: [.status]))
        if acceptance == .superseded {
          XCTAssertNil(model.lastInlineFailure)
          XCTAssertTrue(activity.isEmpty)
          continue
        }
        XCTAssertEqual(model.lastInlineFailure?.diagnosticCode, "git_mutation_refresh_failed")
        XCTAssertTrue(activity.contains { $0.eventType == "git.mutation.refresh_failed" })
        if endpoint != .local {
          XCTAssertNil(activity.first?.context.repoPath)
          XCTAssertEqual(
            activity.first?.message, "Git completed the operation, but the panel could not refresh."
          )
        }
      }
    }
  }

  func testFailedCommitDetailSurvivesReadbackAndAutomaticRefreshUntilManualRefresh() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let staged = snapshot(
      repoRoot: canonicalPath(repo),
      files: [
        GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
      ])
    let refresher = RecordingGitRefreshService(snapshots: [staged, staged, staged, staged])
    let failure = GitContractError(
      code: .commandFailed, operationFamily: .commit, diagnosticCode: "git_hook_failed",
      retrySuitability: .retryAfterUserAction, message: "The commit hook rejected the message."
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { await refresher.refresh($0) },
      gitCommit: { _ in
        GitOperationCompletion(
          refreshDomains: [.status], commandStartedDisposition: .failed(failure))
      }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    model.updateCommitDraft("commit draft")
    XCTAssertEqual(model.commitFromUserAction(message: nil), .succeeded)
    for _ in 0..<200 {
      if await refresher.requests().count == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let failurePublished = await waitUntilGitContext {
      model.lastInlineFailure?.diagnosticCode == failure.diagnosticCode
    }
    XCTAssertTrue(failurePublished)
    XCTAssertEqual(model.lastInlineFailure?.message, failure.message)
    XCTAssertEqual(model.commitDraft, "commit draft")
    await model.refreshSnapshot(kind: .automatic, operationID: nil)
    XCTAssertEqual(model.lastInlineFailure?.message, failure.message)
    XCTAssertEqual(
      try runtime.activityEventStore.recent(limit: 10).filter {
        $0.draft.eventType == "git.commit.failed"
      }.count, 1)
    await model.refreshSnapshot(kind: .manual, operationID: nil)
    XCTAssertNil(model.lastInlineFailure)
  }

  func testMutationCompletionInvalidatesNativePanelAfterReadbackWithoutAnotherRefresh()
    async throws
  {
    for operation in [GitFocusedRepoRowOperation.stage, .unstage] {
      for scope in ["file", "folder", "bulk"] {
        let label = "\(operation.rawValue) \(scope)"
        let repo = try makeGitRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let paths = ["Sources/first.swift", "Sources/second.swift"]
        let initialFiles = paths.map {
          GitChangedFile(
            path: $0,
            stagedState: operation == .unstage ? .modified : .none,
            unstagedState: operation == .stage ? .modified : .none,
            bucket: operation == .stage ? .unstaged : .staged
          )
        }
        let completedFiles = initialFiles.enumerated().map { index, file in
          if scope == "file", index != 0 { return file }
          return GitChangedFile(
            path: file.path,
            stagedState: operation == .stage ? .modified : .none,
            unstagedState: operation == .unstage ? .modified : .none,
            bucket: operation == .stage ? .staged : .unstaged
          )
        }
        let refresher = RecordingGitRefreshService(
          snapshots: [
            snapshot(repoRoot: canonicalPath(repo), files: initialFiles),
            snapshot(repoRoot: canonicalPath(repo), files: completedFiles),
          ]
        )
        let runtime = try makeRuntime(
          defaultTerminalCWD: repo.path,
          gitRepositoryRefresh: { request in await refresher.refresh(request) }
        )
        await runtime.reconcileGitFocusedRepoRuntime()
        let model = try focusedGitModel(in: runtime)
        let coordinator = model.mutationCoordinator
        let context = try resolvedContext(in: runtime)
        let tabID = runtime.workspaceTabStore.selectedTabID
        let startInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
          _ = nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
        } onChange: {
          startInvalidated.withLock { $0 = true }
        }
        let preparation: GitFocusedRepoMutationPreparation
        switch scope {
        case "file":
          preparation = coordinator.prepareFile(
            context: context, path: paths[0], operation: operation
          )
        case "folder":
          preparation = coordinator.prepareFolder(
            context: context, path: "Sources",
            sectionID: "tracked", operation: operation
          )
        default:
          preparation = coordinator.prepareBulk(context: context, operation: operation)
        }
        guard case .started(let mutation) = preparation else {
          XCTFail("Expected mutation to start: \(label)")
          continue
        }
        XCTAssertTrue(startInvalidated.withLock { $0 }, label)

        await model.refreshAfterMutation(
          mutation, completion: GitOperationCompletion(refreshDomains: [.status])
        )
        XCTAssertEqual(
          model.state.resolvedContext?.snapshot?.workingTree.changedFiles, completedFiles, label
        )
        let invalidated = OSAllocatedUnfairLock(initialState: false)
        let pending = withObservationTracking {
          nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
        } onChange: {
          invalidated.withLock { $0 = true }
        }
        XCTAssertEqual(pending.isBulkOperationPending, scope == "bulk", label)
        XCTAssertEqual(
          Set(pending.pendingRowOperations.keys),
          scope == "bulk" ? [] : Set(scope == "file" ? [paths[0]] : paths), label
        )

        coordinator.finish(mutation)

        XCTAssertTrue(invalidated.withLock { $0 }, label)
        let completed = nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
        XCTAssertFalse(completed.isBulkOperationPending, label)
        XCTAssertTrue(completed.pendingRowOperations.isEmpty, label)
        let requests = await refresher.requests()
        XCTAssertEqual(requests.count, 2, label)
      }
    }
  }

  func testSuccessfulMutationRefreshesCapturedRepoAfterSidebarRetargetOrClose() async throws {
    for transition in SidebarMutationLifetimeTransition.allCases {
      let originalRepo = try makeGitRepository()
      let secondRepo = try makeGitRepository()
      defer {
        try? FileManager.default.removeItem(at: originalRepo)
        try? FileManager.default.removeItem(at: secondRepo)
      }
      let originalRoot = canonicalPath(originalRepo)
      let file = GitChangedFile(
        path: "App.swift",
        status: .modified,
        unstagedState: .modified,
        bucket: .unstaged
      )
      let harness = RuntimeGitRefreshHarness(files: [file])
      let mutations = DeferredGitMutationService()
      let runtime = try makeMutationLifetimeRuntime(
        repositoryURL: originalRepo,
        harness: harness,
        stageFile: { request in try await mutations.stage(request) }
      )

      await runtime.reconcileGitFocusedRepoRuntime()
      dispatchMutationLifetime("workspace_tab.toggle_git_sidebar", in: runtime)
      let sidebarReady = await harness.waitForAcquisitionCount(1)
      XCTAssertTrue(sidebarReady, transition.rawValue)
      let terminalPaneID = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
      )
      try realizeMutationLifetimeDiff(path: file.path, in: runtime)
      let changesReady = await harness.waitForDiffReceiptCount(1)
      XCTAssertTrue(changesReady, transition.rawValue)
      let initialDiffGeneration = await harness.latestDiffGeneration()

      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: "git.stage_file", payload: ["path": .string(file.path)]),
          context: runtime.currentActionContext()
        ),
        .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
      )
      try await mutations.waitForStageCount(1)
      let requests = await mutations.stageRequests()
      let mutationRequest = try XCTUnwrap(requests.first)

      switch transition {
      case .retarget:
        runtime.recordNvimTerminalContextProvider(
          localProvider(workingDirectory: secondRepo.path),
          for: terminalPaneID
        )
        await runtime.reconcileGitFocusedRepoRuntime()
        XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(secondRepo))
      case .close:
        try focusedGitModel(in: runtime).close()
      }

      await mutations.completeStage(
        at: 0,
        with: .success(GitOperationCompletion(refreshDomains: [.status]))
      )
      let refreshCompleted = await harness.waitForRequest(
        operationID: mutationRequest.operationID
      )
      XCTAssertTrue(refreshCompleted, transition.rawValue)
      let recordedRequest = await harness.request(operationID: mutationRequest.operationID)
      let completedRequest = try XCTUnwrap(recordedRequest)
      XCTAssertEqual(
        completedRequest.acquisition.repositoryID,
        GitRepositoryID(root: originalRoot),
        transition.rawValue
      )
      XCTAssertEqual(completedRequest.requestedSlices, [.workingTree], transition.rawValue)
      XCTAssertEqual(
        completedRequest.effect.operationIDs,
        [mutationRequest.operationID],
        transition.rawValue
      )
      XCTAssertTrue(completedRequest.hasDiffReceipt, transition.rawValue)
      XCTAssertGreaterThanOrEqual(
        try XCTUnwrap(completedRequest.latestDiffGeneration),
        try XCTUnwrap(initialDiffGeneration),
        transition.rawValue
      )
      let emittedSignalCount = await harness.emittedSignalCount()
      XCTAssertEqual(emittedSignalCount, 0, transition.rawValue)
    }
  }

  private func dispatchMutationLifetime(
    _ actionID: ActionID,
    payload: [String: ActionPayload] = [:],
    in runtime: IbudoRuntime
  ) {
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: actionID, payload: payload),
      context: runtime.currentActionContext()
    )
  }

  private func realizeMutationLifetimeDiff(
    path: String,
    in runtime: IbudoRuntime
  ) throws {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    dispatchMutationLifetime(
      "git.open_diff_pane",
      payload: ["path": .string(path)],
      in: runtime
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }
    )
    let surface = try XCTUnwrap(
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(
        for: runtime.workspaceTabStore.selectedTabID
      )
    )
    let paneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let tabID = try XCTUnwrap(surface.tabID(for: pane.id))
    let request = try XCTUnwrap(surface.renderRequest(for: tabID, in: paneID))
    _ = runtime.diffPaneContentRenderer()(request)
    try refocusLastTerminal(in: runtime)
  }

  private func makeMutationLifetimeRuntime(
    repositoryURL: URL,
    harness: RuntimeGitRefreshHarness,
    stageFile: @escaping GitFocusedRepoRuntimeFileMutation
  ) throws -> IbudoRuntime {
    try makeRuntime(
      defaultTerminalCWD: repositoryURL.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, _ in
        try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in await harness.startWatching() },
      gitStageFile: stageFile
    )
  }
}

private enum SidebarMutationLifetimeTransition: String, CaseIterable {
  case retarget
  case close
}
