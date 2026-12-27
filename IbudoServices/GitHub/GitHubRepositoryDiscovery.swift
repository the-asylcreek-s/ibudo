import Foundation
import IbudoCore

/// Reads the repository's Git configuration without consulting ambient gh repository overrides.
struct GitHubRepositoryDiscovery: Sendable {
  let runner: any GitCommandRunning
  var environmentResolver: any RepositoryEnvironmentResolving = RepositoryEnvironmentResolver()
  var credentialResolver: any GitHubCredentialResolving = GitHubCredentialResolver()
  var remoteURLResolver = GitHubRemoteURLResolver()

  func resolve(root: String, candidateHost: String?) async throws -> GitHubRepositoryID {
    let environment = try await environment(root: root)
    let names = try await output(["remote"], root: root)
      .split(whereSeparator: \.isNewline).map(String.init)
    var candidates: [(name: String, id: GitHubRepositoryID)] = []
    var defaults: [GitHubRepositoryID] = []
    var isHostOutOfReach = false
    for name in names {
      let url = try await output(["remote", "get-url", "--", name], root: root)
      let id: GitHubRepositoryID
      do {
        id = try await remoteURLResolver.resolve(url, root: root, environment: environment)
      } catch {
        // These say that the remote is not on GitHub. Others come from the SSH host that reads an alias.
        let isOutsideGitHub = error is GitHubServiceError || error is GitHubContractValidationError
        if !isOutsideGitHub { isHostOutOfReach = true }
        continue
      }
      guard candidateHost == nil || id.host == candidateHost?.lowercased() else { continue }
      guard
        await isGitHubHost(
          id.host, explicitHost: candidateHost, root: root, environment: environment)
      else { continue }
      candidates.append((name, id))
      let selection = try await output(
        ["config", "--get", "remote.\(name).gh-resolved"], root: root, absentAllowed: true)
      if selection == "base" {
        defaults.append(id)
      } else if !selection.isEmpty {
        let parts = selection.split(separator: "/")
        let host = parts.count == 3 ? String(parts[0]) : id.host
        let ownerAndName = parts.count == 3 ? parts.dropFirst().joined(separator: "/") : selection
        let selected = try GitHubRepositoryID(host: host, nameWithOwner: ownerAndName)
        guard selected.host == id.host else { throw GitHubServiceError.repositoryAmbiguous }
        defaults.append(selected)
      }
    }
    if let first = defaults.first {
      guard defaults.allSatisfy({ $0 == first }) else {
        throw GitHubServiceError.repositoryAmbiguous
      }
      return first
    }
    for preferred in ["upstream", "github", "origin"] {
      if let candidate = candidates.first(where: { $0.name.lowercased() == preferred }) {
        return candidate.id
      }
    }
    guard let first = candidates.first else {
      throw isHostOutOfReach
        ? GitHubServiceError.environmentUnavailable : GitHubServiceError.repositoryUnresolved
    }
    guard candidates.allSatisfy({ $0.id == first.id }) else {
      throw GitHubServiceError.repositoryAmbiguous
    }
    return first.id
  }

  private func isGitHubHost(
    _ host: String, explicitHost: String?, root: String, environment: [String: String]
  ) async -> Bool {
    if host == "github.com" || host.hasSuffix(".ghe.com") || host == explicitHost?.lowercased()
      || host == environment["GH_HOST"]?.lowercased()
    {
      return true
    }
    if let scope = GitHubEnvironmentScope.current, scope.remoteBackend != nil {
      guard let inspection = try? await scope.inspect(host: host) else { return false }
      return host == inspection.configuredHost?.lowercased() || inspection.hasStoredLogin == true
    }
    // An enterprise token alone does not authorize sending it to every Git remote.
    // Ask gh about a stored login without allowing environment credentials to answer.
    var storedLoginEnvironment = environment
    for key in ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"] {
      storedLoginEnvironment.removeValue(forKey: key)
    }
    return
      (try? await credentialResolver.token(
        host: host, root: root, environment: storedLoginEnvironment)) != nil
  }

  private func environment(root: String) async throws -> [String: String] {
    do {
      if let scope = GitHubEnvironmentScope.current {
        if scope.remoteBackend != nil { return [:] }
        return try await scope.environment(using: environmentResolver)
      }
      return try await environmentResolver.resolve(root: root)
    } catch { throw GitHubServiceError.environmentUnavailable }
  }

  private func output(_ arguments: [String], root: String, absentAllowed: Bool = false) async throws
    -> String
  {
    let environment = try await environment(root: root)
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: root, repositoryID: GitHubEnvironmentScope.current?.repositoryID,
        arguments: arguments,
        environmentSnapshot: GitHubEnvironmentScope.current?.remoteBackend == nil
          ? environment : nil,
        standardInput: .closed, timeout: 5, requestID: GitRequestID(UUID().uuidString),
        stdoutLimit: 65_536, stderrLimit: 4_096))
    if result.cancelled { throw GitHubServiceError.cancelled }
    if result.timedOut { throw GitHubServiceError.timeout }
    // A busy or dropped SSH connection says nothing about the repository.
    guard result.didStart, !result.outcomeUncertain else {
      throw GitHubServiceError.environmentUnavailable
    }
    guard !result.stdoutTruncated, !result.stderrTruncated,
      result.exitCode == 0 || (absentAllowed && result.exitCode == 1),
      let value = String(data: result.stdout, encoding: .utf8)
    else {
      throw GitHubServiceError.repositoryUnresolved
    }
    return value.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
