import Foundation
import IbudoCore

public final class GitRepositoryRefreshService: @unchecked Sendable {
  private let repositoryStore: GitRepositoryStore
  private let commandRunner: GitCommandRunning
  private let diagnostics: GitDiagnostics?
  private let timeout: TimeInterval
  private let maxHistoryCount: Int
  private let maxStashCount: Int
  private let beforeStoreAcceptance: @Sendable () async -> Void

  public init(
    repositoryStore: GitRepositoryStore,
    commandRunner: GitCommandRunning = GitProcessCommandRunner(),
    diagnostics: GitDiagnostics? = nil,
    timeout: TimeInterval = 5,
    maxHistoryCount: Int = 50,
    maxStashCount: Int = 20,
    beforeStoreAcceptance: @escaping @Sendable () async -> Void = {}
  ) {
    self.repositoryStore = repositoryStore
    self.commandRunner = commandRunner
    self.diagnostics = diagnostics
    self.timeout = timeout
    self.maxHistoryCount = max(0, maxHistoryCount)
    self.maxStashCount = max(0, maxStashCount)
    self.beforeStoreAcceptance = beforeStoreAcceptance
  }

  public func cachedModel(for repoRoot: String) async -> GitRepositoryStoreModel? {
    await repositoryStore.model(for: repoRoot)
  }

  public func refresh(
    request: GitCoalescedRefreshRequest
  ) async -> GitRepositoryRefreshOutcome {
    guard request.ownershipLease.claimAcquisitionStart() else {
      return await rejectedOutcome(for: request)
    }
    let operationID =
      request.effect.operationIDs.count == 1
      ? request.effect.operationIDs.first : nil
    return await refresh(
      repoRoot: request.acquisition.repositoryID.root,
      slices: request.requestedSlices,
      operationID: operationID,
      ownershipLease: request.ownershipLease
    )
  }

