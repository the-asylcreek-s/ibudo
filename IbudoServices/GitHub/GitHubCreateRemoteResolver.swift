import Foundation
import IbudoCore

public struct GitHubCreateRemoteResolver: Sendable {
  private let runner: GitCommandRunning
  private let timeout: TimeInterval

  public init(
    runner: GitCommandRunning = GitHubRoutingGitRunner(), timeout: TimeInterval = 5
  ) {
    self.runner = runner
    self.timeout = timeout
  }

  public func resolve(
    localRepositoryID: GitRepositoryID, headFullRef: String,
    host: String
  ) async throws -> [String: GitHubCreateRemoteObservation] {
    guard headFullRef.hasPrefix("refs/heads/") else {
      throw GitHubServiceError.malformedOutput
    }
    let repositories = try await repositories(
      localRepositoryID: localRepositoryID, host: host, headFullRef: headFullRef)
    let shortRef = String(headFullRef.dropFirst("refs/heads/".count))
    var remotes: [String: GitHubCreateRemoteObservation] = [:]
    for (name, repositoryID) in repositories {
      let trackingRef = "refs/remotes/\(name)/\(shortRef)"
      let objectID = try? await objectID(trackingRef, repositoryID: localRepositoryID)
      remotes[name] = GitHubCreateRemoteObservation(
        remoteName: name, repositoryID: repositoryID,
        remoteTrackingFullRef: trackingRef, objectID: objectID)
    }
    return remotes
  }

  public func repositories(
    localRepositoryID: GitRepositoryID, host: String, headFullRef: String? = nil
  ) async throws -> [String: GitHubRepositoryID] {
    let names = try await output(["remote"], repositoryID: localRepositoryID)
      .split(whereSeparator: \Character.isNewline).map(String.init).sorted()
    var repositories: [String: GitHubRepositoryID] = [:]
    for name in names {
      guard
        let url = try? await output(
          ["remote", "get-url", "--", name], repositoryID: localRepositoryID),
        let repositoryID = try? await GitHubRemoteURLResolver().resolve(
          url, root: localRepositoryID.root, headFullRef: headFullRef, remote: name),
        repositoryID.host == host
      else { continue }
      repositories[name] = GitHubRepositoryNames.current(repositoryID)
    }
    return repositories
  }

  /// The repository that the remote's address leads to now, or `nil` when the remote is gone.
  public func repository(
    remote: String, localRepositoryID: GitRepositoryID, service: GitHubService
  ) async throws -> GitHubRepositoryID? {
    guard
      let url = try? await output(
        ["remote", "get-url", "--", remote], repositoryID: localRepositoryID)
    else { return nil }
    return try await service.pushDestination(
      GitHubRemoteURLResolver().resolve(url, root: localRepositoryID.root))
  }

  /// Whether a push to the remote reaches the repository. Git can push to another address than it
  /// fetches from, or to several.
  public func pushes(
    to repository: GitHubRepositoryID, remote: String, localRepositoryID: GitRepositoryID,
    service: GitHubService
  ) async throws -> Bool {
    // The owner of a forwarded checkout checks this itself before it pushes.
    if service.forwardedOwner != nil { return true }
    let urls = try await output(
      ["remote", "get-url", "--push", "--all", "--", remote], repositoryID: localRepositoryID)
    for url in urls.split(whereSeparator: \.isNewline).map(String.init) {
      guard (try? GitHubPublishedHeadResolver.repositoryID(url)) != nil else { continue }
      let named = try await GitHubRemoteURLResolver().resolve(url, root: localRepositoryID.root)
      guard named.host == repository.host else { continue }
      do {
        let reached =
          named == repository
          ? try await service.pushDestination(named) : try await service.currentRepository(named).id
        if reached == repository { return true }
      } catch GitHubServiceError.repositoryUnresolved, GitHubServiceError.malformedOutput,
        GitHubParseError.malformedOutput
      {
        continue  // The address leads to a repository that is gone, hidden or empty.
      }
    }
    return false
  }

  private func objectID(
    _ ref: String, repositoryID: GitRepositoryID
  ) async throws -> GitObjectID? {
    let result = await run(
      ["rev-parse", "--verify", "--quiet", ref], repositoryID: repositoryID)
    guard result.didStart, !result.timedOut, !result.cancelled,
      !result.stdoutTruncated, !result.stderrTruncated
    else { throw GitHubServiceError.commandFailed }
    guard result.exitCode == 0 else { return nil }
    guard
      let value = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
    else { throw GitHubServiceError.malformedOutput }
    return try GitObjectID(value)
  }

  private func output(
    _ arguments: [String], repositoryID: GitRepositoryID
  ) async throws -> String {
    let result = await run(arguments, repositoryID: repositoryID)
    guard result.didStart, result.succeeded, !result.stdoutTruncated,
      !result.stderrTruncated,
      let value = String(data: result.stdout, encoding: .utf8)
    else { throw GitHubServiceError.commandFailed }
    return value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func run(
    _ arguments: [String], repositoryID: GitRepositoryID
  ) async -> GitCommandResult {
    await runner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID, arguments: arguments, timeout: timeout,
        requestID: GitRequestID(UUID().uuidString), stdoutLimit: 16_384,
        stderrLimit: 4_096))
  }
}
