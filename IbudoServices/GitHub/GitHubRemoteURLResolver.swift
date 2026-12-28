import Foundation
import IbudoCore

/// Local Git SSH aliases are resolved without opening an SSH connection.
struct GitHubRemoteURLResolver: Sendable {
  var executor: any GitProcessExecuting = GitFoundationProcessExecutor()

  static func remoteURL(
    _ remote: String, in checkout: GitRepositoryID, runner: any GitCommandRunning,
    timeout: TimeInterval
  ) async throws -> String {
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: checkout.root, repositoryID: checkout,
        arguments: ["remote", "get-url", "--", remote],
        timeout: timeout, requestID: GitRequestID("github-published-head"),
        stdoutLimit: 4_096, stderrLimit: 4_096))
    guard result.didStart, result.succeeded, !result.stdoutTruncated, !result.stderrTruncated,
      let url = String(data: result.stdout, encoding: .utf8)
    else { throw GitHubServiceError.repositoryUnresolved }
    return url.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func resolve(
    _ remoteURL: String, root: String, headFullRef: String? = nil, remote: String? = nil
  ) async throws -> GitHubRepositoryID {
    let candidate = try GitHubPublishedHeadResolver.repositoryID(remoteURL)
    guard requiresTranslation(remoteURL, candidate: candidate) else { return candidate }
    let service = GitHubService()
    if service.forwardedOwner != nil, let headFullRef, let remote {
      return try await service.forwardedHead(fullRef: headFullRef, remote: remote).repositoryID
    }
    if let scope = GitHubEnvironmentScope.current, scope.remoteBackend != nil {
      let inspection = try await scope.inspect(host: candidate.host, remoteURL: remoteURL)
      return try GitHubRepositoryID(
        host: inspection.hostname!, nameWithOwner: candidate.nameWithOwner)
    }
    let resolver = RepositoryEnvironmentResolver()
    let environment: [String: String]
    if let scope = GitHubEnvironmentScope.current {
      environment = try await scope.environment(using: resolver)
    } else {
      environment = try await resolver.resolve(root: root)
    }
    return try await resolve(remoteURL, root: root, environment: environment)
  }

  private func requiresTranslation(_ remoteURL: String, candidate: GitHubRepositoryID) -> Bool {
    let isSSH =
      remoteURL.hasPrefix("ssh://") || (!remoteURL.contains("://") && remoteURL.contains("@"))
    return isSSH && candidate.host != "github.com" && !candidate.host.hasSuffix(".ghe.com")
  }

  func resolve(_ remoteURL: String, root: String, environment: [String: String]) async throws
    -> GitHubRepositoryID
  {
    let candidate = try GitHubPublishedHeadResolver.repositoryID(remoteURL)
    guard requiresTranslation(remoteURL, candidate: candidate) else { return candidate }
    if let scope = GitHubEnvironmentScope.current, scope.remoteBackend != nil {
      let inspection = try await scope.inspect(host: candidate.host, remoteURL: remoteURL)
      return try GitHubRepositoryID(
        host: inspection.hostname!, nameWithOwner: candidate.nameWithOwner)
    }
    let executable = PathExecutableLookup.find("ssh", in: environment["PATH"] ?? "/usr/bin:/bin")
    guard let executable else { throw GitHubServiceError.repositoryUnresolved }
    var arguments = ["-G"]
    if let components = URLComponents(string: remoteURL), components.scheme == "ssh" {
      if let user = components.user { arguments += ["-l", user] }
      if let port = components.port { arguments += ["-p", String(port)] }
    } else if let at = remoteURL.firstIndex(of: "@") {
      arguments += ["-l", String(remoteURL[..<at])]
    }
    arguments += ["--", candidate.host]
    let result = await executor.run(
      GitProcessInvocation(
        executableURL: executable, executableDisplayName: "ssh",
        arguments: arguments, environment: environment,
        currentDirectoryURL: URL(fileURLWithPath: root), standardInput: .closed,
        timeout: 5, stdoutLimit: 65_536, stderrLimit: 4_096))
    guard result.didStart, result.exitCode == 0, !result.timedOut, !result.cancelled,
      !result.stdoutTruncated,
      let output = String(data: result.stdout, encoding: .utf8),
      let line = output.split(whereSeparator: \.isNewline).first(where: {
        $0.hasPrefix("hostname ")
      })
    else { throw GitHubServiceError.repositoryUnresolved }
    let host = String(line.dropFirst("hostname ".count)).trimmingCharacters(in: .whitespaces)
    return try GitHubRepositoryID(host: host, nameWithOwner: candidate.nameWithOwner)
  }
}