  public func refresh(
    repoRoot: String,
    slices: Set<GitRepositoryRefreshSlice> = Set(GitRepositoryRefreshSlice.allCases),
    operationID: GitOperationID? = nil,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    panelMode: String? = nil,
    diffSource: String? = nil,
    ownershipLease: GitRefreshOwnershipLease? = nil
  ) async -> GitRepositoryRefreshOutcome {
    let orderedSlices = GitRepositoryRefreshSlice.allCases.filter(slices.contains)
    var latestOutcome: GitRepositoryRefreshOutcome?
    var firstFailure: GitRepositoryRefreshOutcome?

    for slice in orderedSlices {
      let sliceSet: Set<GitRepositoryRefreshSlice> = [slice]
      let request = await repositoryStore.beginRefresh(
        repoRoot: repoRoot,
        slices: sliceSet,
        operationID: slice == .workingTree ? operationID : nil,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        panelMode: panelMode,
        diffSource: diffSource
      )
      var result = await readSnapshot(
        repoRoot: request.repoRoot,
        requestID: request.requestID,
        slices: sliceSet
      )
      if Task.isCancelled {
        result = .failure(Self.cancelledError(repoRoot: request.repoRoot))
      }
      await beforeStoreAcceptance()
      let completedOutcome = await repositoryStore.completeRefresh(
        request: request,
        result: result,
        slices: sliceSet,
        ownershipLease: ownershipLease
      )
      let outcome = await resolvingSupersededRefresh(completedOutcome, slice: slice)
      latestOutcome = outcome
      if outcome.error != nil, firstFailure == nil {
        firstFailure = outcome
      }
      if slice == .workingTree, outcome.error != nil {
        return outcome
      }
    }

    if let firstFailure, let model = await repositoryStore.model(for: repoRoot) {
      return GitRepositoryRefreshOutcome(
        request: firstFailure.request,
        snapshot: model.currentSnapshot,
        model: model,
        error: firstFailure.error
      )
    }
    if let latestOutcome {
      return latestOutcome
    }

    let request = await repositoryStore.beginRefresh(repoRoot: repoRoot, slices: [])
    return await repositoryStore.completeRefresh(
      request: request,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: request.repoRoot),
          displayName: URL(fileURLWithPath: request.repoRoot).lastPathComponent,
          availability: GitRepositoryAvailability(state: .available)
        )
      ),
      slices: []
    )
  }

  private func resolvingSupersededRefresh(
    _ outcome: GitRepositoryRefreshOutcome,
    slice: GitRepositoryRefreshSlice
  ) async -> GitRepositoryRefreshOutcome {
    guard outcome.error?.code == .staleResult else { return outcome }
    let snapshot = await repositoryStore.successfulSnapshotAfterSupersededRefresh(
      repoRoot: outcome.request.repoRoot,
      slice: slice,
      afterGeneration: outcome.request.refreshGeneration)
    guard let snapshot,
      let model = await repositoryStore.model(for: outcome.request.repoRoot)
    else { return outcome }
    return GitRepositoryRefreshOutcome(
      request: outcome.request,
      snapshot: snapshot,
      model: model,
      error: nil)
  }

  private func readSnapshot(
    repoRoot: String,
    requestID: GitRequestID,
    slices: Set<GitRepositoryRefreshSlice>
  ) async -> Result<GitRepositorySnapshot, GitContractError> {
    var branch = GitBranchSnapshot()
    var branches: [GitBranchEntry] = []
    var workingTree = GitWorkingTreeSnapshot()
    var recentHistory: [GitHistoryEntry] = []
    var stashes: [GitStashEntry] = []

    if slices.contains(.branch) {
      switch await readBranches(repoRoot: repoRoot, requestID: requestID) {
      case .success(let entries):
        branches = entries
      case .failure(let error):
        return .failure(error)
      }
    }

    if slices.contains(.workingTree) {
      switch await readWorkingTree(repoRoot: repoRoot, requestID: requestID) {
      case .success(let snapshot):
        branch = snapshot.branch
        workingTree = snapshot.workingTree
      case .failure(let error):
        return .failure(error)
      }
    }

    if slices.contains(.history) {
      switch await readHistory(repoRoot: repoRoot, requestID: requestID) {
      case .success(let entries):
        recentHistory = entries
      case .failure(let error):
        return .failure(error)
      }
    }

    if slices.contains(.stash) {
      switch await readStashes(repoRoot: repoRoot, requestID: requestID) {
      case .success(let entries):
        stashes = entries
      case .failure(let error):
        return .failure(error)
      }
    }

    return .success(
      GitRepositorySnapshot(
        repositoryID: GitRepositoryID(root: repoRoot),
        displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
        branch: branch,
        branches: branches,
        workingTree: workingTree,
        recentHistory: recentHistory,
        stashes: stashes,
        availability: GitRepositoryAvailability(state: .available)
      )
    )
  }

  private func readBranches(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<[GitBranchEntry], GitContractError> {
    let configuredRemoteNames: [String]
    switch await readConfiguredRemoteNames(repoRoot: repoRoot, requestID: requestID) {
    case .success(let names):
      configuredRemoteNames = names
    case .failure(let error):
      return .failure(error)
    }
    let result = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .branch,
      arguments: [
        "for-each-ref",
        "--format=\(GitParseFormat.branchForEachRefFormat)",
        "refs/heads",
        "refs/remotes",
      ]
    )
    switch result {
    case .success(let output):
      return GitBranchParser.parseBranches(
        output,
        repoRoot: repoRoot,
        configuredRemoteNames: configuredRemoteNames
      )
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readConfiguredRemoteNames(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<[String], GitContractError> {
    switch await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .branch,
      arguments: ["remote"]
    ) {
    case .success(let output):
      guard let value = String(data: output, encoding: .utf8) else {
        return .failure(
          GitErrorClassifier.parseFailure(
            repoRoot: repoRoot,
            operationFamily: .branch,
            diagnosticCode: "git_branch_parse_failed",
            message: "Configured remote output is malformed."
          )
        )
      }
      return .success(value.split(whereSeparator: \.isNewline).map(String.init))
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readWorkingTree(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<
    (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot), GitContractError
  > {
    let result = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .status,
      arguments: [
        "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignored=matching",
      ]
    )
    switch result {
    case .success(let output):
      return GitStatusParser.parseStatus(output, repoRoot: repoRoot)
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readHistory(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<[GitHistoryEntry], GitContractError> {
    let result = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .history,
      arguments: [
        "log",
        "-z",
        "--max-count=\(maxHistoryCount)",
        "--date=iso-strict",
        "--format=\(GitParseFormat.historyPrettyFormat)",
      ]
    )
    switch result {
    case .success(let output):
      return GitHistoryParser.parseHistory(
        output,
        repoRoot: repoRoot,
        maximumCount: maxHistoryCount
      )
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readStashes(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<[GitStashEntry], GitContractError> {
    let result = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .stash,
      arguments: [
        "stash",
        "list",
        "-z",
        "--format=\(GitParseFormat.stashPrettyFormat)",
        "--max-count=\(maxStashCount)",
      ]
    )
    switch result {
    case .success(let output):
      return GitStashParser.parseStash(
        output,
        repoRoot: repoRoot,
        maximumCount: maxStashCount
      )
    case .failure(let error):
      return .failure(error)
    }
  }

  private func runRead(
    repoRoot: String,
    requestID: GitRequestID,
    family: GitOperationFamily,
    arguments: [String]
  ) async -> Result<Data, GitContractError> {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot,
        arguments: arguments,
        timeout: timeout,
        requestID: requestID
      )
    )
    guard result.succeeded else {
      if Self.isEmptyHistoryFailure(result, family: family) {
        return .success(Data())
      }
      let error = commandError(result, repoRoot: repoRoot, family: family)
      diagnostics?.recordCommandFailure(error)
      return .failure(error)
    }
    if result.stdoutTruncated, family == .branch || family == .history || family == .stash {
      return .failure(
        GitErrorClassifier.parseFailure(
          repoRoot: repoRoot,
          operationFamily: family,
          diagnosticCode: "git_\(family.rawValue)_output_truncated",
          message: "Git \(family.rawValue) output exceeded its bound.",
          redactedCommandSummary: result.commandSummary
        )
      )
    }
    return .success(result.stdout)
  }

  private func commandError(
    _ result: GitCommandResult,
    repoRoot: String,
    family: GitOperationFamily
  ) -> GitContractError {
    if result.cancelled {
      return GitContractError(
        code: .cancelled,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_\(family.rawValue)_cancelled",
        retrySuitability: .retryable,
        message: "Git \(family.rawValue) read was cancelled.",
        redactedCommandSummary: result.commandSummary
      )
    }

    if result.timedOut {
      return GitContractError(
        code: .timeout,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_\(family.rawValue)_timeout",
        retrySuitability: .retryable,
        message: "Git \(family.rawValue) read timed out.",
        redactedCommandSummary: result.commandSummary
      )
    }

    if result.exitCode == 127 {
      return GitContractError(
        code: .gitUnavailable,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_unavailable",
        retrySuitability: .retryAfterUserAction,
        message: "Local Git executable is unavailable.",
        redactedCommandSummary: result.commandSummary
      )
    }

    return GitErrorClassifier.readFailure(
      repoRoot: repoRoot,
      operationFamily: family,
      result: result
    )
  }

  private static func isEmptyHistoryFailure(
    _ result: GitCommandResult,
    family: GitOperationFamily
  ) -> Bool {
    guard family == .history,
      result.exitCode == 128,
      result.timedOut == false,
      result.cancelled == false
    else {
      return false
    }

    let stderr = result.stderrPreview.lowercased()
    return stderr.contains("does not have any commits yet")
      || stderr.contains("bad default revision 'head'")
  }

  private static func cancelledError(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .cancelled,
      repoRoot: repoRoot,
      operationFamily: .refresh,
      diagnosticCode: "git_refresh_cancelled",
      retrySuitability: .retryable,
      message: "Git repository refresh was cancelled."
    )
  }

  private func rejectedOutcome(
    for request: GitCoalescedRefreshRequest
  ) async -> GitRepositoryRefreshOutcome {
    let repoRoot = request.acquisition.repositoryID.root
    let model = await repositoryStore.model(for: repoRoot)
    return GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: repoRoot,
        requestID: GitRequestID(UUID().uuidString),
        refreshGeneration: request.acquisition.generation
      ),
      snapshot: model?.currentSnapshot,
      model: model,
      error: Self.cancelledError(repoRoot: repoRoot)
    )
  }

}
