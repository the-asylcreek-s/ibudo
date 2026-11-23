import Foundation
import IbudoCore

public enum GitRepositoryWatchLayoutResolverError: Error, Sendable, Equatable {
  case invalidRepositoryRoot
  case commandFailed([String])
  case malformedOutput([String])
  case repositoryMismatch
  case invalidResolvedPath(String)
}

public final class GitRepositoryWatchLayoutResolver: @unchecked Sendable {
  private let commandRunner: any GitCommandRunning
  private let timeout: TimeInterval

  public init(
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    timeout: TimeInterval = 3
  ) {
    self.commandRunner = commandRunner
    self.timeout = timeout
  }

  public func resolve(
    repositoryID: GitRepositoryID,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout {
    let root = repositoryID.root
    guard root.hasPrefix("/"), root.contains("\0") == false else {
      throw GitRepositoryWatchLayoutResolverError.invalidRepositoryRoot
    }

    let worktreeGitDirectory = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--absolute-git-dir"],
      requestID: requestID
    )
    let commonGitDirectory = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--git-common-dir"],
      requestID: requestID
    )
    let indexPath = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--git-path", "index"],
      requestID: requestID
    )
    let headPath = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--git-path", "HEAD"],
      requestID: requestID
    )
    let refsDirectory = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--git-path", "refs"],
      requestID: requestID
    )
    let packedRefsPath = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--git-path", "packed-refs"],
      requestID: requestID
    )
    let stashRefPath = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--git-path", "refs/stash"],
      requestID: requestID
    )
    let resolvedRoot = try await resolvedPath(
      repositoryID: repositoryID,
      arguments: ["rev-parse", "--path-format=absolute", "--show-toplevel"],
      requestID: requestID
    )

    guard resolvedRoot == root else {
      throw GitRepositoryWatchLayoutResolverError.repositoryMismatch
    }

    do {
      return try GitRepositoryWatchLayout(
        repositoryID: repositoryID,
        worktreeRoot: root,
        worktreeGitDirectory: worktreeGitDirectory,
        commonGitDirectory: commonGitDirectory,
        indexPath: indexPath,
        headPath: headPath,
        refsDirectory: refsDirectory,
        packedRefsPath: packedRefsPath,
        stashRefPath: stashRefPath
      )
    } catch {
      throw GitRepositoryWatchLayoutResolverError.invalidResolvedPath("\(error)")
    }
  }

  private func resolvedPath(
    repositoryID: GitRepositoryID,
    arguments: [String],
    requestID: GitRequestID
  ) async throws -> String {
    let root = repositoryID.root
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: root, repositoryID: repositoryID,
        arguments: arguments,
        timeout: timeout,
        requestID: requestID,
        stdoutLimit: 16_384,
        stderrLimit: 16_384
      )
    )
    guard result.succeeded else {
      throw GitRepositoryWatchLayoutResolverError.commandFailed(arguments)
    }
    guard var output = String(data: result.stdout, encoding: .utf8) else {
      throw GitRepositoryWatchLayoutResolverError.malformedOutput(arguments)
    }
    if output.hasSuffix("\r\n") {
      output.removeLast(2)
    } else if output.hasSuffix("\n") {
      output.removeLast()
    }
    guard output.isEmpty == false,
      output.contains("\0") == false,
      output.contains("\n") == false,
      output.contains("\r") == false
    else {
      throw GitRepositoryWatchLayoutResolverError.malformedOutput(arguments)
    }

    if output.hasPrefix("/") == false {
      output = commandRunner.usesServerRepositoryPaths
        ? root + "/" + output
        : URL(fileURLWithPath: root, isDirectory: true)
          .appendingPathComponent(output).standardizedFileURL.path
    }
    guard output.hasPrefix("/") else {
      throw GitRepositoryWatchLayoutResolverError.invalidResolvedPath(output)
    }
    return commandRunner.usesServerRepositoryPaths
      ? GitRepositoryPath.lexicalRoot(output) : GitRepositoryPath.canonicalRoot(output)
  }
}
