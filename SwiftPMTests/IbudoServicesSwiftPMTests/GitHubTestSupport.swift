import Foundation
import IbudoCore
import IbudoServices

actor RecordingGitHubRunner: GitHubCommandRunning {
  private(set) var requests: [GitHubCommandRequest] = []
  private var results: [GitHubCommandResult]

  init(_ results: [GitHubCommandResult]) {
    self.results = results
  }

  func run(_ request: GitHubCommandRequest) async -> GitHubCommandResult {
    requests.append(request)
    return results.isEmpty ? .failure(exitCode: 1) : results.removeFirst()
  }
}

actor RecordingGitHubProcessExecutor: GitProcessExecuting {
  private(set) var invocations: [GitProcessInvocation] = []
  private let result: GitProcessExecutionResult

  init(_ result: GitProcessExecutionResult) {
    self.result = result
  }

  func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    invocations.append(invocation)
    return result
  }
}

actor GitHubDetailSequence {
  private var values: [GitHubPullRequestDetail]

  init(_ values: [GitHubPullRequestDetail]) { self.values = values }

  func next(_: GitHubPullRequestID) throws -> GitHubPullRequestDetail {
    guard !values.isEmpty else { throw GitHubServiceError.malformedOutput }
    return values.removeFirst()
  }
}

actor GitHubDetailOutcomeSequence {
  enum Outcome: Sendable {
    case detail(GitHubPullRequestDetail)
    case unavailable
  }

  private var outcomes: [Outcome]
  private(set) var readCount = 0

  init(_ outcomes: [Outcome]) { self.outcomes = outcomes }

  func next(_: GitHubPullRequestID) throws -> GitHubPullRequestDetail {
    readCount += 1
    guard !outcomes.isEmpty else { throw GitHubServiceError.malformedOutput }
    switch outcomes.removeFirst() {
    case .detail(let detail): return detail
    case .unavailable: throw GitHubServiceError.malformedOutput
    }
  }
}

actor GitHubTestCounter {
  private(set) var value = 0
  func increment() { value += 1 }
}

actor GitHubAsyncGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var entered = false

  func wait() async {
    entered = true
    await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilEntered() async {
    while !entered { await Task.yield() }
  }

  func open() {
    continuation?.resume()
    continuation = nil
  }
}

actor GitHubCheckoutContextBox {
  private var context: GitHubCheckoutLiveContext

  init(_ context: GitHubCheckoutLiveContext) { self.context = context }

  func read() -> GitHubCheckoutLiveContext { context }
  func set(_ context: GitHubCheckoutLiveContext) { self.context = context }
}

actor GitHubReadRecorder {
  private(set) var detailReads = 0
  private(set) var authorityReads = 0

  func recordDetail() { detailReads += 1 }
  func recordAuthority() { authorityReads += 1 }
}

actor GitHubCleanupRecorder {
  private(set) var records: [GitHubDurableUnresolvedMutation] = []

  func run(_ record: GitHubDurableUnresolvedMutation) -> GitHubMergeCleanupReport {
    records.append(record)
    return GitHubMergeCleanupReport(progress: record.cleanup!, steps: [])
  }
}

actor GitHubUnresolvedRecorder {
  private(set) var records: [GitHubDurableUnresolvedMutation] = []
  func save(_ record: GitHubDurableUnresolvedMutation) { records.append(record) }
}

actor LocalCheckoutGitHubRunner: GitHubCommandRunning {
  private let repository: BranchMutationRepository
  private let branch: String
  private(set) var requests: [GitHubCommandRequest] = []

  init(repository: BranchMutationRepository, branch: String) {
    self.repository = repository
    self.branch = branch
  }

  func run(_ request: GitHubCommandRequest) async -> GitHubCommandResult {
    requests.append(request)
    let result = repository.gitResult(["switch", branch])
    return GitHubCommandResult(
      stdout: Data(result.stdout.utf8), stderr: Data(result.stderr.utf8),
      exitCode: result.status)
  }
}

actor GitHubCleanupBindingRecorder {
  private(set) var bindings: [GitHubMergeCleanupStepBinding] = []
  var allowed = true
  func validate(_ binding: GitHubMergeCleanupStepBinding) -> Bool {
    bindings.append(binding)
    return allowed
  }
  func refuse() { allowed = false }
}

actor RecordingCleanupLocalAdapter: GitHubMergeCleanupLocalAdapting {
  private(set) var calls: [GitHubCleanupStep] = []
  private var results: [Bool]
  init(results: [Bool]) { self.results = results }
  func switchBranch(
    repositoryID _: GitRepositoryID, target _: GitHubLocalRefIdentity,
    remote _: GitHubMergeSwitchRemote?,
    operationID _: String
  ) -> GitHubMergeCleanupStepResult {
    calls.append(.switchBranch)
    return result(for: .switchBranch)
  }
  func deleteBranch(
    repositoryID _: GitRepositoryID, target _: GitHubLocalRefIdentity,
    operationID _: String
  ) -> GitHubMergeCleanupStepResult {
    calls.append(.deleteLocalHead)
    return result(for: .deleteLocalHead)
  }

  private func result(for step: GitHubCleanupStep) -> GitHubMergeCleanupStepResult {
    let succeeded = results.isEmpty ? false : results.removeFirst()
    return GitHubMergeCleanupStepResult(
      step: step, status: succeeded ? .completed : .failed,
      message: succeeded ? nil : "Test cleanup failure.",
      diagnosticCode: succeeded ? nil : "test_cleanup_failed")
  }
}

extension GitHubCommandResult {
  static func success(_ json: String = "") -> Self {
    .init(stdout: Data(json.utf8), stderr: Data(), exitCode: 0)
  }

  static func failure(
    exitCode: Int32, stdout: String = "", stderr: String = "", didStart: Bool = true,
    startFailure: GitHubCommandStartFailure? = nil,
    timedOut: Bool = false, cancelled: Bool = false, truncated: Bool = false
  ) -> Self {
    .init(
      stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), exitCode: exitCode,
      stdoutTruncated: truncated, timedOut: timedOut, cancelled: cancelled,
      didStart: didStart, startFailure: startFailure)
  }
}
