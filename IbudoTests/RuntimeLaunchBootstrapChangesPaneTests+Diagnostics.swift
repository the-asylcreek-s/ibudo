import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testDiffClassificationEmitsAllowlistedParsingFallbackDiagnostic() async throws {
    for (classification, code) in [
      (GitChangesDiffSnapshotClassification.complete, "git_changes_diff_complete"),
      (.bounded([.sourceBytes, .maximumLineBytes]), "git_changes_diff_bounded"),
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
        with: harness.snapshot(
          generation: 1, paths: ["private/source.swift"], classification: classification))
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
      XCTAssertEqual(diagnostic.diagnosticCode, code)
      XCTAssertFalse(String(describing: diagnostic).contains("/private/secret/repo"))
      XCTAssertFalse(String(describing: diagnostic).contains("private/source.swift"))
      XCTAssertFalse(String(describing: diagnostic).contains("sourceBytes"))
      let parsingIndex = try XCTUnwrap(
        harness.diagnostics.firstIndex { $0.phase == .parsingFallback })
      let refreshIndex = try XCTUnwrap(
        harness.diagnostics.firstIndex { $0.phase == .refresh && $0.result == .succeeded })
      XCTAssertLessThan(parsingIndex, refreshIndex)
    }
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
        with: harness.aggregateSnapshot(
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
}
