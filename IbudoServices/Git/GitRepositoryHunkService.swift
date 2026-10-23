import Foundation
import IbudoCore

extension GitRepositoryMutationService {
  /// Applies one captured text hunk to the index; the working tree is never written.
  public func applyHunk(repoRoot: String, file: DiffFile, hunk: DiffHunk,
    operationID: GitOperationID, requestID: GitRequestID, anchorLine: DiffLine? = nil) async throws -> GitOperationCompletion {
    let family: GitOperationFamily = file.lane == .staged ? .unstage : .stage
    let root = try validatedRepoRoot(repoRoot, family: family)
    let repositoryID = commandRunner.repositoryID(forRoot: root)
    let executor = GitHunkExecutor(runner: commandRunner, repositoryID: repositoryID,
      requestID: requestID, timeout: timeout, family: family)
    guard RepositoryRelativePath(rawValue: file.displayPath) != nil,
      file.oldDisplayPath.map({ RepositoryRelativePath(rawValue: $0) != nil }) ?? true,
      file.lane == .staged || file.lane == .unstaged,
      !file.isBinary, file.fallback == nil, file.hunks?.contains(hunk) == true else {
      throw executor.changed()
    }
    let request = GitOperationRequest(operationID: operationID, family: family,
      repoRoot: root, repositoryID: repositoryID, requestID: requestID, retrySuitability: .notRetryable)
    return try await operationQueue.enqueue(request) { _ in
      let patch = try await executor.patch(file: file, hunk: hunk, anchorLine: anchorLine)
      let result = await executor.run(["apply", "--cached", "--whitespace=nowarn"]
        + (patch.reverse ? ["--reverse"] : []) + ["-"], input: .data(patch.data))
      guard result.succeeded else {
        let error = Self.commandError(result, repoRoot: root, family: family)
        return GitOperationCompletion(refreshDomains: [.status], commandStartedDisposition: .failed(error),
          commandStartObserved: result.didStart, outcomeUncertain: result.outcomeUncertain)
      }
      return GitOperationCompletion(refreshDomains: [.status], commandStartedDisposition: .succeeded,
        commandStartObserved: result.didStart)
    }
  }
}

private struct GitHunkExecutor: Sendable {
  let runner: any GitCommandRunning
  let repositoryID: GitRepositoryID
  let requestID: GitRequestID
  let timeout: TimeInterval
  let family: GitOperationFamily

  func run(_ arguments: [String], input: GitProcessStandardInput = .closed) async -> GitCommandResult {
    await runner.run(GitCommandRequest(repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: arguments, standardInput: input, timeout: timeout, requestID: requestID))
  }

  func patch(file: DiffFile, hunk: DiffHunk, anchorLine: DiffLine?) async throws -> (data: Data, reverse: Bool) {
    let paths = [file.oldDisplayPath, file.displayPath].compactMap { $0 }.map { ":(literal)" + $0 }
    let result = await run(["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--full-index",
      "--find-renames", "--find-copies-harder", "--unified=3", "--src-prefix=a/", "--dst-prefix=b/"]
      + (file.lane == .staged ? ["--cached"] : []) + ["--"] + paths)
    guard result.succeeded else {
      throw GitRepositoryMutationService.commandError(result, repoRoot: repositoryID.root, family: family)
    }
    guard !result.stdoutTruncated, let source = String(data: result.stdout, encoding: .utf8) else { throw changed() }
    let sections = source.components(separatedBy: "\ndiff --git ").enumerated().map { $0.offset == 0 ? $0.element : "diff --git " + $0.element }
    for section in sections {
      let parsed = GitUnifiedPatchParser().parse(Data(section.utf8), lane: file.lane!, generation: 0,
        renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0))
      guard let current = parsed.files.first, current.displayPath == file.displayPath,
        current.oldDisplayPath == file.oldDisplayPath, current.status == file.status,
        current.fallback == nil, let hunks = current.hunks,
        let index = hunks.firstIndex(where: { Self.sameHunk($0, hunk) }) else { continue }
      let lines = section.components(separatedBy: "\n")
      let starts = lines.indices.filter { lines[$0].hasPrefix("@@ ") }
      guard starts.count == hunks.count else { throw changed() }
      let header = Array(lines.prefix(starts[0]))
      // Symlink and submodule changes must use the file-level action.
      let modes = header.filter { $0.hasPrefix("index ") || $0.hasPrefix("new file mode ")
        || $0.hasPrefix("deleted file mode ") || $0.hasPrefix("old mode ") || $0.hasPrefix("new mode ") }
        .compactMap { $0.split(separator: " ").last }
      guard !modes.contains("120000"), !modes.contains("160000") else { throw changed() }
      if let anchorLine {
        guard let selection = DiffHunkSelection(hunk: hunk, anchorLine: anchorLine) else { throw changed() }
        let allChanges = hunk.lines.indices.filter {
          hunk.lines[$0].kind == .addition || hunk.lines[$0].kind == .deletion
        }
        if selection.indices.count != allChanges.count {
          return (GitPartialHunkPatch.make(file: file, hunk: hunks[index], selectedIndices: selection.indices), false)
        }
      }
      let end = index + 1 < starts.count ? starts[index + 1] : lines.count
      var body = Array(lines[starts[index]..<end])
      while body.last == "" { body.removeLast() }
      let patchHeader: [String]
      if current.status == .added || current.status == .deleted {
        guard hunks.count == 1 else { throw changed() }
        patchHeader = header
      } else {
        // Content-only operations retain the index's rename and executable-bit metadata.
        let old = Self.quoted("a/" + file.displayPath)
        let new = Self.quoted("b/" + file.displayPath)
        patchHeader = ["diff --git \(old) \(new)", "--- \(old)", "+++ \(new)"]
      }
      return (Data((patchHeader + body).joined(separator: "\n").appending("\n").utf8), file.lane == .staged)
    }
    throw changed()
  }

  static func sameHunk(_ lhs: DiffHunk, _ rhs: DiffHunk) -> Bool {
    lhs.oldRange == rhs.oldRange && lhs.newRange == rhs.newRange && lhs.lines.count == rhs.lines.count
      && zip(lhs.lines, rhs.lines).allSatisfy {
        $0.kind == $1.kind && $0.oldLineNumber == $1.oldLineNumber
          && $0.newLineNumber == $1.newLineNumber && $0.content == $1.content
      }
  }

  private static func quoted(_ path: String) -> String {
    "\"" + path.utf8.map { byte in
      if byte < 32 || byte >= 127 || byte == 34 || byte == 92 { return String(format: "\\%03o", Int(byte)) }
      return String(UnicodeScalar(byte))
    }.joined() + "\""
  }

  func changed() -> GitContractError {
    GitRepositoryMutationService.contractError(repoRoot: repositoryID.root, family: family,
      diagnosticCode: "git_hunk_changed", message: "This hunk changed or cannot be staged separately. Refresh the diff and try again.")
  }
}
