import Foundation
import IbudoCore

public struct GitHubCreateLocalCapture: Equatable, Sendable {
  public let repositoryID: GitRepositoryID
  public let contextGeneration: Int
  public let baseRepositoryID: GitHubRepositoryID
  public let baseRefName: String
  public let headRepositoryID: GitHubRepositoryID
  public let headFullRef: String
  public let existingPullRequest: Bool
  public let selectedRemoteName: String?
  public let sourceFullRef: String?
  public let sourceKind: GitBranchKind

  public init(
    repositoryID: GitRepositoryID, contextGeneration: Int,
    baseRepositoryID: GitHubRepositoryID, baseRefName: String,
    headRepositoryID: GitHubRepositoryID, headFullRef: String,
    existingPullRequest: Bool, selectedRemoteName: String? = nil,
    sourceFullRef: String? = nil, sourceKind: GitBranchKind = .local
  ) {
    self.repositoryID = repositoryID
    self.contextGeneration = contextGeneration
    self.baseRepositoryID = baseRepositoryID
    self.baseRefName = baseRefName
    self.headRepositoryID = headRepositoryID
    self.headFullRef = headFullRef
    self.existingPullRequest = existingPullRequest
    self.selectedRemoteName = selectedRemoteName
    self.sourceFullRef = sourceFullRef
    self.sourceKind = sourceKind
  }
}

public enum GitHubCreateLocalObservationError: Error, Equatable, Sendable {
  case commandFailed
  case malformedOutput
  case remoteIdentityMismatch
}

public final class GitHubCreateLocalRepositoryObserver: @unchecked Sendable {
  public typealias RemoteRepository =
    @Sendable (String) async throws -> GitHubRepositoryID?

  private let commandRunner: GitCommandRunning
  private let remoteRepository: RemoteRepository
  private let timeout: TimeInterval

  public init(
    commandRunner: GitCommandRunning = GitHubRoutingGitRunner(),
    remoteRepository: @escaping RemoteRepository, timeout: TimeInterval = 5
  ) {
    self.commandRunner = commandRunner
    self.remoteRepository = remoteRepository
    self.timeout = timeout
  }

  public func observe(_ capture: GitHubCreateLocalCapture) async throws
    -> GitHubCreatePolicyInput
  {
    if !GitHubEnvironmentScope.contains(capture.repositoryID) {
      return try await GitHubEnvironmentScope.withRepository(capture.repositoryID) {
        try await self.observe(capture)
      }
    }
    let root = capture.repositoryID.root
    let localFullRef: String?
    if let sourceFullRef = capture.sourceFullRef {
      localFullRef = sourceFullRef
    } else {
      localFullRef = try await optionalOutput(
        ["symbolic-ref", "--quiet", "HEAD"], root: root, id: "create-local-ref",
        absenceExitCodes: [1])
    }
    let sourceRef = capture.sourceFullRef ?? "HEAD"
    let head = try objectID(
      try await requiredOutput(
        ["rev-parse", "--verify", sourceRef], root: root, id: "create-local-head"))
    let upstream: GitHubCreateUpstreamObservation?
    if capture.sourceFullRef != nil, capture.sourceKind == .local,
      let localFullRef, let remoteName = capture.selectedRemoteName
    {
      upstream = try await observeExplicitUpstream(
        capture: capture, localFullRef: localFullRef, remoteName: remoteName,
        root: root)
    } else if capture.sourceFullRef == nil, let localFullRef {
      upstream = try await observeUpstream(
        capture: capture, localFullRef: localFullRef, root: root)
    } else {
      upstream = nil
    }
    let selectedRemote: GitHubCreateRemoteObservation?
    if upstream == nil, let name = capture.selectedRemoteName {
      selectedRemote = try await observeSelectedRemote(
        name: name, capture: capture, root: root)
    } else {
      selectedRemote = nil
    }
    return try GitHubCreatePolicyInput(
      localRepositoryID: capture.repositoryID,
      contextGeneration: capture.contextGeneration,
      localFullRef: localFullRef,
      localHeadObjectID: head,
      baseRepositoryID: capture.baseRepositoryID,
      baseRefName: capture.baseRefName,
      headRepositoryID: capture.headRepositoryID,
      headFullRef: capture.headFullRef,
      existingPullRequest: capture.existingPullRequest,
      upstream: upstream,
      selectedRemote: selectedRemote)
  }

