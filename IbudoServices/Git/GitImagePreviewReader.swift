import Foundation
import IbudoCore

/// Reads the version of a changed file that its diff shows, for binary image previews.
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

  /// Reads an uncommitted lane's image, unless `known` is still its version.
  public func read(
    _ request: GitWorkingTreeDiffRequest, path: RepositoryRelativePath, lane: DiffLaneIdentity,
    known: GitImageVersion? = nil
  ) async throws -> GitImagePreviewRead {
    guard let status = request.workingTree.changedFiles.first(where: { $0.path == path.rawValue })
    else { throw GitWorkingTreeDiffError.invalidFileRail }
    switch Self.source(for: status, lane: lane) {
    case .worktree:
      return try await readWorktree(request.repositoryID, path: path.rawValue, known: known)
    case .object(let revision):
      guard let output = try await run(
        ["rev-parse", "--verify", "--quiet", revision], request.repositoryID, request.requestID, stdoutLimit: 128)
      else { return .unavailable }
      let blob = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      return try await readBlob(blob, request.repositoryID, request.requestID, known: known)
    }
  }

  /// Reads the image of a commit, stash or branch file. A branch that includes the working tree shows
  /// the file on disk; everything else shows the blob its patch names.
  public func readCaptured(
    _ file: DiffFile, includesWorkingTree: Bool, repositoryID: GitRepositoryID, requestID: GitRequestID,
    known: GitImageVersion? = nil
  ) async throws -> GitImagePreviewRead {
    if includesWorkingTree, file.status != .deleted {
      return try await readWorktree(repositoryID, path: file.displayPath, known: known)
    }
    guard let blobs = Self.patchBlobs(file) else { throw GitWorkingTreeDiffError.commandFailed }
    return try await readBlob(
      file.status == .deleted ? blobs.old : blobs.new, repositoryID, requestID, known: known)
  }

  /// The blobs on a binary patch's `index <old>..<new>` line; captured patches are read with `--full-index`.
  private static func patchBlobs(_ file: DiffFile) -> (old: String, new: String)? {
    guard case .boundedRawPatch(let patch, _, _, _) = file.fallback,
      let line = patch.split(separator: "\n").first(where: { $0.hasPrefix("index ") })
    else { return nil }
    let blobs = line.dropFirst("index ".count).prefix { $0 != " " }.components(separatedBy: "..")
    return blobs.count == 2 ? (blobs[0], blobs[1]) : nil
  }

  private func readWorktree(
    _ repositoryID: GitRepositoryID, path: String, known: GitImageVersion?
  ) async throws -> GitImagePreviewRead {
    let info = try await files.stat(repositoryID: repositoryID, path: path)
    guard info.kind == .regular, info.size <= byteLimit else { return .unavailable }
    let version = info.modTimeNS.map { GitImageVersion.file(size: info.size, modTimeNS: $0) }
    if let version, version == known { return .unchanged }
    var data = Data()
    try await files.streamChunks(repositoryID: repositoryID, path: path, expectedSize: info.size) { chunk in
      try Task.checkCancellation()
      guard data.count + chunk.count <= byteLimit else { throw GitWorkingTreeDiffError.commandFailed }
      data.append(chunk)
      return true
    }
    return .loaded(data, version: version)
  }

  private func readBlob(
    _ blob: String, _ repositoryID: GitRepositoryID, _ requestID: GitRequestID, known: GitImageVersion?
  ) async throws -> GitImagePreviewRead {
    guard (try? GitObjectID(blob)) != nil else { throw GitWorkingTreeDiffError.commandFailed }
    if known == .blob(blob) { return .unchanged }
    guard let data = try await run(["cat-file", "blob", blob], repositoryID, requestID, stdoutLimit: byteLimit)
    else { return .unavailable }
    return .loaded(data, version: .blob(blob))
  }

  /// Nil when the output is over the limit.
  private func run(
    _ arguments: [String], _ repositoryID: GitRepositoryID, _ requestID: GitRequestID, stdoutLimit: Int
  ) async throws -> Data? {
    let result = await commandRunner.run(GitCommandRequest(
      repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: arguments, standardInput: .closed, timeout: 10,
      requestID: requestID, stdoutLimit: stdoutLimit, stderrLimit: 4_096))
    if Task.isCancelled || result.cancelled { throw CancellationError() }
    if result.stdoutTruncated { return nil }
    guard result.succeeded else { throw GitWorkingTreeDiffError.commandFailed }
    return result.stdout
  }
}
