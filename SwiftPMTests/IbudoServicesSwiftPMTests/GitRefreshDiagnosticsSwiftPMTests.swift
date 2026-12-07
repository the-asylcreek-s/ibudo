import Foundation
import IbudoCore
import IbudoDiagnostics
@testable import IbudoServices
import Testing

@Suite("GitRefreshDiagnosticsSwiftPMTests")
struct GitRefreshDiagnosticsSwiftPMTests {
  @Test
  func metadataIsBoundedAllowlistedAndOmitsSensitiveValues() async throws {
    let sink = GitRefreshDiagnosticsTraceSink()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let repositoryID = GitRepositoryID(root: "/Users/private/secret-project")
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "terminal-1",
      resolvedContextGeneration: 11,
      terminalProviderGeneration: 12,
      repositoryID: repositoryID,
      repoRoot: repositoryID.root
    )
    let effect = GitRepositoryRefreshEffect(
      repositorySlices: [.workingTree],
      invalidatesActiveDiffs: true,
      operationIDs: [GitOperationID("operation-1")],
      triggers: [.mutation],
      requestCount: 1
    )

    await diagnostics.recordRefresh(
      GitRefreshDiagnostic(
        phase: .completed,
        repositoryID: repositoryID,
        effect: effect,
        consumerReceipts: [.sidebar(receipt)],
        refreshGeneration: 7,
        requestID: GitRequestID("request-1"),
        coalescedCount: 2,
        cacheHit: false,
        startedAt: Date(timeIntervalSince1970: 1),
        endedAt: Date(timeIntervalSince1970: 1.042)
      )
    )

    let encoded = sink.lines.joined(separator: "\n")
    for prohibited in [
      "/Users/private/secret-project",
      "secret-project",
      "Authorization",
      "stderr",
      "patch",
      "credential",
    ] {
      #expect(encoded.contains(prohibited) == false)
    }
  }

  @Test
  func staleTerminalsDoNotEmitActivityOrClearFailureDeduplication() async {
    let activities = GitRefreshDiagnosticsActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      recordActivity: { await activities.append($0) }
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let effect = GitRepositoryRefreshEffect(
      repositorySlices: [.workingTree],
      triggers: [.watcher],
      eventCount: 1
    )
    let existingFailure = GitRefreshFailureActivity(
      kind: .automaticRefresh,
      repositoryID: repositoryID,
      diagnosticCode: "git_refresh_repeat",
      consumerReceipts: []
    )
    await diagnostics.recordAutomaticFailure(existingFailure)

    await diagnostics.recordRefreshLifecycle(
      GitRefreshDiagnostic(
        phase: .staleDiscarded,
        repositoryID: repositoryID,
        effect: effect,
        consumerReceipts: [],
        diagnosticCode: "git_refresh_obsolete_failure"
      )
    )
    await diagnostics.recordRefreshLifecycle(
      GitRefreshDiagnostic(
        phase: .staleDiscarded,
        repositoryID: repositoryID,
        effect: effect,
        consumerReceipts: []
      )
    )
    await diagnostics.recordAutomaticFailure(existingFailure)

    #expect(await activities.count == 1)
  }

  @Test
  func automaticFailureActivityDeduplicatesUntilSuccessOrWatchRestart() async {
    let activities = GitRefreshDiagnosticsActivityRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let diagnostics = GitRefreshDiagnostics(
      recordActivity: { activity in await activities.append(activity) }
    )
    let failure = GitRefreshFailureActivity(
      kind: .automaticRefresh,
      repositoryID: repositoryID,
      diagnosticCode: "git_refresh_failed",
      consumerReceipts: []
    )

    await diagnostics.recordAutomaticFailure(failure)
    await diagnostics.recordAutomaticFailure(failure)
    #expect(await activities.count == 1)

    await diagnostics.recordRefreshSuccess(repositoryID: repositoryID)
    await diagnostics.recordAutomaticFailure(failure)
    #expect(await activities.count == 2)

    await diagnostics.recordWatchRestart(repositoryID: repositoryID)
    await diagnostics.recordAutomaticFailure(failure)
    #expect(await activities.count == 3)
  }

  @Test
  func automaticFailureActivitySanitizesDiagnosticCodeBeforeEmission() async throws {
    let activities = GitRefreshDiagnosticsActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      recordActivity: { activity in await activities.append(activity) }
    )
    let prohibited = String(repeating: "x", count: 200) + "/private/secret"

    await diagnostics.recordAutomaticFailure(
      GitRefreshFailureActivity(
        kind: .automaticRefresh,
        repositoryID: GitRepositoryID(root: "/tmp/project"),
        diagnosticCode: prohibited,
        consumerReceipts: []
      )
    )

    let recorded = try #require(await activities.first)
    #expect(recorded.diagnosticCode == "git_refresh_failed")
    #expect(recorded.diagnosticCode.contains("private") == false)
    #expect(recorded.diagnosticCode.count <= 80)
  }
}

private final class GitRefreshDiagnosticsTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  func enqueue(_ line: String) {
    lock.withLock { storedLines.append(line) }
  }

  var lines: [String] {
    lock.withLock { storedLines }
  }
}

private actor GitRefreshDiagnosticsActivityRecorder {
  private var activities: [GitRefreshFailureActivity] = []

  func append(_ activity: GitRefreshFailureActivity) {
    activities.append(activity)
  }

  var count: Int {
    activities.count
  }

  var first: GitRefreshFailureActivity? {
    activities.first
  }
}