  private func observeExplicitUpstream(
    capture: GitHubCreateLocalCapture, localFullRef: String,
    remoteName: String, root: String
  ) async throws -> GitHubCreateUpstreamObservation? {
    let remote = try await observeSelectedRemote(
      name: remoteName, capture: capture, root: root)
    guard let objectID = remote.objectID else { return nil }
    let counts = try await requiredOutput(
      ["rev-list", "--left-right", "--count", "\(localFullRef)...\(remote.remoteTrackingFullRef)"],
      root: root, id: "create-selected-counts"
    )
    .split(whereSeparator: \Character.isWhitespace)
    guard counts.count == 2, let ahead = Int(counts[0]), let behind = Int(counts[1])
    else { throw GitHubCreateLocalObservationError.malformedOutput }
    return GitHubCreateUpstreamObservation(
      remoteName: remoteName, repositoryID: capture.headRepositoryID,
      remoteTrackingFullRef: remote.remoteTrackingFullRef,
      objectID: objectID, ahead: ahead, behind: behind)
  }

  private func observeUpstream(
    capture: GitHubCreateLocalCapture, localFullRef: String, root: String
  ) async throws -> GitHubCreateUpstreamObservation? {
    guard
      let upstreamFullRef = try await optionalOutput(
        ["rev-parse", "--symbolic-full-name", "@{upstream}"],
        root: root, id: "create-upstream-ref", absenceExitCodes: [128])
    else { return nil }
    let localName = String(localFullRef.dropFirst("refs/heads/".count))
    guard
      let remoteName = try await optionalOutput(
        ["config", "--get", "branch.\(localName).remote"],
        root: root, id: "create-upstream-remote", absenceExitCodes: [1]),
      remoteName != ".", try await remoteRepository(remoteName) == capture.headRepositoryID
    else { throw GitHubCreateLocalObservationError.remoteIdentityMismatch }
    let upstreamOID = try objectID(
      try await requiredOutput(
        ["rev-parse", "--verify", upstreamFullRef], root: root, id: "create-upstream-head"))
    let counts = try await requiredOutput(
      ["rev-list", "--left-right", "--count", "HEAD...\(upstreamFullRef)"],
      root: root, id: "create-upstream-counts"
    )
    .split(whereSeparator: \Character.isWhitespace)
    guard counts.count == 2, let ahead = Int(counts[0]), let behind = Int(counts[1]) else {
      throw GitHubCreateLocalObservationError.malformedOutput
    }
    return GitHubCreateUpstreamObservation(
      remoteName: remoteName, repositoryID: capture.headRepositoryID,
      remoteTrackingFullRef: upstreamFullRef,
      objectID: upstreamOID, ahead: ahead, behind: behind)
  }

  private func observeSelectedRemote(
    name: String, capture: GitHubCreateLocalCapture, root: String
  ) async throws -> GitHubCreateRemoteObservation {
    guard try await remoteRepository(name) == capture.headRepositoryID else {
      throw GitHubCreateLocalObservationError.remoteIdentityMismatch
    }
    let shortRef = String(capture.headFullRef.dropFirst("refs/heads/".count))
    let trackingRef =
      capture.sourceKind == .remoteTracking
      ? capture.sourceFullRef ?? "refs/remotes/\(name)/\(shortRef)"
      : "refs/remotes/\(name)/\(shortRef)"
    let trackingOID = try await optionalOutput(
      ["rev-parse", "--verify", trackingRef], root: root, id: "create-selected-head",
      absenceExitCodes: [128]
    )
    .map(objectID)
    return GitHubCreateRemoteObservation(
      remoteName: name, repositoryID: capture.headRepositoryID,
      remoteTrackingFullRef: trackingRef, objectID: trackingOID)
  }

  private func requiredOutput(
    _ arguments: [String], root: String, id: String
  ) async throws -> String {
    guard let value = try await optionalOutput(arguments, root: root, id: id) else {
      throw GitHubCreateLocalObservationError.commandFailed
    }
    return value
  }

  private func optionalOutput(
    _ arguments: [String], root: String, id: String,
    absenceExitCodes: Set<Int32> = []
  ) async throws -> String? {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: root, repositoryID: GitHubEnvironmentScope.current?.repositoryID, arguments: arguments, timeout: timeout,
        requestID: GitRequestID(id)))
    guard result.didStart, !result.timedOut, !result.cancelled,
      !result.stdoutTruncated, !result.stderrTruncated
    else { throw GitHubCreateLocalObservationError.commandFailed }
    guard result.exitCode == 0 else {
      guard absenceExitCodes.contains(result.exitCode) else {
        throw GitHubCreateLocalObservationError.commandFailed
      }
      return nil
    }
    guard let output = String(data: result.stdout, encoding: .utf8) else {
      throw GitHubCreateLocalObservationError.malformedOutput
    }
    let value = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { throw GitHubCreateLocalObservationError.malformedOutput }
    return value
  }

  private func objectID(_ value: String) throws -> GitObjectID {
    do { return try GitObjectID(value) } catch {
      throw GitHubCreateLocalObservationError.malformedOutput
    }
  }
}
