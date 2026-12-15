import Foundation
import IbudoCore

public protocol GitHubCredentialResolving: Sendable {
  func token(host: String, root: String, environment: [String: String]) async throws -> String
}

/// The only GitHub CLI invocation retained by API workflows. Output stays in workflow memory.
public struct GitHubCredentialResolver: GitHubCredentialResolving {
  private let executor: any GitProcessExecuting

  public init(executor: any GitProcessExecuting = GitFoundationProcessExecutor()) {
    self.executor = executor
  }

  public static func environmentToken(host: String, environment: [String: String]) -> String? {
    let host = host.lowercased()
    let keys =
      host == "github.com" || host == "github.localhost" || host.hasSuffix(".ghe.com")
      ? ["GH_TOKEN", "GITHUB_TOKEN"] : ["GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"]
    return keys.compactMap { environment[$0] }.first { !$0.isEmpty }
  }

  public func token(host: String, root: String, environment: [String: String]) async throws
    -> String
  {
    if let token = Self.environmentToken(host: host, environment: environment) { return token }
    try Task.checkCancellation()
    guard let executable = PathExecutableLookup.find("gh", in: environment["PATH"]) else {
      throw GitHubHTTPFailure.credentialExecutableMissing
    }
    var environment = environment
    for key in ["GH_DEBUG", "DEBUG", "GH_REPO", "GH_HOST"] { environment.removeValue(forKey: key) }
    environment["GH_PROMPT_DISABLED"] = "1"
    environment["GH_NO_UPDATE_NOTIFIER"] = "1"
    environment["GH_PAGER"] = "cat"
    environment["PAGER"] = "cat"
    let result = await executor.run(
      GitProcessInvocation(
        executableURL: executable, executableDisplayName: "gh",
        arguments: ["auth", "token", "--hostname", host], environment: environment,
        currentDirectoryURL: URL(fileURLWithPath: root, isDirectory: true),
        standardInput: .closed, timeout: 10, stdoutLimit: 16_384, stderrLimit: 1_024))
    if result.cancelled { throw GitHubHTTPFailure.cancelled }
    if result.timedOut { throw GitHubHTTPFailure.timeout }
    guard result.didStart, result.exitCode == 0, !result.stdoutTruncated,
      let token = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(
        in: .whitespacesAndNewlines),
      !token.isEmpty, !token.contains("\n"), !token.contains("\r")
    else { throw GitHubHTTPFailure.authenticationRequired }
    return token
  }
}
