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

  /// Removes secrets from a `scheme://` URL's userinfo. http(s) loses all of it (`token@` is a
  /// credential); other schemes keep the user, which is part of the address (`ssh://git@host`), and
  /// lose only `:password`. scp-style `git@host:path` stays as it is.
  public static func redactingUserinfo(_ url: String) -> String {
    guard let separator = url.range(of: "://") else { return url }
    let authorityStart = separator.upperBound
    let rest = url[authorityStart...]
    let authorityEnd = rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex
    guard let at = rest[..<authorityEnd].lastIndex(of: "@") else { return url }
    let scheme = url[..<separator.lowerBound].lowercased()
    let host = String(rest[rest.index(after: at)...])
    if scheme == "http" || scheme == "https" { return String(url[..<authorityStart]) + host }
    let user = rest[..<at].prefix { $0 != ":" }
    return String(url[..<authorityStart]) + user + "@" + host
  }
}
