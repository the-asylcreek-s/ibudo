import Foundation
import IbudoCore

public struct GitComparisonRef: Sendable, Equatable {
  /// Short name shown to the user, e.g. `origin/main` or `main`.
  public let displayName: String
  /// Fully qualified ref, e.g. `refs/remotes/origin/main`.
  public let fullRefName: String

  public init(displayName: String, fullRefName: String) {
    self.displayName = displayName
    self.fullRefName = fullRefName
  }
}

public enum GitMergeBaseResult: Sendable, Equatable {
  case commit(GitObjectID)
  case noCommonHistory
}

public enum GitBranchComparisonError: Error, Sendable, Equatable {
  case commandFailed(exitCode: Int32, message: String)
  case timedOut
  case invalidOutput
}

public struct GitBranchComparisonService: Sendable {
  private let runner: any GitCommandRunning
  private let timeout: TimeInterval

  public init(runner: any GitCommandRunning = GitProcessCommandRunner(), timeout: TimeInterval = 5)
  {
    self.runner = runner
    self.timeout = timeout
  }

  /// The "Automatic" against ref: the primary remote's HEAD, then the known default branch,
  /// then `main`/`master` on the remote and locally. Nil when none of them exist.
  public func automaticAgainstRef(
    repositoryID: GitRepositoryID, knownDefaultBranch: String? = nil
  ) async throws -> GitComparisonRef? {
    let remote = try await primaryRemote(repositoryID)
    if let remote, let head = try await remoteHead(remote, repositoryID: repositoryID),
      try await exists(head, repositoryID: repositoryID)
    {
      return Self.ref(head)
    }
    var candidates: [String] = []
    if let name = knownDefaultBranch, !name.isEmpty {
      if let remote { candidates.append("refs/remotes/\(remote)/\(name)") }
      candidates.append("refs/heads/\(name)")
    }
    if let remote {
      candidates += ["refs/remotes/\(remote)/main", "refs/remotes/\(remote)/master"]
    }
    candidates += ["refs/heads/main", "refs/heads/master"]
    var probed: Set<String> = []
    for candidate in candidates where probed.insert(candidate).inserted {
      if try await exists(candidate, repositoryID: repositoryID) { return Self.ref(candidate) }
    }
    return nil
  }

  public func mergeBase(
    repositoryID: GitRepositoryID, _ first: String, _ second: String
  ) async throws -> GitMergeBaseResult {
    let result = try await run(["merge-base", "--", first, second], repositoryID: repositoryID)
    // merge-base exits 1 with no output when the commits share no history.
    if Self.completed(result), result.exitCode == 1, result.stdout.isEmpty {
      return .noCommonHistory
    }
    try Self.requireSuccess(result)
    guard let objectID = try? GitObjectID(Self.trimmed(result.stdout)) else {
      throw GitBranchComparisonError.invalidOutput
    }
    return .commit(objectID)
  }

  private func primaryRemote(_ repositoryID: GitRepositoryID) async throws -> String? {
    let result = try await run(["remote"], repositoryID: repositoryID)
    try Self.requireSuccess(result)
    let remotes = Self.trimmed(result.stdout).split(separator: "\n").map(String.init)
    return remotes.contains("origin") ? "origin" : remotes.first
  }

  private func remoteHead(_ remote: String, repositoryID: GitRepositoryID) async throws -> String? {
    let result = try await run(
      ["symbolic-ref", "--quiet", "refs/remotes/\(remote)/HEAD"], repositoryID: repositoryID)
    if Self.completed(result), result.exitCode == 1 { return nil }
    try Self.requireSuccess(result)
    let target = Self.trimmed(result.stdout)
    guard target.hasPrefix("refs/") else { throw GitBranchComparisonError.invalidOutput }
    return target
  }

  private func exists(_ fullRefName: String, repositoryID: GitRepositoryID) async throws -> Bool {
    let result = try await run(
      ["show-ref", "--verify", "--quiet", fullRefName], repositoryID: repositoryID)
    if Self.completed(result), result.exitCode == 1 { return false }
    try Self.requireSuccess(result)
    return true
  }

  private func run(_ arguments: [String], repositoryID: GitRepositoryID) async throws
    -> GitCommandResult
  {
    try Task.checkCancellation()
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID, arguments: arguments,
        timeout: timeout, requestID: GitRequestID("git-branch-comparison"),
        stdoutLimit: 65_536, stderrLimit: 4_096))
    if Task.isCancelled || result.cancelled { throw CancellationError() }
    if result.timedOut { throw GitBranchComparisonError.timedOut }
    return result
  }

  private static func ref(_ fullRefName: String) -> GitComparisonRef {
    let displayName =
      ["refs/remotes/", "refs/heads/", "refs/"].first(where: fullRefName.hasPrefix)
      .map { String(fullRefName.dropFirst($0.count)) } ?? fullRefName
    return GitComparisonRef(displayName: displayName, fullRefName: fullRefName)
  }

  private static func completed(_ result: GitCommandResult) -> Bool {
    result.didStart && !result.timedOut && !result.cancelled && !result.outcomeUncertain
      && !result.stdoutTruncated
  }

  private static func requireSuccess(_ result: GitCommandResult) throws {
    guard result.didStart, result.succeeded, !result.stdoutTruncated else {
      throw GitBranchComparisonError.commandFailed(
        exitCode: result.exitCode, message: result.stderrPreview)
    }
  }

  private static func trimmed(_ data: Data) -> String {
    (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
