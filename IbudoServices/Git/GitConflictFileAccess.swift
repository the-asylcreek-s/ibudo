import Foundation
import IbudoCore

/// Git output that is the same for every file in one pass; Stage All reads it once per pass.
struct GitConflictRepositoryState: Sendable, Equatable {
  let absoluteGitDirectory: Data
  let commonGitDirectory: Data
  let head: Data
}

protocol GitConflictFileAccess: Sendable {
  func capture(repositoryID: GitRepositoryID, path: String) async throws -> GitConflictFileCapture
  /// `nil` when the access cannot share repository-wide reads (remote captures run on the server).
  func repositoryState(repositoryID: GitRepositoryID) async throws -> GitConflictRepositoryState?
  func capture(repositoryID: GitRepositoryID, path: String, sharing: GitConflictRepositoryState?) async throws
    -> GitConflictFileCapture
  func replace(repositoryID: GitRepositoryID, path: String, expected: GitConflictFileCapture,
    data: Data, contextMatches: @escaping @Sendable () async -> Bool) async throws -> GitConflictFileCapture
  func stage(repositoryID: GitRepositoryID, path: String, expected: GitConflictFileCapture, contextMatches: @escaping @Sendable () async -> Bool) async throws
}

extension GitConflictFileAccess {
  func repositoryState(repositoryID: GitRepositoryID) async throws -> GitConflictRepositoryState? { nil }

  func capture(repositoryID: GitRepositoryID, path: String, sharing: GitConflictRepositoryState?) async throws
    -> GitConflictFileCapture {
    try await capture(repositoryID: repositoryID, path: path)
  }
}

struct GitLocalConflictFileAccess: GitConflictFileAccess {
  let runner: any GitCommandRunning
  var afterPublication: @Sendable () async throws -> Void = {}

  func capture(repositoryID: GitRepositoryID, path: String) async throws -> GitConflictFileCapture {
    try await capture(repositoryID: repositoryID, path: path, sharing: nil)
  }

  func repositoryState(repositoryID: GitRepositoryID) async throws -> GitConflictRepositoryState? {
    try await readRepositoryState(repositoryID)
  }

  private func readRepositoryState(_ repositoryID: GitRepositoryID) async throws -> GitConflictRepositoryState {
    async let absGitDirTask = command(repositoryID, ["rev-parse", "--absolute-git-dir"])
    async let commonGitDirTask = command(repositoryID, ["rev-parse", "--git-common-dir"])
    async let headTask = command(repositoryID, ["rev-parse", "--verify", "HEAD"])
    return GitConflictRepositoryState(
      absoluteGitDirectory: try await absGitDirTask, commonGitDirectory: try await commonGitDirTask,
      head: try await headTask)
  }

  func capture(repositoryID: GitRepositoryID, path: String, sharing: GitConflictRepositoryState?) async throws
    -> GitConflictFileCapture {
    let file = try GitConflictLocalFile(root: repositoryID.root, path: path)
    let state = try await state(repositoryID: repositoryID, path: path, sharing: sharing)
    try file.validate()
    return GitConflictFileCapture(data: file.data, fileIdentity: file.identity,
      indexState: state.index, operationIdentity: state.operation, markerWidth: state.width)
  }

  func replace(repositoryID: GitRepositoryID, path: String, expected: GitConflictFileCapture,
    data: Data, contextMatches: @escaping @Sendable () async -> Bool = { true }) async throws -> GitConflictFileCapture {
    let file = try GitConflictLocalFile(root: repositoryID.root, path: path)
    guard file.identity == expected.fileIdentity, file.data == expected.data else {
      throw GitConflictServiceError.staleSnapshot
    }
    let fresh = try await capture(repositoryID: repositoryID, path: path)
    guard fresh == expected else { throw GitConflictServiceError.staleSnapshot }
    let gitDirectory = String(decoding: try await command(repositoryID, ["rev-parse", "--absolute-git-dir"]),
      as: UTF8.self).trimmingCharacters(in: .newlines)
    guard await contextMatches() else { throw GitConflictServiceError.contextChanged }
    let publishedIdentity = try await file.replace(with: data, recoveryDirectory: gitDirectory) {
      guard try await capture(repositoryID: repositoryID, path: path) == expected else {
        throw GitConflictServiceError.staleSnapshot
      }
      guard await contextMatches() else { throw GitConflictServiceError.contextChanged }
    }
    do {
      try await afterPublication()
      let result = try await capture(repositoryID: repositoryID, path: path)
      guard result.data == data, result.fileIdentity == publishedIdentity,
        result.indexState == expected.indexState, result.operationIdentity == expected.operationIdentity,
        result.markerWidth == expected.markerWidth else { throw GitConflictServiceError.outcomeUncertain }
      return result
    } catch { throw GitConflictServiceError.outcomeUncertain }
  }

