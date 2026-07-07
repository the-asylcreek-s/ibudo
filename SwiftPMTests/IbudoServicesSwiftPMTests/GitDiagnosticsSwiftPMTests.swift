import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Testing

@Suite("GitDiagnosticsSwiftPMTests")
struct GitDiagnosticsSwiftPMTests {
  @Test
  func commandFailureRecordsGitTraceWithBoundedRedactedSummary() throws {
    let sink = InMemoryTraceLineSink()
    let diagnostics = GitDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let error = GitErrorClassifier.commandFailed(
      repoRoot: "/repo",
      operationFamily: .status,
      message: "fatal: Authorization: Bearer message-secret api_token=message-token \(String(repeating: "x", count: 400))",
      redactedCommandSummary: "git -C /repo status Authorization: Bearer command-secret api_token=command-token \(String(repeating: "y", count: 800))"
    )

    diagnostics.recordCommandFailure(error)

    let attributes = try Self.attributes(from: sink)
    let message = try #require(attributes["failure.message"] as? String)
    let commandSummary = try #require(attributes["git.command_summary"] as? String)

    #expect(attributes["operation.category"] as? String == "git")
    #expect(attributes["operation.scope_id"] as? String == "repo")
    #expect(attributes["diagnostic.code"] as? String == "git_command_failed")
    #expect(attributes["git.error_code"] as? String == "command_failed")
    #expect(attributes["git.operation_family"] as? String == "status")
    #expect(attributes["git.retry_suitability"] as? String == "retryable")
    #expect(message.count <= GitContractError.maxMessageLength)
    #expect(commandSummary.count <= GitCommandResult.maxPreviewLength)
    #expect(commandSummary.contains("status"))
    #expect(commandSummary.contains("repo=repo"))
    #expect(commandSummary.contains("/repo") == false)
    #expect(message.contains("message-secret") == false)
    #expect(message.contains("message-token") == false)
    #expect(commandSummary.contains("command-secret") == false)
    #expect(commandSummary.contains("command-token") == false)
  }

  @Test
  func commandRunnerSummaryKeepsFamilyAndRepoScopeWithoutRawPathOrPatchText() async {
    let fullPath = "/Users/example/projects/sensitive-token-value/private-repo"
    let patchLikeArgument = String(repeating: "+secret patch line\n", count: 80)
    let result = await GitProcessCommandRunner(processExecutor: RecordingProcessExecutor()).run(
      GitCommandRequest(
        repoRoot: fullPath,
        arguments: ["status", "--", patchLikeArgument],
        environmentOverrides: ["API_TOKEN": "sensitive-token-value"],
        timeout: 1,
        requestID: GitRequestID("summary")
      )
    )

    #expect(result.commandSummary == "git status repo=private-repo")
    #expect(result.commandSummary.contains(fullPath) == false)
    #expect(result.commandSummary.contains("sensitive-token-value") == false)
    #expect(result.commandSummary.contains("+secret patch line") == false)
  }

  @Test
  func preformattedCommandSummaryKeepsOnlyFamilyAndRepoScope() {
    let fullPath = "/Users/example/projects/sensitive-token-value/private-repo"
    let maliciousSummary = "git status repo=\(fullPath) -- diff --git a/file b/file\n+secret patch line"

    let commandSummary = GitDiagnosticText.commandSummary(maliciousSummary)

    #expect(commandSummary == "git status repo=private-repo")
    #expect(commandSummary?.contains(fullPath) == false)
    #expect(commandSummary?.contains("sensitive-token-value") == false)
    #expect(commandSummary?.contains("+secret patch line") == false)
    #expect(commandSummary?.contains("diff --git") == false)
  }

