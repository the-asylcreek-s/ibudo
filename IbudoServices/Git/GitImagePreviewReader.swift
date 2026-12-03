import Foundation
import IbudoCore

/// Reads the version of a changed file that its lane shows, for binary image previews.
public struct GitImagePreviewReader: Sendable {
  public static let defaultByteLimit = 10 * 1_024 * 1_024

  enum Source: Equatable {
    case worktree
    case object(String)
  }

  private let commandRunner: any GitCommandRunning
  private let files: any GitRepositoryFiles
  private let byteLimit: Int

  public init(
    commandRunner: any GitCommandRunning, files: any GitRepositoryFiles,
    byteLimit: Int = GitImagePreviewReader.defaultByteLimit
  ) {
    self.commandRunner = commandRunner
    self.files = files
    self.byteLimit = byteLimit
  }

  /// Unstaged rows show the worktree and staged rows the index. A deletion shows the version it removes.
  static func source(for status: GitChangedFile, lane: DiffLaneIdentity) -> Source {
    // An explicit stage keeps a path like `0:a.png` from being read as stage 0 of `a.png`.
    let index = Source.object(":0:" + status.path)
    switch lane {
    case .unstaged:
      return status.unstagedState == .deleted ? index : .worktree
    case .staged:
      return status.stagedState == .deleted ? .object("HEAD:" + status.path) : index
    }
  }

  public func read(
    _ request: GitWorkingTreeDiffRequest, path: RepositoryRelativePath, lane: DiffLaneIdentity
  ) async throws -> Data {
    guard let status = request.workingTree.changedFiles.first(where: { $0.path == path.rawValue })
    else { throw GitWorkingTreeDiffError.invalidFileRail }
    switch Self.source(for: status, lane: lane) {
    case .worktree: return try await readWorktree(request.repositoryID, path: path.rawValue)
    case .object(let object): return try await readObject(object, request: request)
    }
  }

  private func readWorktree(_ repositoryID: GitRepositoryID, path: String) async throws -> Data {
    let info = try await files.stat(repositoryID: repositoryID, path: path)
    guard info.kind == .regular, info.size <= byteLimit else { throw GitWorkingTreeDiffError.commandFailed }
    var data = Data()
    while true {
      try Task.checkCancellation()
      let chunk = try await files.read(
        repositoryID: repositoryID, path: path, offset: Int64(data.count),
        maxBytes: GitRemoteLimits.chunkBytes)
      if chunk.isEmpty { return data }
      guard data.count + chunk.count <= byteLimit else { throw GitWorkingTreeDiffError.commandFailed }
      data.append(chunk)
    }
  }

  private func readObject(_ object: String, request: GitWorkingTreeDiffRequest) async throws -> Data {
    let result = await commandRunner.run(GitCommandRequest(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      arguments: ["cat-file", "blob", object], standardInput: .closed, timeout: 10,
      requestID: request.requestID, stdoutLimit: byteLimit, stderrLimit: 4_096))
    if Task.isCancelled || result.cancelled { throw CancellationError() }
    guard result.succeeded, !result.stdoutTruncated else { throw GitWorkingTreeDiffError.commandFailed }
    return result.stdout
  }
}
