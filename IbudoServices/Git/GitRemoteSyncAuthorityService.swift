import Foundation
import IbudoCore

public protocol GitRemoteSyncAuthorityAcquiring: Sendable {
  func acquire(
    repoRoot: String,
    contextGeneration: Int,
    requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority
}

public final class GitRemoteSyncAuthorityService: GitRemoteSyncAuthorityAcquiring,
  @unchecked Sendable
{
  private let commandRunner: GitCommandRunning
  private let timeout: TimeInterval

  public init(
    commandRunner: GitCommandRunning = GitProcessCommandRunner(), timeout: TimeInterval = 5
  ) {
    self.commandRunner = commandRunner
    self.timeout = timeout
  }

  public func acquire(
    repoRoot: String,
    contextGeneration: Int,
    requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority {
    let repositoryID = try await readRepositoryID(repoRoot: repoRoot, requestID: requestID)
    let localFullRef = try await readHeadRef(
      repoRoot: repositoryID.root, requestID: requestID)

    let headOID = try await readOptionalHeadObjectID(
      repoRoot: repositoryID.root, requestID: requestID,
      attached: localFullRef != nil)
    let configuredRemoteNames = try await readConfiguredRemoteNames(
      repoRoot: repositoryID.root, requestID: requestID)

    let upstream: GitRemoteSyncUpstream?
    if let localFullRef, let headOID {
      upstream = try await readUpstream(
        repoRoot: repositoryID.root, localFullRef: localFullRef,
        expectedHeadOID: headOID, requestID: requestID)
    } else {
      upstream = nil
    }
    let finalFullRef = try await readHeadRef(
      repoRoot: repositoryID.root, requestID: requestID)
    let finalHeadOID = try await readOptionalHeadObjectID(
      repoRoot: repositoryID.root, requestID: requestID,
      attached: finalFullRef != nil)
    let validatedFinalFullRef = try await readHeadRef(
      repoRoot: repositoryID.root, requestID: requestID)
    let validatedRemoteNames = try await readConfiguredRemoteNames(
      repoRoot: repositoryID.root, requestID: requestID)
    let validatedUpstream: GitRemoteSyncUpstream?
    if let validatedFinalFullRef, let finalHeadOID {
      validatedUpstream = try await readUpstream(
        repoRoot: repositoryID.root, localFullRef: validatedFinalFullRef,
        expectedHeadOID: finalHeadOID, requestID: requestID)
    } else {
      validatedUpstream = nil
    }
    guard finalFullRef == localFullRef, validatedFinalFullRef == finalFullRef,
      finalHeadOID == headOID, validatedRemoteNames == configuredRemoteNames,
      validatedUpstream == upstream
    else {
      throw readError(repoRoot: repositoryID.root, message: "Current HEAD identity changed.")
    }
    return GitRemoteSyncAuthority(
      repositoryID: repositoryID,
      contextGeneration: contextGeneration,
      localFullRef: localFullRef,
      localObjectID: headOID,
      configuredRemoteNames: configuredRemoteNames,
      upstream: upstream,
      preCommandRemoteObservation: nil)
  }

  private func readConfiguredRemoteNames(
    repoRoot: String, requestID: GitRequestID
  ) async throws -> [GitRemoteName] {
    let result = await run(
      repoRoot: repoRoot, requestID: requestID, arguments: ["remote"])
    guard result.succeeded, !result.stdoutTruncated,
      let names = GitRemoteSyncParser.configuredRemoteNames(result.stdout)
    else {
      throw readError(repoRoot: repoRoot, message: "Configured remote identity is unavailable.")
    }
    return names
  }

  public func observePullContinuation(
    repoRoot: String,
    requestID: GitRequestID
  ) async throws -> GitPullContinuationObservation {
    let repositoryID = try await readRepositoryID(repoRoot: repoRoot, requestID: requestID)
    async let mergePath = gitPath("MERGE_HEAD", repoRoot: repositoryID.root, requestID: requestID)
    async let rebaseMergePath = gitPath(
      "rebase-merge", repoRoot: repositoryID.root, requestID: requestID)
    async let rebaseApplyPath = gitPath(
      "rebase-apply", repoRoot: repositoryID.root, requestID: requestID)
    let status = await run(
      repoRoot: repositoryID.root, requestID: requestID,
      arguments: ["status", "--porcelain=v2", "-z", "--untracked-files=no"])
    guard status.succeeded, !status.stdoutTruncated else {
      throw readError(
        repoRoot: repositoryID.root, message: "Pull continuation status is unavailable.")
    }
    let paths = try await (mergePath, rebaseMergePath, rebaseApplyPath)
    let conflicts = try parsePullStatus(status.stdout, repoRoot: repositoryID.root)
    return GitPullContinuationObservation(
      mergeInProgress: FileManager.default.fileExists(atPath: paths.0),
      rebaseInProgress: FileManager.default.fileExists(atPath: paths.1)
        || FileManager.default.fileExists(atPath: paths.2),
      hasConflicts: conflicts)
  }

  private func readRepositoryID(repoRoot: String, requestID: GitRequestID) async throws
    -> GitRepositoryID
  {
    let result = await run(
      repoRoot: repoRoot, requestID: requestID, arguments: ["rev-parse", "--show-toplevel"])
    guard result.succeeded, !result.stdoutTruncated,
      let root = line(result.stdout), !root.isEmpty
    else { throw readError(repoRoot: repoRoot, message: "Repository identity is unavailable.") }
    let repositoryID = GitRepositoryID(root: root)
    guard repositoryID == GitRepositoryID(root: repoRoot) else {
      throw readError(repoRoot: repoRoot, message: "Repository identity changed.")
    }
    return repositoryID
  }

  private func readUpstream(
    repoRoot: String,
    localFullRef: GitFullRef,
    expectedHeadOID: GitObjectID,
    requestID: GitRequestID
  ) async throws -> GitRemoteSyncUpstream? {
    let format =
      "%(refname)%00%(objectname)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)%00"
    let result = await run(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["for-each-ref", "--format=\(format)", localFullRef.rawValue])
    guard result.succeeded, !result.stdoutTruncated,
      let parsed = GitRemoteSyncParser.upstream(result.stdout),
      parsed.localRef == localFullRef,
      parsed.localObjectID == expectedHeadOID
    else {
      throw readError(repoRoot: repoRoot, message: "Current upstream identity is unavailable.")
    }
    guard let remoteName = parsed.remoteName, let remoteRef = parsed.remoteRef,
      let trackingRef = parsed.trackingRef
    else { return nil }
    let trackingResult = await run(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["rev-parse", "--verify", "--quiet", trackingRef.rawValue])
    let trackingObjectID: GitObjectID?
    if trackingResult.succeeded, !trackingResult.stdoutTruncated {
      trackingObjectID = try parseObjectID(trackingResult.stdout, repoRoot: repoRoot)
    } else if trackingResult.exitCode == 1, !trackingResult.timedOut, !trackingResult.cancelled {
      trackingObjectID = nil
    } else {
      throw readError(repoRoot: repoRoot, message: "Upstream tracking identity is unavailable.")
    }
    return GitRemoteSyncUpstream(
      remoteName: remoteName,
      remoteFullRef: remoteRef,
      remoteTrackingFullRef: trackingRef,
      remoteTrackingObjectID: trackingObjectID)
  }

  private func gitPath(_ marker: String, repoRoot: String, requestID: GitRequestID) async throws
    -> String
  {
    let result = await run(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["rev-parse", "--git-path", marker])
    guard result.succeeded, !result.stdoutTruncated, let path = line(result.stdout), !path.isEmpty,
      path.utf8.count <= GitRemoteSyncParser.maximumRefLength
    else { throw readError(repoRoot: repoRoot, message: "Git operation state is unavailable.") }
    return URL(
      fileURLWithPath: path,
      relativeTo: URL(fileURLWithPath: repoRoot, isDirectory: true)
    ).standardized.path
  }

  private func readObjectID(
    repoRoot: String, requestID: GitRequestID, arguments: [String], message: String
  ) async throws -> GitObjectID {
    let result = await run(repoRoot: repoRoot, requestID: requestID, arguments: arguments)
    guard result.succeeded, !result.stdoutTruncated else {
      throw readError(repoRoot: repoRoot, message: message)
    }
    return try parseObjectID(result.stdout, repoRoot: repoRoot)
  }

  private func readOptionalHeadObjectID(
    repoRoot: String, requestID: GitRequestID, attached: Bool
  ) async throws -> GitObjectID? {
    let result = await run(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["rev-parse", "--verify", "--quiet", "HEAD"])
    if result.succeeded, !result.stdoutTruncated {
      return try parseObjectID(result.stdout, repoRoot: repoRoot)
    }
    if attached, result.exitCode == 1, !result.timedOut, !result.cancelled {
      return nil
    }
    throw readError(repoRoot: repoRoot, message: "Current HEAD object is unavailable.")
  }

  private func readHeadRef(repoRoot: String, requestID: GitRequestID) async throws -> GitFullRef? {
    let result = await run(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["symbolic-ref", "--quiet", "HEAD"])
    if result.succeeded {
      return try parseFullRef(result.stdout, repoRoot: repoRoot)
    }
    if result.exitCode == 1, !result.timedOut, !result.cancelled {
      return nil
    }
    throw readError(repoRoot: repoRoot, message: "Current HEAD identity is unavailable.")
  }

  private func parseFullRef(_ data: Data, repoRoot: String) throws -> GitFullRef {
    guard let value = line(data), value.utf8.count <= GitRemoteSyncParser.maximumRefLength,
      value.hasPrefix("refs/heads/"), value.count > "refs/heads/".count,
      let ref = try? GitFullRef(value)
    else { throw readError(repoRoot: repoRoot, message: "Current HEAD identity is malformed.") }
    return ref
  }

  private func parsePullStatus(_ data: Data, repoRoot: String) throws -> Bool {
    guard data.count <= GitRemoteSyncParser.maximumOutputBytes else {
      throw readError(repoRoot: repoRoot, message: "Pull continuation status is malformed.")
    }
    guard !data.isEmpty else { return false }
    guard data.last == 0, let output = String(data: data, encoding: .utf8) else {
      throw readError(repoRoot: repoRoot, message: "Pull continuation status is malformed.")
    }
    let records = output.split(separator: "\0", omittingEmptySubsequences: true)
    guard records.count <= GitRemoteSyncParser.maximumRecordCount,
      records.allSatisfy({
        !$0.isEmpty && $0.utf8.count <= GitRemoteSyncParser.maximumRefLength
      })
    else {
      throw readError(repoRoot: repoRoot, message: "Pull continuation status exceeds its bound.")
    }
    switch GitStatusParser.parseStatus(data, repoRoot: repoRoot) {
    case .success(let parsed):
      return parsed.workingTree.hasConflicts
    case .failure:
      throw readError(repoRoot: repoRoot, message: "Pull continuation status is malformed.")
    }
  }

  private func parseObjectID(_ data: Data, repoRoot: String) throws -> GitObjectID {
    guard let value = line(data), let objectID = try? GitObjectID(value) else {
      throw readError(repoRoot: repoRoot, message: "Git object identity is malformed.")
    }
    return objectID
  }

  private func line(_ data: Data) -> String? {
    guard data.count <= GitRemoteSyncParser.maximumOutputBytes,
      let value = String(data: data, encoding: .utf8)
    else { return nil }
    let lines = value.split(whereSeparator: \.isNewline)
    guard lines.count == 1 else { return nil }
    return String(lines[0])
  }

  private func run(
    repoRoot: String, requestID: GitRequestID, arguments: [String]
  ) async -> GitCommandResult {
    await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, arguments: arguments, standardInput: .closed,
        timeout: timeout, requestID: requestID,
        stdoutLimit: GitRemoteSyncParser.maximumOutputBytes,
        stderrLimit: GitRemoteSyncParser.maximumOutputBytes))
  }

  private func readError(repoRoot: String, message: String) -> GitContractError {
    GitErrorClassifier.parseFailure(
      repoRoot: repoRoot,
      operationFamily: .remote,
      diagnosticCode: "git_remote_sync_authority_unavailable",
      message: message)
  }
}