  @Test
  func classifierRedactsAndBoundsDomainErrorDetailsBeforeTraceStorage() throws {
    let sensitiveMessage =
      "fatal: Authorization: Basic classifier-secret password=classifier-password \(String(repeating: "m", count: 900))"
    let error = GitErrorClassifier.commandFailed(
      repoRoot: "/Users/example/projects/scope-token/private-repo",
      operationFamily: .status,
      message: sensitiveMessage,
      redactedCommandSummary: "git -C /Users/example/projects/scope-token/private-repo status -- Authorization: Bearer command-secret token=command-token \(String(repeating: "c", count: 900))"
    )

    #expect(error.message.count <= GitContractError.maxMessageLength)
    #expect(error.redactedCommandSummary?.count ?? 0 <= GitCommandResult.maxPreviewLength)
    #expect(error.message.contains("classifier-secret") == false)
    #expect(error.message.contains("classifier-password") == false)
    #expect(error.redactedCommandSummary == "git status repo=private-repo")

    let sink = InMemoryTraceLineSink()
    GitDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
      .recordCommandFailure(error)
    let attributes = try Self.attributes(from: sink)

    #expect(attributes["operation.scope_id"] as? String == "private-repo")
    #expect((attributes["failure.message"] as? String)?.contains("classifier-secret") == false)
    #expect(attributes["git.command_summary"] as? String == "git status repo=private-repo")
  }

  @Test
  func commandResultPreviewsRedactSensitiveOversizedOutput() {
    let sensitiveOutput =
      "Authorization: Bearer output-secret token=output-token \(String(repeating: "z", count: 900))"
    let result = GitCommandResult.failed(
      exitCode: 128,
      stdout: Data(sensitiveOutput.utf8),
      stderr: Data(sensitiveOutput.utf8)
    )

    #expect(result.stdoutPreview.count <= GitCommandResult.maxPreviewLength)
    #expect(result.stderrPreview.count <= GitCommandResult.maxPreviewLength)
    #expect(result.stdoutPreview.contains("output-secret") == false)
    #expect(result.stdoutPreview.contains("output-token") == false)
    #expect(result.stderrPreview.contains("output-secret") == false)
    #expect(result.stderrPreview.contains("output-token") == false)
  }

  @Test
  func staleRefreshDiscardEmitsAsyncServiceTraceEvent() async throws {
    let sink = InMemoryTraceLineSink()
    let store = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      requestIDGenerator: TestRequestIDs(["old", "new"]).next
    )
    let oldRequest = await store.beginRefresh(repoRoot: "/repo")
    let newRequest = await store.beginRefresh(repoRoot: "/repo")
    _ = await store.completeRefresh(request: newRequest, result: .success(Self.snapshot(root: "/repo", branch: "main")))

    let outcome = await store.completeRefresh(
      request: oldRequest,
      result: .success(Self.snapshot(root: "/repo", branch: "old"))
    )

    #expect(outcome.error?.code == .staleResult)
    let traceLine = try Self.traceObjects(in: sink).first
    let attributes = try #require(traceLine?["attributes"] as? [String: Any])
    #expect(attributes["task.id"] as? String == oldRequest.requestID.rawValue)
    #expect(try Self.traceEventNames(in: sink).contains("async_service.stale_result_discarded"))
  }

  private static func snapshot(root: String, branch: String) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: root),
      displayName: "repo",
      branch: GitBranchSnapshot(currentName: branch),
      availability: GitRepositoryAvailability(state: .available)
    )
  }

  private static func attributes(from sink: InMemoryTraceLineSink) throws -> [String: Any] {
    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    return try #require(object["attributes"] as? [String: Any])
  }

  private static func traceEventNames(in sink: InMemoryTraceLineSink) throws -> [String] {
    try traceObjects(in: sink).flatMap { object in
      let events = (object["events"] as? [[String: Any]]) ?? []
      return events.compactMap { $0["name"] as? String }
    }
  }

  private static func traceObjects(in sink: InMemoryTraceLineSink) throws -> [[String: Any]] {
    try sink.lines.map { line in
      try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
  }
}

private struct RecordingProcessExecutor: GitProcessExecuting {
  func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    GitProcessExecutionResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 128,
      timedOut: false
    )
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}

private final class TestRequestIDs: @unchecked Sendable {
  private var ids: [GitRequestID]

  init(_ ids: [String]) {
    self.ids = ids.map(GitRequestID.init)
  }

  func next() -> GitRequestID {
    ids.removeFirst()
  }
}
