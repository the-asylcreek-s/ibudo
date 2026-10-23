import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testDiffClassificationEmitsAllowlistedParsingFallbackDiagnostic() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/private/secret/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["private/source.swift"]))
    await harness.waitUntil {
      model.presentationState == .ready
        && harness.diagnostics.contains(where: { $0.phase == .parsingFallback })
        && harness.diagnostics.contains {
          $0.phase == .refresh && $0.result == .succeeded
        }
    }

    let diagnostic = try XCTUnwrap(
      harness.diagnostics.last(where: { $0.phase == .parsingFallback }))
    XCTAssertEqual(diagnostic.result, .succeeded)
    XCTAssertEqual(diagnostic.diagnosticCode, "git_changes_diff_complete")
    XCTAssertFalse(String(describing: diagnostic).contains("/private/secret/repo"))
    XCTAssertFalse(String(describing: diagnostic).contains("private/source.swift"))
    let parsingIndex = try XCTUnwrap(
      harness.diagnostics.firstIndex { $0.phase == .parsingFallback })
    let refreshIndex = try XCTUnwrap(
      harness.diagnostics.firstIndex { $0.phase == .refresh && $0.result == .succeeded })
    XCTAssertLessThan(parsingIndex, refreshIndex)
  }

  func testFileFallbackOverridesCompleteClassificationWithoutLeakingReason() async throws {
    for (reason, code) in [
      ("parse_failed", "git_changes_diff_parse_failed"),
      ("/private/raw/parser failure", "git_changes_diff_fallback"),
    ] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/private/secret/repo")
      defer {
        model.cancel()
        harness.cancelAll()
      }

      model.load()
      await harness.waitForAcquisitionCount(1)
      harness.completeNext(
        with: harness.fallbackSnapshot(
          generation: 1, paths: ["private/source.swift"], fallbackReason: reason))
      await harness.waitUntil {
        model.presentationState == .ready
          && harness.diagnostics.contains { $0.phase == .parsingFallback }
      }

      let diagnostic = try XCTUnwrap(
        harness.diagnostics.last { $0.phase == .parsingFallback })
      XCTAssertEqual(diagnostic.diagnosticCode, code)
      if reason != "parse_failed" {
        XCTAssertFalse(diagnostic.description.contains(reason))
      }
      XCTAssertFalse(diagnostic.description.contains("private/source.swift"))
    }
  }

  func testDiffErrorsUseStableCodesAndCancellationDoesNotRecordActivity() async throws {
    let cases: [(Error, ChangesPaneRuntimeDiagnosticResult, String, Int)] = [
      (GitChangesDiffError.timeout, .failed, "git_changes_diff_timeout", 1),
      (GitChangesDiffError.commandFailed, .failed, "git_changes_diff_command_failed", 1),
      (GitChangesDiffError.cancelled, .cancelled, "git_changes_diff_cancelled", 0),
      (CancellationError(), .cancelled, "git_changes_diff_cancelled", 0),
    ]
    for (error, result, code, activityCount) in cases {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/captured/repo")
      defer {
        model.cancel()
        harness.cancelAll()
      }

      model.load()
      await harness.waitForAcquisitionCount(1)
      harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
      await harness.waitUntil { model.presentationState == .ready }
      model.refresh()
      await harness.waitForAcquisitionCount(2)
      harness.failNext(with: error)
      await harness.waitUntil {
        harness.diagnostics.contains {
          $0.phase == .acquisition && $0.result == result && $0.diagnosticCode == code
        }
      }
      while harness.acquisitionFailureCount < activityCount { await Task.yield() }

      XCTAssertEqual(harness.acquisitionFailureCount, activityCount)
      if result == .cancelled { XCTAssertNotEqual(model.presentationState, .failure) }
    }
  }

  func testSharedStatusDiagnosticsPreserveSafeDocumentAcrossFailureAndHide()
    async throws
  {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: "/private/secret/repo",
      sharedRefresh: true
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.setSharedVisibility(true)
    let initialDemand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let initialReceipt) = initialDemand.source else {
      return XCTFail("Expected Changes receipt.")
    }
    model.acceptSharedRefresh(
      GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: "/private/secret/repo",
          requestID: GitRequestID("shared-status-1"),
          refreshGeneration: 1
        ),
        snapshot: harness.statusSnapshot(repoRoot: "/private/secret/repo"),
        model: nil,
        error: nil
      ),
      receipt: initialReceipt,
      slices: [.workingTree],
      trigger: .context
    )
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true))
    await harness.waitUntil { model.presentationState == .ready }
    let safeDocument = try XCTUnwrap(model.lastSafeDocument)

    model.prepareSharedAcquisition()
    let failedDemand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let failedReceipt) = failedDemand.source else {
      return XCTFail("Expected Changes receipt.")
    }
    model.acceptSharedRefresh(
      GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: "/private/secret/repo",
          requestID: GitRequestID("shared-status-2"),
          refreshGeneration: 2
        ),
        snapshot: harness.statusSnapshot(repoRoot: "/private/secret/repo"),
        model: nil,
        error: GitContractError(
          code: .commandFailed,
          repoRoot: "/private/secret/repo",
          operationFamily: .status,
          diagnosticCode: "git_status_failed",
          retrySuitability: .retryable,
          message: "raw /private/secret stderr"
        )
      ),
      receipt: failedReceipt,
      slices: [.workingTree],
      trigger: .watcher
    )
    await harness.waitUntil {
      harness.diagnostics.contains {
        $0.phase == .sharedStatus && $0.result == .failed
      }
    }
    XCTAssertEqual(model.lastSafeDocument?.files, safeDocument.files)
    XCTAssertEqual(model.lastSafeDocument?.summary, safeDocument.summary)
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_status_failed")
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    let actionID = try XCTUnwrap(safeDocument.fileRail?.rows.first?.stageActionID)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID, actionID)
    XCTAssertEqual(model.fileAction(actionID)?.isEligible, true)
    XCTAssertNotNil(model.nativeSupport(identity: harness.identity(generation: 1)) { _, _, _ in nil })
    XCTAssertEqual(harness.acquisitionFailureCount, 0)

    let acceptedRequest = model.currentDiffRequest?.requestID
    let diagnosticsBeforeHide = harness.diagnostics.count
    model.prepareSharedAcquisition()
    model.setSharedVisibility(false)
    XCTAssertEqual(model.currentDiffRequest?.requestID, acceptedRequest)
    XCTAssertEqual(harness.diagnostics.count, diagnosticsBeforeHide,
      "Hiding accepted content must not report cancellation of an acquisition that never started")
    XCTAssertEqual(model.lastSafeDocument?.files, safeDocument.files)
    XCTAssertEqual(model.lastSafeDocument?.summary, safeDocument.summary)
    XCTAssertTrue(
      harness.diagnostics.contains {
        $0.phase == .sharedStatus
          && $0.result == .succeeded
          && $0.diagnosticCode == "git_changes_shared_refresh_accepted"
      }
    )
    XCTAssertFalse(String(describing: harness.diagnostics).contains("/private/secret"))
    XCTAssertFalse(String(describing: harness.diagnostics).contains("stderr"))
  }

  func testSharedStatusStaleCancelledAndMissingOutcomesAreTraceOnly() async throws {
    for errorCode in [GitErrorCode?.none, .staleResult, .cancelled] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(
        repoRoot: "/captured/repo",
        sharedRefresh: true
      )
      defer {
        model.cancel()
        harness.cancelAll()
      }

      model.setSharedVisibility(true)
      let initialDemand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let initialReceipt) = initialDemand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      model.acceptSharedRefresh(
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: "/captured/repo",
            requestID: GitRequestID("initial-status"),
            refreshGeneration: 1
          ),
          snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
          model: nil,
          error: nil
        ),
        receipt: initialReceipt,
        slices: [.workingTree],
        trigger: .context
      )
      await harness.waitForAcquisitionCount(1)
      harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
      await harness.waitUntil { model.presentationState == .ready }

      model.prepareSharedAcquisition()
      let demand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let receipt) = demand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      let preservedPresentation = model.presentationState
      let preservedDocument = model.lastSafeDocument
      let preservedFailure = model.inlineFailure
      let preservedPendingOperations = model.pendingFileOperations
      let outcome = errorCode.map { code in
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: "/captured/repo",
            requestID: GitRequestID("ignored-status"),
            refreshGeneration: 2
          ),
          snapshot: nil,
          model: nil,
          error: GitContractError(
            code: code,
            repoRoot: "/captured/repo",
            operationFamily: .status,
            diagnosticCode: code == .staleResult
              ? "git_refresh_stale" : "git_refresh_cancelled",
            retrySuitability: .retryAfterUserAction,
            message: "Ignored shared refresh."
          )
        )
      }

      model.acceptSharedRefresh(
        outcome,
        receipt: receipt,
        slices: [.workingTree],
        trigger: .manual
      )
      await harness.waitUntil {
        harness.diagnostics.contains {
          $0.phase == .sharedStatus && $0.result == .cancelled
        }
      }

      XCTAssertEqual(model.presentationState, preservedPresentation)
      XCTAssertEqual(model.lastSafeDocument, preservedDocument)
      XCTAssertEqual(model.inlineFailure, preservedFailure)
      XCTAssertEqual(model.pendingFileOperations, preservedPendingOperations)
      XCTAssertEqual(harness.acquisitionFailureCount, 0)
      XCTAssertTrue(
        harness.diagnostics.contains {
          $0.phase == .sharedStatus && $0.result == .cancelled
        })
    }
  }

  func testManualSharedStatusFailureRecordsExistingActionableActivityOnly() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      sharedRefresh: true
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.setSharedVisibility(true)
    for (trigger, expectedActivityCount) in [
      (GitRepositoryRefreshTrigger.manual, 1),
      (.watcher, 1),
    ] {
      model.prepareSharedAcquisition()
      let demand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let receipt) = demand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      model.acceptSharedRefresh(
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: "/captured/repo",
            requestID: GitRequestID("failed-\(trigger.rawValue)"),
            refreshGeneration: model.generation
          ),
          snapshot: nil,
          model: nil,
          error: GitContractError(
            code: .commandFailed,
            repoRoot: "/captured/repo",
            operationFamily: .status,
            diagnosticCode: "git_status_failed",
            retrySuitability: .retryable,
            message: "Status failed."
          )
        ),
        receipt: receipt,
        slices: [.workingTree],
        trigger: trigger
      )
      await harness.waitUntil {
        harness.acquisitionFailureCount == expectedActivityCount
      }
      XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_status_failed")
      XCTAssertEqual(model.presentationState, .failure)
      XCTAssertFalse(model.canRefresh)
    }

    model.prepareSharedAcquisition()
    let cancelledDemand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let cancelledReceipt) = cancelledDemand.source else {
      return XCTFail("Expected Changes receipt.")
    }
    model.acceptSharedRefresh(
      nil,
      receipt: cancelledReceipt,
      slices: [.workingTree],
      trigger: .manual
    )
    XCTAssertEqual(harness.acquisitionFailureCount, 1)
  }
}
