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

    let record = try #require(sink.records().first)
    let attributes = try #require(record["attributes"] as? [String: Any])
    #expect(attributes["repository.identity"] is String)
    #expect(attributes["refresh.trigger"] as? String == "mutation")
    #expect(attributes["refresh.slices"] as? String == "working_tree")
    #expect(attributes["refresh.invalidates_active_diffs"] as? Bool == true)
    #expect(attributes["refresh.generation"] as? Double == 7)
    #expect(attributes["request.id"] as? String == "request-1")
    #expect(attributes["operation.id"] as? String == "operation-1")
    #expect(attributes["consumer.count"] as? Double == 1)
    #expect(attributes["coalesced.count"] as? Double == 2)
    #expect(attributes["cache.state"] as? String == "miss")
    #expect(attributes["duration.ms"] as? Double == 42)
    #expect(attributes["workspace.id"] as? String == "workspace-1")
    #expect(attributes["workspace_tab.id"] as? String == "tab-1")
    #expect(attributes["source_pane.id"] as? String == "terminal-1")
    #expect(attributes["context.generation"] as? Double == 11)
    #expect(attributes["terminal_provider.generation"] as? Double == 12)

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

  private func status(
    named name: String,
    in records: [[String: Any]]
  ) -> String? {
    records.first { $0["name"] as? String == name }?["status"] as? String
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

  func records() throws -> [[String: Any]] {
    try lines.map {
      try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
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
