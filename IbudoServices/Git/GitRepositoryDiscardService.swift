import Foundation
import IbudoCore

extension GitRepositoryMutationService {
  public func discardFiles(repoRoot: String, files: [GitChangedFile],
    operationID: GitOperationID, requestID: GitRequestID? = nil,
    repositoryFiles: (any GitRepositoryFiles)? = nil) async throws -> GitOperationCompletion {
    let root = try validatedRepoRoot(repoRoot, family: .discard)
    guard !files.isEmpty, files.allSatisfy({ $0.canDiscardChanges && $0.hasUnstagedChanges }) else {
      throw Self.contractError(repoRoot: root, family: .discard, diagnosticCode: "git_discard_unsupported",
        message: "Revert requires files without conflicts. Folders and nested repositories cannot be reverted here.")
    }
    let requestID = requestID ?? GitRequestID(operationID.rawValue)
    let repositoryID = commandRunner.repositoryID(forRoot: root)
    let request = GitOperationRequest(operationID: operationID, family: .discard,
      repoRoot: root, repositoryID: repositoryID, requestID: requestID, retrySuitability: .notRetryable)
    let repositoryFiles = repositoryFiles ?? GitLocalRepositoryFiles(commandRunner: commandRunner)
    let executor = GitDiscardExecutor(runner: commandRunner, repositoryID: repositoryID,
      requestID: requestID, timeout: timeout)
    return try await operationQueue.enqueue(request) { _ in
      var mutationStarted = false
      do {
        let current = try await executor.status()
        guard files.allSatisfy({ selected in
          current.files.contains { GitDiscardExecutor.sameSelection($0, selected) }
        }) else {
          throw executor.failure("Git status changed. Refresh and confirm Revert again.")
        }
        let paths = Set(files.map(\.path))
        guard !current.submodules.contains(where: paths.contains) else {
          throw executor.failure("Revert inside the submodule's own repository instead.")
        }
        // A staged rename must restore only its current index path; its old path is unrelated to unstaged edits.
        let latest = try await executor.status(noRenames: true).files
        // Restore can remove directory obstructions, including ignored contents that status omits.
        // Selected files share parents, so each distinct parent is checked once, shallowest first.
        var parents: Set<String> = []
        for path in paths {
          let components = path.split(separator: "/")
          for count in 1..<components.count { parents.insert(components.prefix(count).joined(separator: "/")) }
        }
        let orderedParents = parents.sorted { ($0.count(where: { $0 == "/" }), $0) < ($1.count(where: { $0 == "/" }), $1) }
        for parent in orderedParents {
          let info = try await repositoryFiles.stat(repositoryID: repositoryID, path: parent)
          guard info.kind == .directory || info.kind == .missing else {
            throw executor.failure("A selected file has a symlink or obstructed parent directory. Restore that directory before reverting.")
          }
        }
        for path in paths.sorted() {
          let info = try await repositoryFiles.stat(repositoryID: repositoryID, path: path)
          guard info.kind == .regular || info.kind == .symlink || info.kind == .missing else {
            throw executor.failure("A selected file is now a directory or cannot be inspected. Move its contents before reverting it.")
          }
        }
        let remaining = latest.filter { paths.contains($0.path) }
        let tracked = remaining.filter { $0.status != .untracked && $0.hasUnstagedChanges }.map(\.path)
        let untracked = remaining.filter { $0.status == .untracked }.map(\.path)
        for arguments in [
          tracked.isEmpty ? [] : ["--literal-pathspecs", "restore", "--worktree", "--"] + tracked,
          untracked.isEmpty ? [] : ["--literal-pathspecs", "clean", "-f", "--"] + untracked,
        ] where !arguments.isEmpty {
          let result = await executor.run(arguments)
          mutationStarted = mutationStarted || result.didStart || result.outcomeUncertain
          try executor.check(result)
        }
        return GitOperationCompletion(refreshDomains: [.status], commandStartedDisposition: .succeeded,
          commandStartObserved: mutationStarted)
      } catch {
        guard mutationStarted else { throw error }
        let failure = error as? GitContractError ?? executor.failure("Revert failed. Refresh Git status before retrying.")
        return GitOperationCompletion(refreshDomains: [.status], commandStartedDisposition: .failed(failure),
          commandStartObserved: true, outcomeUncertain: failure.diagnosticCode == "git_outcome_uncertain")
      }
    }
  }
}

private struct GitDiscardExecutor: Sendable {
  let runner: any GitCommandRunning
  let repositoryID: GitRepositoryID
  let requestID: GitRequestID
  let timeout: TimeInterval

  func run(_ arguments: [String]) async -> GitCommandResult {
    await runner.run(GitCommandRequest(repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: arguments, standardInput: .closed, timeout: timeout, requestID: requestID))
  }

  func check(_ result: GitCommandResult) throws {
    guard result.succeeded else {
      throw GitRepositoryMutationService.commandError(result, repoRoot: repositoryID.root, family: .discard)
    }
  }

  func status(noRenames: Bool = false) async throws -> (files: [GitChangedFile], submodules: Set<String>) {
    let result = await run(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignored=matching"] + (noRenames ? ["--no-renames"] : []))
    try check(result)
    guard !result.stdoutTruncated else { throw failure("Git status exceeds the safe Revert limit.") }
    let parsed = try GitStatusParser.parseStatus(result.stdout, repoRoot: repositoryID.root).get()
    let records = String(decoding: result.stdout, as: UTF8.self).split(separator: "\0")
    let submodules = Set(records.compactMap { record -> String? in
      let fields = record.split(separator: " ", maxSplits: record.hasPrefix("2 ") ? 9 : 8)
      guard fields.count >= 9, fields.first == "1" || fields.first == "2",
        fields[2].hasPrefix("S") else { return nil }
      return String(fields.last!)
    })
    return (parsed.workingTree.changedFiles, submodules)
  }

  static func sameSelection(_ current: GitChangedFile, _ selected: GitChangedFile) -> Bool {
    current.path == selected.path && current.oldPath == selected.oldPath
      && current.stagedState == selected.stagedState && current.unstagedState == selected.unstagedState
      && current.status == selected.status && current.canDiscardChanges
  }

  func failure(_ message: String) -> GitContractError {
    GitRepositoryMutationService.contractError(repoRoot: repositoryID.root, family: .discard,
      diagnosticCode: "git_discard_selection_changed", message: message)
  }
}