  func stage(repositoryID: GitRepositoryID, path: String, expected: GitConflictFileCapture,
    contextMatches: @escaping @Sendable () async -> Bool = { true }) async throws {
    guard try await capture(repositoryID: repositoryID, path: path) == expected else {
      throw GitConflictServiceError.staleSnapshot
    }
    guard await contextMatches() else { throw GitConflictServiceError.contextChanged }
    let result = await runner.run(GitCommandRequest(repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: ["add", "--", ":(literal)" + path], standardInput: .closed, timeout: 15,
      requestID: GitRequestID(UUID().uuidString)))
    if result.outcomeUncertain || result.timedOut || result.cancelled { throw GitConflictServiceError.outcomeUncertain }
    guard result.succeeded else { throw GitConflictServiceError.unavailable("Git could not stage this file. Refresh and try again.") }
  }

  private func state(repositoryID: GitRepositoryID, path: String, sharing: GitConflictRepositoryState?) async throws
    -> (index: Data, operation: Data, width: Int) {
    async let statusTask = command(repositoryID, ["status", "--porcelain=v1", "-z", "--", ":(literal)" + path])
    async let indexTask = command(repositoryID, ["ls-files", "--stage", "-z", "--", ":(literal)" + path])
    async let attributeTask = command(repositoryID, ["check-attr", "-z", "conflict-marker-size", "--", path])
    async let repositoryTask = repositoryStateOrShared(repositoryID, sharing)

    let status = try await statusTask
    guard status.starts(with: Data("UU ".utf8)) || status.starts(with: Data("AA ".utf8)) else {
      throw GitConflictServiceError.unsupported("Only both-modified and both-added text conflicts are supported. Resolve this conflict with Git or an editor.")
    }
    let index = try await indexTask
    let entries = index.split(separator: 0)
    guard entries.count == 2 || entries.count == 3,
      entries.allSatisfy({ $0.starts(with: Data("100644 ".utf8)) || $0.starts(with: Data("100755 ".utf8)) }),
      entries.contains(where: { String(decoding: $0, as: UTF8.self).contains(" 2\t") }),
      entries.contains(where: { String(decoding: $0, as: UTF8.self).contains(" 3\t") }) else {
      throw GitConflictServiceError.unsupported("Symlink, submodule, rename, and delete conflicts must be resolved with Git or an editor.")
    }
    let attribute = try await attributeTask
    let fields = attribute.split(separator: 0)
    guard fields.count == 3 else { throw GitConflictServiceError.unavailable("Cannot read the conflict marker size.") }
    let value = String(decoding: fields[2], as: UTF8.self)
    let width: Int
    if ["unspecified", "unset", "set"].contains(value) { width = 7 }
    else if let parsed = Int(value), (1...1024).contains(parsed) { width = parsed }
    else { throw GitConflictServiceError.unsupported("This conflict marker size is unsupported. Use a size between 1 and 1024.") }
    let repository = try await repositoryTask
    var operation = Data()
    for output in [repository.absoluteGitDirectory, repository.commonGitDirectory] {
      let raw = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
      let url = URL(fileURLWithPath: raw, relativeTo: URL(fileURLWithPath: repositoryID.root, isDirectory: true)).standardizedFileURL
      operation.append(Data(try GitConflictLocalFile.directoryIdentity(url.path).utf8))
      operation.append(0)
      for marker in ["HEAD", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "ORIG_HEAD",
        "rebase-merge/head-name", "rebase-merge/onto", "rebase-merge/orig-head", "rebase-merge/done",
        "rebase-merge/git-rebase-todo", "rebase-apply/head-name", "rebase-apply/onto",
        "rebase-apply/orig-head", "rebase-apply/next", "sequencer/todo", "sequencer/head"] {
        let markerURL = url.appendingPathComponent(marker)
        operation.append(Data(marker.utf8)); operation.append(0)
        if FileManager.default.fileExists(atPath: markerURL.path) {
          let info = try markerURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
          guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 1_048_576 else {
            throw GitConflictServiceError.unsupported("The Git operation metadata cannot be safely captured.")
          }
          operation.append(1)
          operation.append(try Data(contentsOf: markerURL))
        } else { operation.append(0) }
        operation.append(0)
      }
    }
    operation.append(repository.head)
    return (index, operation, width)
  }

  private func repositoryStateOrShared(_ repositoryID: GitRepositoryID, _ shared: GitConflictRepositoryState?) async throws
    -> GitConflictRepositoryState {
    if let shared { return shared }
    return try await readRepositoryState(repositoryID)
  }

  private func command(_ repository: GitRepositoryID, _ arguments: [String]) async throws -> Data {
    let result = await runner.run(GitCommandRequest(repoRoot: repository.root, repositoryID: repository,
      arguments: arguments, standardInput: .closed, timeout: 15, requestID: GitRequestID(UUID().uuidString),
      stdoutLimit: 8 * 1024 * 1024))
    guard result.succeeded, !result.stdoutTruncated else {
      throw GitConflictServiceError.unavailable("Git could not inspect this conflict. Refresh and try again.")
    }
    return result.stdout
  }
}
