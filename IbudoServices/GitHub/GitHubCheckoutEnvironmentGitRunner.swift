import Foundation
import IbudoCore

struct GitHubCheckoutEnvironmentGitRunner: GitCommandRunning {
  let base: any GitCommandRunning
  let environment: [String: String]
  let repositories: Set<GitHubRepositoryID>
  let credentialResolver: any GitHubCredentialResolving
  var boundRepositoryID: GitRepositoryID? { base.boundRepositoryID }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    var environment = environment
    if request.arguments.first == "fetch" {
      do { environment = try await fetchEnvironment(request) } catch {
        return .init(
          stdout: Data(), stderr: Data(), exitCode: 1,
          commandSummary: "git fetch", didStart: false)
      }
    }
    return await base.run(copy(request, environment: environment))
  }

  private func fetchEnvironment(_ request: GitCommandRequest) async throws -> [String: String] {
    guard let separator = request.arguments.firstIndex(of: "--"),
      request.arguments.indices.contains(separator + 1)
    else { throw GitHubHTTPFailure.invalidRequest }
    let source = request.arguments[separator + 1]
    // Git expands insteadOf for both named remotes and explicit URLs.
    let lookup = GitCommandRequest(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      arguments: ["ls-remote", "--get-url", "--", source], environmentSnapshot: environment,
      standardInput: .closed, timeout: request.timeout, requestID: request.requestID,
      stdoutLimit: 16_384, stderrLimit: 4_096)
    let result = await base.run(lookup)
    guard result.succeeded, !result.stdoutTruncated,
      let destination = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(
        in: .whitespacesAndNewlines),
      !destination.isEmpty
    else { throw GitHubHTTPFailure.invalidRequest }
    // SSH and local transports retain native Git authentication.
    guard destination.hasPrefix("https://") else { return environment }
    guard let url = URL(string: destination), url.user == nil, url.password == nil,
      url.query == nil, url.fragment == nil, url.port == nil,
      let identity = try? GitHubPublishedHeadResolver.repositoryID(destination),
      repositories.contains(identity), let scope = GitHubEnvironmentScope.current
    else { throw GitHubHTTPFailure.invalidRequest }
    let token = try await scope.token(
      host: identity.host, environment: environment, using: credentialResolver)
    guard !token.isEmpty, !token.contains("\r"), !token.contains("\n") else {
      throw GitHubHTTPFailure.authenticationRequired
    }
    var captured = environment
    for key in captured.keys where key.hasPrefix("GIT_TRACE") || key == "GIT_CURL_VERBOSE" {
      captured.removeValue(forKey: key)
    }
    let count: Int
    if let existing = captured["GIT_CONFIG_COUNT"] {
      guard let value = Int(existing), (0...64).contains(value) else {
        throw GitHubHTTPFailure.invalidRequest
      }
      count = value
    } else {
      count = 0
    }
    let authorization = Data("x-access-token:\(token)".utf8).base64EncodedString()
    let settings = [
      ("http.\(destination).extraHeader", ""),
      ("http.\(destination).extraHeader", "Authorization: Basic \(authorization)"),
      ("http.\(destination).followRedirects", "false"),
      ("credential.helper", ""),
    ]
    for (offset, setting) in settings.enumerated() {
      captured["GIT_CONFIG_KEY_\(count + offset)"] = setting.0
      captured["GIT_CONFIG_VALUE_\(count + offset)"] = setting.1
    }
    captured["GIT_CONFIG_COUNT"] = String(count + settings.count)
    return captured
  }

  private func copy(_ request: GitCommandRequest, environment: [String: String])
    -> GitCommandRequest
  {
    GitCommandRequest(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      arguments: request.arguments, environmentOverrides: request.environmentOverrides,
      environmentSnapshot: environment, standardInput: request.standardInput,
      timeout: request.timeout,
      requestID: request.requestID, stdoutLimit: request.stdoutLimit,
      stderrLimit: request.stderrLimit)
  }
}
