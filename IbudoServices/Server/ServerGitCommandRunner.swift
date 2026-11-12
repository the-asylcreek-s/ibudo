import Foundation
import IbudoCore

/// Used by production services that select repositories per request.
public struct ServerGitCommandRunner: GitCommandRunning {
  private let server: ServerGitService
  public var usesServerRepositoryPaths: Bool { true }
  public func repositoryID(forRoot root: String) -> GitRepositoryID {
    GitRepositoryID(serverCanonicalRoot: root)
  }
  public init(server: ServerGitService) { self.server = server }

  public func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }
  public func run(_ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void) async
    -> GitCommandResult
  {
    do {
      let binding = try await server.binding(for: request.repositoryID)
      return await GitRemoteCommandRunner(server: server, binding: binding).run(
        request, onStart: onStart)
    } catch {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: 126,
        commandSummary: "server git", cancelled: Task.isCancelled, didStart: false)
    }
  }
}
