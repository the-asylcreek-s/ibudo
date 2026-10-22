import Foundation
import IbudoCore

public enum GitHubCreateBranchComparisonResult: Equatable, Sendable {
  case valid(ahead: Int, behind: Int)
  case noCommitsAhead
  case staleSelection
  case failed
}

public struct GitHubCreateSuggestedDescription: Equatable, Sendable {
  public let title: String
  public let body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }
}

public struct GitHubCreateBranchComparisonService: Sendable {
  private let runner: any GitCommandRunning
  private let timeout: TimeInterval

  public init(
    runner: any GitCommandRunning = GitHubRoutingGitRunner(),
    timeout: TimeInterval = 5
  ) {
    self.runner = runner
    self.timeout = timeout
  }

  public func compare(
    repositoryID: GitRepositoryID,
    base: GitHubCreateBranchChoice,
    head: GitHubCreateBranchChoice
  ) async -> GitHubCreateBranchComparisonResult {
    guard base.fullRefName != head.fullRefName else { return .noCommitsAhead }
    switch await verify(base, repositoryID: repositoryID) {
    case .valid: break
    case .stale: return .staleSelection
    case .failed: return .failed
    }
    switch await verify(head, repositoryID: repositoryID) {
    case .valid: break
    case .stale: return .staleSelection
    case .failed: return .failed
    }
    let result = await run(
      [
        "rev-list", "--left-right", "--count",
        "\(base.fullRefName)...\(head.fullRefName)",
      ],
      repositoryID: repositoryID,
      requestID: "github-create-branch-comparison")
    guard result.didStart, result.succeeded, !result.stdoutTruncated,
      !result.stderrTruncated,
      let output = String(data: result.stdout, encoding: .utf8)
    else { return .failed }
    let fields = output.split(whereSeparator: \Character.isWhitespace)
    guard fields.count == 2,
      let behind = Int(fields[0]), let ahead = Int(fields[1]),
      ahead >= 0, behind >= 0
    else { return .failed }
    return ahead == 0 ? .noCommitsAhead : .valid(ahead: ahead, behind: behind)
  }

  public func suggestedDescription(
    repositoryID: GitRepositoryID,
    base: GitHubCreateBranchChoice,
    head: GitHubCreateBranchChoice
  ) async -> GitHubCreateSuggestedDescription? {
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID,
        arguments: [
          "log", "-z", "--max-count=2", "--format=%s%x00%b",
          "\(base.objectID.rawValue)..\(head.objectID.rawValue)",
        ],
        timeout: timeout, requestID: GitRequestID("github-create-suggested-description"),
        stdoutLimit: 65_536, stderrLimit: 4_096))
    guard result.didStart, result.succeeded,
      !result.stdoutTruncated, !result.stderrTruncated,
      result.stdout.last == 0
    else { return nil }
    let fields = result.stdout.dropLast().split(separator: 0, omittingEmptySubsequences: false)
    guard fields.count == 2,
      let title = String(data: Data(fields[0]), encoding: .utf8),
      let body = String(data: Data(fields[1]), encoding: .utf8),
      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return GitHubCreateSuggestedDescription(title: title, body: body)
  }

  private func verify(
    _ choice: GitHubCreateBranchChoice,
    repositoryID: GitRepositoryID
  ) async -> Verification {
    let result = await run(
      ["rev-parse", "--verify", "\(choice.fullRefName)^{commit}"],
      repositoryID: repositoryID,
      requestID: "github-create-branch-identity")
    guard result.didStart, !result.timedOut, !result.cancelled,
      !result.stdoutTruncated, !result.stderrTruncated
    else { return .failed }
    guard result.exitCode == 0 else { return .stale }
    guard
      let value = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(
        in: .whitespacesAndNewlines),
      let objectID = try? GitObjectID(value)
    else { return .failed }
    return objectID == choice.objectID ? .valid : .stale
  }

  private func run(
    _ arguments: [String], repositoryID: GitRepositoryID, requestID: String
  ) async -> GitCommandResult {
    await runner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID, arguments: arguments, timeout: timeout,
        requestID: GitRequestID(requestID), stdoutLimit: 4_096,
        stderrLimit: 4_096))
  }

  private enum Verification {
    case valid
    case stale
    case failed
  }
}
