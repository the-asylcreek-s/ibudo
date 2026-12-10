import Foundation
import IbudoCore

/// Reads a remote's URL through the repository's bound runner, so it works for local, forwarded and SSH repositories.
/// The URL can embed credentials; callers copy it and never log it.
public struct GitRemoteURLReader: Sendable {
  private let runner: any GitCommandRunning
  private let timeout: TimeInterval

  public init(runner: any GitCommandRunning, timeout: TimeInterval = 5) {
    self.runner = runner
    self.timeout = timeout
  }

  /// The remote's URL without http(s) userinfo, or nil when Git cannot read it.
  public func read(remote: GitRemoteName, repositoryID: GitRepositoryID) async -> String? {
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID,
        arguments: ["remote", "get-url", "--", remote.rawValue],
        timeout: timeout, requestID: GitRequestID(UUID().uuidString),
        stdoutLimit: 4_096, stderrLimit: 4_096))
    guard result.didStart, result.succeeded, !result.stdoutTruncated,
      let text = String(data: result.stdout, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !text.isEmpty
    else { return nil }
    return Self.redactingUserinfo(text)
  }

  /// Drops `user:password@` and `token@` from http(s) URLs. scp-style `git@host:path` and other schemes stay as they are.
  public static func redactingUserinfo(_ url: String) -> String {
    let lowered = url.lowercased()
    guard let scheme = ["https://", "http://"].first(where: lowered.hasPrefix) else { return url }
    let authorityStart = url.index(url.startIndex, offsetBy: scheme.count)
    let rest = url[authorityStart...]
    let authorityEnd = rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex
    guard let at = rest[..<authorityEnd].lastIndex(of: "@") else { return url }
    return String(url[..<authorityStart]) + String(rest[rest.index(after: at)...])
  }
}
