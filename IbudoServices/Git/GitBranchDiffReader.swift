import Foundation
import IbudoCore

/// Reads the branch diff's patch and untracked files through one repository's runner and files,
/// so it works the same locally, over SSH and in forwarded workspaces.
struct GitBranchDiffReader: Sendable {
  struct Output {
    var patch: Data
    var untracked: [DiffFile]
    var resolution: GitBranchDiffResolution
  }

  let runner: any GitCommandRunning
  let files: any GitRepositoryFiles
  let timeout: TimeInterval
  let patchLimit: Int

  func read(
    refs: GitBranchScopeRefs, direct: Bool, repositoryID: GitRepositoryID, requestID: GitRequestID,
    generation: Int, contextLines: Int? = nil, pathspecs: [String] = []
  ) async throws -> Output {
    for ref in [refs.base, refs.against].compactMap({ $0 }) where !Self.isValidRef(ref) {
      throw GitCapturedDiffError.objectUnavailable
    }
    let comparison = GitBranchComparisonService(runner: runner, timeout: timeout)
    let against: GitComparisonRef?
    if let ref = refs.against {
      against = GitComparisonRef(displayName: GitBranchScopeRefs.displayName(ref), fullRefName: ref)
    } else {
      against = try await mapped { try await comparison.automaticAgainstRef(repositoryID: repositoryID) }
    }
    let baseSide = refs.base ?? "HEAD"
    let current = try await currentBranch(repositoryID, requestID)
    // Direct compares committed snapshots only.
    let includesWorkingTree = !direct && (refs.base == nil || refs.base == current)
    func output(_ outcome: GitBranchDiffResolution.Outcome, patch: Data = Data(), untracked: [DiffFile] = []) -> Output {
      Output(
        patch: patch, untracked: untracked,
        resolution: GitBranchDiffResolution(
          against: against?.displayName, outcome: outcome, includesWorkingTree: includesWorkingTree,
          currentBranch: current))
    }
    guard let against else { return output(.noAgainstRef) }
    if direct {
      return output(.compared, patch: try await diff(Self.directArguments(
      against: against.fullRefName, base: baseSide, contextLines: contextLines, pathspecs: pathspecs), repositoryID, requestID))
    }
    let mergeBase = try await mapped {
      try await comparison.mergeBase(repositoryID: repositoryID, against.fullRefName, baseSide)
    }
    guard case .commit(let objectID) = mergeBase else { return output(.noCommonHistory) }
    let arguments = Self.mergeBaseArguments(
      mergeBase: objectID.rawValue, base: includesWorkingTree ? nil : baseSide, contextLines: contextLines,
      pathspecs: pathspecs)
    let patch = try await diff(arguments, repositoryID, requestID)
    let untracked = includesWorkingTree
      ? try await untrackedFiles(repositoryID, requestID, generation: generation, pathspecs: pathspecs) : []
    return output(.compared, patch: patch, untracked: untracked)
  }

  /// `git diff <mb> --` reads the working tree (staged and unstaged); `git diff <mb> <base> --` a commit.
  static func mergeBaseArguments(
    mergeBase: String, base: String?, contextLines: Int? = nil, pathspecs: [String] = []
  ) -> [String] {
    GitCapturedDiffService.patchArguments(
      base: mergeBase, target: base, contextLines: contextLines, pathspecs: pathspecs)
  }

  static func directArguments(
    against: String, base: String, contextLines: Int? = nil, pathspecs: [String] = []
  ) -> [String] {
    GitCapturedDiffService.patchArguments(
      base: against, target: base, contextLines: contextLines, pathspecs: pathspecs)
  }

  static func isValidRef(_ ref: String) -> Bool {
    (ref == "HEAD" || ref.hasPrefix("refs/")) && !ref.contains("..") && ref.count <= 1_024
      && !ref.contains(where: { $0.isWhitespace || $0 == "\0" })
  }

  private func currentBranch(_ repositoryID: GitRepositoryID, _ requestID: GitRequestID) async throws -> String? {
    let result = try await run(["symbolic-ref", "--quiet", "HEAD"], repositoryID, requestID, stdoutLimit: 2_048)
    // Exit 1: detached HEAD.
    if result.exitCode == 1, result.didStart { return nil }
    guard result.succeeded else { throw GitCapturedDiffError.commandFailure }
    return String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func diff(_ arguments: [String], _ repositoryID: GitRepositoryID, _ requestID: GitRequestID) async throws -> Data {
    let result = try await run(arguments, repositoryID, requestID, stdoutLimit: patchLimit)
    if result.stdoutTruncated { throw GitCapturedDiffError.outputBound }
    guard result.succeeded else { throw GitCapturedDiffError.commandFailure }
    return result.stdout
  }

  /// Untracked files are not in `git diff`; the Uncommitted scope reads them from disk the same way.
  /// Paths narrow the listing to themselves.
  private func untrackedFiles(
    _ repositoryID: GitRepositoryID, _ requestID: GitRequestID, generation: Int, pathspecs: [String]
  ) async throws -> [DiffFile] {
    let arguments = pathspecs.isEmpty
      ? ["ls-files", "--others", "--exclude-standard", "-z"]
      : ["--literal-pathspecs", "ls-files", "--others", "--exclude-standard", "-z", "--"] + pathspecs
    let result = try await run(arguments, repositoryID, requestID, stdoutLimit: 1_048_576)
    if result.stdoutTruncated { throw GitCapturedDiffError.outputBound }
    guard result.succeeded else { throw GitCapturedDiffError.commandFailure }
    let paths = result.stdout.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }
    let loader = GitUntrackedDiffLoader(files: files)
    var loaded: [DiffFile] = []
    for (index, path) in paths.enumerated() {
      do {
        // The uncommitted sidebar's preview bounds: a large untracked file is never read in full.
        loaded.append(try await loader.load(
          repositoryID: repositoryID, path: path, generation: generation, fileIndex: index,
          byteLimit: 2 * 1_024 * 1_024, lineLimit: 10_000))
      } catch { throw GitCapturedDiffError.cancelled }
    }
    return loaded
  }

  private func run(
    _ arguments: [String], _ repositoryID: GitRepositoryID, _ requestID: GitRequestID, stdoutLimit: Int
  ) async throws -> GitCommandResult {
    guard !Task.isCancelled else { throw GitCapturedDiffError.cancelled }
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: repositoryID.root, repositoryID: repositoryID, arguments: arguments,
        timeout: timeout, requestID: requestID, stdoutLimit: stdoutLimit, stderrLimit: 65_536))
    if Task.isCancelled || result.cancelled { throw GitCapturedDiffError.cancelled }
    if result.timedOut { throw GitCapturedDiffError.timeout }
    if result.exitCode == 127 { throw GitCapturedDiffError.gitUnavailable }
    return result
  }

  private func mapped<T>(_ body: () async throws -> T) async throws -> T {
    do { return try await body() }
    catch is CancellationError { throw GitCapturedDiffError.cancelled }
    catch GitBranchComparisonError.timedOut { throw GitCapturedDiffError.timeout }
    catch let error as GitCapturedDiffError { throw error }
    catch { throw GitCapturedDiffError.commandFailure }
  }
}
