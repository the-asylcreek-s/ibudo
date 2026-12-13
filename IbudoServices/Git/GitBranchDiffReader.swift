import Foundation
import IbudoCore

/// Reads the branch diff's patch and untracked files through one repository's runner and files,
/// so it works the same locally, over SSH and in forwarded workspaces.
struct GitBranchDiffReader: Sendable {
  struct Output {
    var patch: Data
    /// Set instead of `patch` when the whole patch is over the bound.
    var listed: [DiffFile] = []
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
    func output(
      _ outcome: GitBranchDiffResolution.Outcome, patch: (Data, [DiffFile]) = (Data(), []), untracked: [DiffFile] = []
    ) -> Output {
      Output(
        patch: patch.0, listed: patch.1, untracked: untracked,
        resolution: GitBranchDiffResolution(
          against: against?.displayName, outcome: outcome, includesWorkingTree: includesWorkingTree,
          currentBranch: current))
    }
    guard let against else { return output(.noAgainstRef) }
    // A whole patch over the bound falls back to a listing; a path-scoped read keeps the error.
    func patch(base: String, target: String?) async throws -> (Data, [DiffFile]) {
      do {
        return (try await diff(GitCapturedDiffService.patchArguments(
          base: base, target: target, contextLines: contextLines, pathspecs: pathspecs), repositoryID, requestID), [])
      } catch GitCapturedDiffError.outputBound where pathspecs.isEmpty {
        return (Data(), try await listFiles(base: base, target: target, repositoryID, requestID, generation: generation))
      }
    }
    if direct {
      return output(.compared, patch: try await patch(base: against.fullRefName, target: baseSide))
    }
    let mergeBase = try await mapped {
      try await comparison.mergeBase(repositoryID: repositoryID, against.fullRefName, baseSide)
    }
    guard case .commit(let objectID) = mergeBase else { return output(.noCommonHistory) }
    // `git diff <mb> --` reads the working tree (staged and unstaged); `git diff <mb> <base> --` a commit.
    let read = try await patch(base: objectID.rawValue, target: includesWorkingTree ? nil : baseSide)
    let untracked = includesWorkingTree
      ? try await untrackedFiles(repositoryID, requestID, generation: generation, pathspecs: pathspecs) : []
    return output(.compared, patch: read, untracked: untracked)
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

  private func listFiles(
    base: String, target: String?, _ repositoryID: GitRepositoryID, _ requestID: GitRequestID, generation: Int
  ) async throws -> [DiffFile] {
    let output = try await diff(GitCapturedDiffListing.arguments(base: base, target: target), repositoryID, requestID)
    return try GitCapturedDiffListing.files(output, generation: generation)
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
    do {
      return try await boundedOrderedMap(Array(paths.enumerated()), limit: 4) { index, path in
        // The uncommitted sidebar's preview bounds: a large untracked file is never read in full.
        try await loader.load(
          repositoryID: repositoryID, path: path, generation: generation, fileIndex: index,
          byteLimit: 2 * 1_024 * 1_024, lineLimit: 10_000)
      }
    } catch is CancellationError {
      throw GitCapturedDiffError.cancelled
    } catch GitWorkingTreeDiffError.cancelled {
      throw GitCapturedDiffError.cancelled
    } catch {
      throw GitCapturedDiffError.commandFailure
    }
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
