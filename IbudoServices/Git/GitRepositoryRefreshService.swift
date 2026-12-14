import Foundation
import IbudoCore

public final class GitRepositoryRefreshService: @unchecked Sendable {
  private enum OptionalReadResult {
    case success(Data)
    case exitOne
    case failure(GitContractError)
  }
  private typealias BranchRead = (
    snapshot: GitBranchSnapshot, entries: [GitBranchEntry], configuredRemoteNames: [GitRemoteName]
  )
  private struct BranchHeadObservation: Equatable {
    let currentName: String?
    let objectID: String?
  }
  private let repositoryStore: GitRepositoryStore
  private let commandRunner: GitCommandRunning
  private let diagnostics: GitDiagnostics?
  private let timeout: TimeInterval
  private let maxHistoryCount: Int
  private let maxStashCount: Int?
  private let beforeStoreAcceptance: @Sendable () async -> Void

  public init(
    repositoryStore: GitRepositoryStore,
    commandRunner: GitCommandRunning = GitProcessCommandRunner(),
    diagnostics: GitDiagnostics? = nil,
    timeout: TimeInterval = 5,
    maxHistoryCount: Int = GitRepositorySnapshot.recentHistoryLimit,
    maxStashCount: Int? = nil,
    beforeStoreAcceptance: @escaping @Sendable () async -> Void = {}
  ) {
    self.repositoryStore = repositoryStore
    self.commandRunner = commandRunner
    self.diagnostics = diagnostics
    self.timeout = timeout
    self.maxHistoryCount = max(0, maxHistoryCount)
    self.maxStashCount = maxStashCount.map { max(0, $0) }
    self.beforeStoreAcceptance = beforeStoreAcceptance
  }

  public func cachedModel(for repositoryID: GitRepositoryID) async -> GitRepositoryStoreModel? {
    await repositoryStore.model(for: repositoryID)
  }

  public func cachedModel(for repoRoot: String) async -> GitRepositoryStoreModel? {
    await repositoryStore.model(for: commandRunner.repositoryID(forRoot: repoRoot))
  }

  public func refresh(
    request: GitCoalescedRefreshRequest
  ) async -> GitRepositoryRefreshOutcome {
    guard request.acquisition.repositoryID == commandRunner.repositoryID(forRoot: request.acquisition.repositoryID.root),
      commandRunner.boundRepositoryID == nil || commandRunner.boundRepositoryID == request.acquisition.repositoryID,
      request.ownershipLease.claimAcquisitionStart() else {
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
    let repositoryID = commandRunner.repositoryID(forRoot: repoRoot)
    if let boundID = commandRunner.boundRepositoryID, boundID != repositoryID {
      let model = await repositoryStore.model(for: repositoryID)
      return GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: repositoryID.root, repositoryID: repositoryID,
          requestID: GitRequestID(UUID().uuidString), refreshGeneration: 0),
        snapshot: model?.currentSnapshot, model: model,
        error: GitContractError(
          code: .staleResult, repoRoot: repositoryID.root, operationFamily: .refresh,
          diagnosticCode: "git_refresh_repository_mismatch", retrySuitability: .notRetryable,
          message: "The repository does not match this service binding."))
    }
    let orderedSlices = GitRepositoryRefreshSlice.allCases.filter(slices.contains)
    var latestOutcome: GitRepositoryRefreshOutcome?
    var firstFailure: GitRepositoryRefreshOutcome?
    var successfulSlices: Set<GitRepositoryRefreshSlice> = []

    for slice in orderedSlices {
      let sliceSet: Set<GitRepositoryRefreshSlice> = [slice]
      let request = await repositoryStore.beginRefresh(
        repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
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
      let resolved = await resolvingSupersededRefresh(completedOutcome, slice: slice)
      if resolved.error == nil { successfulSlices.insert(slice) }
      let outcome = GitRepositoryRefreshOutcome(
        request: resolved.request, snapshot: resolved.snapshot, model: resolved.model,
        error: resolved.error, executionReceipt: resolved.executionReceipt,
        successfulSlices: successfulSlices)
      latestOutcome = outcome
      if outcome.error != nil, firstFailure == nil {
        firstFailure = outcome
      }
      if outcome.error?.code == .cancelled || (slice == .workingTree && outcome.error != nil) {
        return outcome
      }
    }

    if let firstFailure, let model = await repositoryStore.model(for: commandRunner.repositoryID(forRoot: repoRoot)) {
      return GitRepositoryRefreshOutcome(
        request: firstFailure.request,
        snapshot: model.currentSnapshot,
        model: model,
        error: firstFailure.error,
        successfulSlices: successfulSlices
      )
    }
    if let latestOutcome {
      return latestOutcome
    }

    let request = await repositoryStore.beginRefresh(repositoryID: commandRunner.repositoryID(forRoot: repoRoot), slices: [])
    return await repositoryStore.completeRefresh(
      request: request,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: request.repositoryID,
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
      repositoryID: outcome.request.repositoryID,
      slice: slice,
      afterGeneration: outcome.request.refreshGeneration)
    guard let snapshot,
      let model = await repositoryStore.model(for: outcome.request.repositoryID)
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
    // The slices read independent Git state, so they run together. A failure is reported in slice
    // order, whichever finishes first.
    enum SliceResult: Sendable {
      case branch(Result<BranchRead, GitContractError>)
      case workingTree(Result<GitWorkingTreeSnapshot, GitContractError>)
      case history(Result<[GitHistoryEntry], GitContractError>)
      case stash(Result<[GitStashEntry], GitContractError>)
    }
    let results = await withTaskGroup(of: SliceResult.self) { group in
      if slices.contains(.branch) {
        group.addTask {
          .branch(await self.readBranches(repoRoot: repoRoot, requestID: requestID))
        }
      }
      if slices.contains(.workingTree) {
        group.addTask {
          .workingTree(
            await self.readWorkingTree(repoRoot: repoRoot, requestID: requestID).map(\.workingTree))
        }
      }
      if slices.contains(.history) {
        group.addTask {
          .history(await self.readHistory(repoRoot: repoRoot, requestID: requestID))
        }
      }
      if slices.contains(.stash) {
        group.addTask {
          .stash(await self.readStashes(repoRoot: repoRoot, requestID: requestID))
        }
      }
      var collected: [SliceResult] = []
      for await result in group { collected.append(result) }
      return collected
    }

    var branch = GitBranchSnapshot()
    var branches: [GitBranchEntry] = []
    var configuredRemoteNames: [GitRemoteName] = []
    var workingTree = GitWorkingTreeSnapshot()
    var recentHistory: [GitHistoryEntry] = []
    var stashes: [GitStashEntry] = []
    var failures: [Int: GitContractError] = [:]
    for result in results {
      switch result {
      case .branch(.success(let value)):
        branch = value.snapshot
        branches = value.entries
        configuredRemoteNames = value.configuredRemoteNames
      case .branch(.failure(let error)): failures[0] = error
      case .workingTree(.success(let value)): workingTree = value
      case .workingTree(.failure(let error)): failures[1] = error
      case .history(.success(let value)): recentHistory = value
      case .history(.failure(let error)): failures[2] = error
      case .stash(.success(let value)): stashes = value
      case .stash(.failure(let error)): failures[3] = error
      }
    }
    if let first = failures.min(by: { $0.key < $1.key }) { return .failure(first.value) }

    return .success(
      GitRepositorySnapshot(
        repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
        branch: branch,
        branches: branches,
        configuredRemoteNames: configuredRemoteNames,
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
  ) async -> Result<BranchRead, GitContractError> {
    // One ref listing carries the branches, the current branch and its upstream, so a refresh needs
    // only that, the remote names and the latest commit.
    async let remoteNames = readConfiguredRemoteNames(repoRoot: repoRoot, requestID: requestID)
    async let listing = runRead(
      repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: [
        "for-each-ref", "--format=\(GitParseFormat.branchRefreshForEachRefFormat)",
        "refs/heads", "refs/remotes",
      ],
      environmentOverrides: ["LC_ALL": "C"])
    let configuredRemoteNames: [GitRemoteName]
    switch await remoteNames {
    case .success(let names):
      configuredRemoteNames = names
    case .failure(let error):
      return .failure(error)
    }
    if let result = await readCurrentBranch(
      repoRoot: repoRoot, requestID: requestID, listing: await listing,
      configuredRemoteNames: configuredRemoteNames)
    {
      return result
    }
    // Detached or unborn HEAD, or a listing without upstream config: read the head directly.
    // These reads take no lease, so a checkout can move HEAD between them.
    // The second pass reads the branch it settled on.
    for _ in 0..<2 {
      if let result = await readSettledBranches(
        repoRoot: repoRoot, requestID: requestID, configuredRemoteNames: configuredRemoteNames)
      {
        return result
      }
    }
    return .failure(branchParseFailure(repoRoot: repoRoot, "Current branch identity changed."))
  }

  /// Nil when the listing has no current branch with upstream config to read from.
  private func readCurrentBranch(
    repoRoot: String,
    requestID: GitRequestID,
    listing: Result<Data, GitContractError>,
    configuredRemoteNames: [GitRemoteName]
  ) async -> Result<BranchRead, GitContractError>? {
    let output: Data
    switch listing {
    case .success(let data): output = data
    case .failure(let error): return .failure(error)
    }
    let parsed: GitBranchListing
    switch GitBranchParser.parseBranchListing(
      output, repoRoot: repoRoot, configuredRemoteNames: configuredRemoteNames.map(\.rawValue))
    {
    case .success(let value): parsed = value
    case .failure(let error): return .failure(error)
    }
    guard let configs = parsed.upstreamConfigs,
      let current = parsed.entries.first(where: { $0.isCurrent && $0.kind == .local })
    else { return nil }
    let upstream: GitRemoteSyncUpstream?
    switch await upstreamIdentity(
      repoRoot: repoRoot, requestID: requestID, current: current,
      config: configs[current.fullRefName], entries: parsed.entries)
    {
    case .success(let value): upstream = value
    case .failure(let error): return .failure(error)
    }
    let counts: (ahead: Int, behind: Int)
    switch upstream?.hasTrackingAuthority == true ? current.upstreamTrack : .upToDate {
    case .upToDate, .gone: counts = (0, 0)
    case .ahead(let ahead): counts = (ahead, 0)
    case .behind(let behind): counts = (0, behind)
    case .diverged(let ahead, let behind): counts = (ahead, behind)
    case nil:
      switch await readAheadBehind(repoRoot: repoRoot, requestID: requestID, hasUpstream: true) {
      case .success(let value): counts = value
      case .failure(let error): return .failure(error)
      }
    }
    let latestCommit: GitHistoryEntry?
    switch await readLatestCommit(
      repoRoot: repoRoot, requestID: requestID, objectID: current.objectID.rawValue)
    {
    case .success(let entry): latestCommit = entry
    case .failure(let error): return .failure(error)
    }
    return .success((
      GitBranchSnapshot(
        currentName: current.localName,
        upstreamName: current.upstreamDisplayName,
        upstreamRemoteName: upstream?.remoteName,
        upstreamRemoteFullRef: upstream?.remoteFullRef,
        upstreamTrackingFullRef: upstream?.remoteTrackingFullRef,
        upstreamTrackingObjectID: upstream?.remoteTrackingObjectID,
        aheadCount: counts.ahead,
        behindCount: counts.behind,
        latestCommit: latestCommit),
      parsed.entries, configuredRemoteNames
    ))
  }

  private func upstreamIdentity(
    repoRoot: String,
    requestID: GitRequestID,
    current: GitBranchEntry,
    config: GitBranchUpstreamConfig?,
    entries: [GitBranchEntry]
  ) async -> Result<GitRemoteSyncUpstream?, GitContractError> {
    let tracking = current.upstreamFullRefName ?? ""
    let fields = [tracking, config?.remoteName ?? "", config?.remoteRef ?? ""]
    if fields.allSatisfy(\.isEmpty) { return .success(nil) }
    guard fields.allSatisfy({ !$0.isEmpty }), let trackingRef = try? GitFullRef(tracking),
      let remoteName = try? GitRemoteName(fields[1]), let remoteRef = try? GitFullRef(fields[2])
    else {
      return .failure(
        branchParseFailure(repoRoot: repoRoot, "Current upstream identity is unavailable."))
    }
    if let trackingEntry = entries.first(where: { $0.fullRefName == tracking }) {
      return .success(
        GitRemoteSyncUpstream(
          remoteName: remoteName, remoteFullRef: remoteRef, remoteTrackingFullRef: trackingRef,
          remoteTrackingObjectID: trackingEntry.objectID))
    }
    // The listing leaves out remotes that are no longer configured, so ask Git for the ref.
    switch await runReadAllowingExitOne(
      repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: ["rev-parse", "--verify", "--quiet", tracking])
    {
    case .success(let data):
      let rawValue = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let rawValue, let objectID = try? GitObjectID(rawValue) else {
        return .failure(
          branchParseFailure(repoRoot: repoRoot, "Upstream tracking identity is malformed."))
      }
      return .success(
        GitRemoteSyncUpstream(
          remoteName: remoteName, remoteFullRef: remoteRef, remoteTrackingFullRef: trackingRef,
          remoteTrackingObjectID: objectID))
    case .exitOne:
      return .success(
        GitRemoteSyncUpstream(
          remoteName: remoteName, remoteFullRef: remoteRef, remoteTrackingFullRef: trackingRef,
          remoteTrackingObjectID: nil))
    case .failure(let error):
      return .failure(error)
    }
  }

  /// Nil when HEAD moved while the branches were being read.
  private func readSettledBranches(
    repoRoot: String,
    requestID: GitRequestID,
    configuredRemoteNames: [GitRemoteName]
  ) async -> Result<BranchRead, GitContractError>? {
    let initialHead: BranchHeadObservation
    switch await readBranchHeadObservation(repoRoot: repoRoot, requestID: requestID) {
    case .success(let observation):
      initialHead = observation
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
      ],
      environmentOverrides: ["LC_ALL": "C"]
    )
    switch result {
    case .success(let output):
      let entries: [GitBranchEntry]
      switch GitBranchParser.parseBranches(
        output,
        repoRoot: repoRoot,
        configuredRemoteNames: configuredRemoteNames.map(\.rawValue)
      ) {
      case .success(let parsed):
        entries = parsed
      case .failure(let error):
        return .failure(error)
      }
      switch await readCurrentBranchSnapshot(
        repoRoot: repoRoot, requestID: requestID, entries: entries, head: initialHead
      ) {
      case .success(let snapshot):
        switch await readBranchHeadObservation(repoRoot: repoRoot, requestID: requestID) {
        case .success(let finalHead) where finalHead == initialHead:
          switch await readCurrentBranchName(repoRoot: repoRoot, requestID: requestID) {
          case .success(let validatedFinalName) where validatedFinalName == finalHead.currentName:
            return .success((snapshot, entries, configuredRemoteNames))
          case .success:
            return nil
          case .failure(let error):
            return .failure(error)
          }
        case .success:
          return nil
        case .failure(let error):
          return .failure(error)
        }
      case .failure(let error):
        return .failure(error)
      }
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readConfiguredRemoteNames(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<[GitRemoteName], GitContractError> {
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
      guard output.count <= 65_536 else {
        return .failure(
          branchParseFailure(repoRoot: repoRoot, "Configured remote output exceeds its bound."))
      }
      let rawNames = value.split(whereSeparator: \.isNewline).map(String.init)
      guard rawNames.count <= 1_000, rawNames.allSatisfy({ $0.utf8.count <= 256 }) else {
        return .failure(
          branchParseFailure(repoRoot: repoRoot, "Configured remote names exceed their bounds."))
      }
      return .success(Array(Set(rawNames)).sorted().compactMap { try? GitRemoteName($0) })
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readCurrentBranchSnapshot(
    repoRoot: String,
    requestID: GitRequestID,
    entries: [GitBranchEntry],
    head: BranchHeadObservation
  ) async -> Result<GitBranchSnapshot, GitContractError> {
    let latestCommit: GitHistoryEntry?
    if let objectID = head.objectID {
      switch await readLatestCommit(repoRoot: repoRoot, requestID: requestID, objectID: objectID) {
      case .success(let entry): latestCommit = entry
      case .failure(let error): return .failure(error)
      }
    } else {
      latestCommit = nil
    }
    if let currentName = head.currentName {
      let currentEntry = entries.first { $0.fullRefName == "refs/heads/\(currentName)" }
      let upstream: GitRemoteSyncUpstream?
      switch await readCurrentUpstream(
        repoRoot: repoRoot, requestID: requestID, currentName: currentName,
        expectedObjectID: head.objectID)
      {
      case .success(let value):
        upstream = value
      case .failure(let error):
        return .failure(error)
      }
      let counts = await readAheadBehind(
        repoRoot: repoRoot, requestID: requestID,
        hasUpstream: upstream?.hasTrackingAuthority == true)
      switch counts {
      case .success(let value):
        return .success(
          GitBranchSnapshot(
            currentName: currentName,
            upstreamName: currentEntry?.upstreamDisplayName,
            upstreamRemoteName: upstream?.remoteName,
            upstreamRemoteFullRef: upstream?.remoteFullRef,
            upstreamTrackingFullRef: upstream?.remoteTrackingFullRef,
            upstreamTrackingObjectID: upstream?.remoteTrackingObjectID,
            aheadCount: value.ahead,
            behindCount: value.behind,
            latestCommit: latestCommit
          ))
      case .failure(let error):
        return .failure(error)
      }
    }
    guard let objectID = head.objectID else {
      return .failure(branchParseFailure(repoRoot: repoRoot, "Detached HEAD output is malformed."))
    }
    return .success(GitBranchSnapshot(isDetached: true, detachedHeadOID: objectID, latestCommit: latestCommit))
  }

  private func readCurrentUpstream(
    repoRoot: String,
    requestID: GitRequestID,
    currentName: String,
    expectedObjectID: String?
  ) async -> Result<GitRemoteSyncUpstream?, GitContractError> {
    guard let localRef = try? GitFullRef("refs/heads/\(currentName)") else {
      return .failure(
        branchParseFailure(repoRoot: repoRoot, "Current branch identity is unavailable."))
    }
    guard let expectedObjectID else { return .success(nil) }
    guard let objectID = try? GitObjectID(expectedObjectID) else {
      return .failure(
        branchParseFailure(repoRoot: repoRoot, "Current branch identity is unavailable."))
    }
    let format =
      "%(refname)%00%(objectname)%00%(upstream)%00%(upstream:remotename)%00%(upstream:remoteref)%00"
    switch await runRead(
      repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: ["for-each-ref", "--format=\(format)", localRef.rawValue])
    {
    case .failure(let error):
      return .failure(error)
    case .success(let output):
      guard let parsed = GitRemoteSyncParser.upstream(output),
        parsed.localRef == localRef, parsed.localObjectID == objectID
      else {
        return .failure(
          branchParseFailure(repoRoot: repoRoot, "Current upstream identity is unavailable."))
      }
      guard let remoteName = parsed.remoteName, let remoteRef = parsed.remoteRef,
        let trackingRef = parsed.trackingRef
      else { return .success(nil) }
      switch await runReadAllowingExitOne(
        repoRoot: repoRoot, requestID: requestID, family: .branch,
        arguments: ["rev-parse", "--verify", "--quiet", trackingRef.rawValue])
      {
      case .success(let data):
        let rawValue = String(data: data, encoding: .utf8)?
          .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawValue, let trackingObjectID = try? GitObjectID(rawValue) else {
          return .failure(
            branchParseFailure(repoRoot: repoRoot, "Upstream tracking identity is malformed."))
        }
        return .success(
          GitRemoteSyncUpstream(
            remoteName: remoteName, remoteFullRef: remoteRef,
            remoteTrackingFullRef: trackingRef,
            remoteTrackingObjectID: trackingObjectID))
      case .exitOne:
        return .success(
          GitRemoteSyncUpstream(
            remoteName: remoteName, remoteFullRef: remoteRef,
            remoteTrackingFullRef: trackingRef, remoteTrackingObjectID: nil))
      case .failure(let error):
        return .failure(error)
      }
    }
  }

  private func readBranchHeadObservation(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<BranchHeadObservation, GitContractError> {
    let currentName: String?
    switch await readCurrentBranchName(repoRoot: repoRoot, requestID: requestID) {
    case .success(let value):
      currentName = value
    case .failure(let error):
      return .failure(error)
    }
    let objectResult = await runReadAllowingExitOne(
      repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: ["rev-parse", "--verify", "--quiet", "HEAD"])
    switch objectResult {
    case .success(let output):
      let objectID = String(data: output, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let objectID, (try? GitObjectID(objectID)) != nil else {
        return .failure(branchParseFailure(repoRoot: repoRoot, "HEAD output is malformed."))
      }
      return .success(BranchHeadObservation(currentName: currentName, objectID: objectID))
    case .exitOne where currentName != nil:
      return .success(BranchHeadObservation(currentName: currentName, objectID: nil))
    case .exitOne:
      return .failure(branchParseFailure(repoRoot: repoRoot, "Detached HEAD is unavailable."))
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readCurrentBranchName(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<String?, GitContractError> {
    let symbolic = await runReadAllowingExitOne(
      repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: ["symbolic-ref", "--quiet", "--short", "HEAD"])
    switch symbolic {
    case .success(let output):
      let currentName = String(data: output, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let currentName, !currentName.isEmpty else {
        return .failure(
          branchParseFailure(repoRoot: repoRoot, "Current branch output is malformed."))
      }
      return .success(currentName)
    case .exitOne:
      return .success(nil)
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readAheadBehind(
    repoRoot: String,
    requestID: GitRequestID,
    hasUpstream: Bool
  ) async -> Result<(ahead: Int, behind: Int), GitContractError> {
    guard hasUpstream else { return .success((0, 0)) }
    switch await runRead(
      repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"]
    ) {
    case .success(let output):
      guard let value = String(data: output, encoding: .utf8) else {
        return .failure(branchParseFailure(repoRoot: repoRoot, "Ahead/behind output is malformed."))
      }
      let tokens = value.split(whereSeparator: \.isWhitespace)
      guard tokens.count == 2, let ahead = Int(tokens[0]), let behind = Int(tokens[1]),
        ahead >= 0, behind >= 0
      else {
        return .failure(branchParseFailure(repoRoot: repoRoot, "Ahead/behind output is malformed."))
      }
      return .success((ahead, behind))
    case .failure(let error):
      return .failure(error)
    }
  }

  public func readWorkingTree(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<
    (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot), GitContractError
  > {
    let result = await runBoundedRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .status,
      arguments: [
        "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignored=matching",
      ]
    )
    switch result {
    case .success(let output):
      return GitStatusParser.parseStatus(output.data, repoRoot: repoRoot, truncated: output.truncated)
    case .failure(let error):
      return .failure(error)
    }
  }

  private func readLatestCommit(
    repoRoot: String, requestID: GitRequestID, objectID: String
  ) async -> Result<GitHistoryEntry?, GitContractError> {
    // Pin metadata to the same HEAD whose branch identity is validated before publication.
    switch await runRead(repoRoot: repoRoot, requestID: requestID, family: .branch,
      arguments: ["log", "-z", "--max-count=1", "--date=iso-strict",
        "--format=\(GitParseFormat.latestCommitPrettyFormat)", objectID, "--"]) {
    case .success(let output):
      return GitHistoryParser.parseHistory(output, repoRoot: repoRoot, maximumCount: 1, includesBody: true).map { $0.first }
    case .failure(let error): return .failure(error)
    }
  }

  /// HEAD's recent commits (the history slice's read), without touching the repository store.
  /// Local and remote-tracking branches (`for-each-ref`), for the branch scope's ref picker.
  public func branches(
    repoRoot: String, requestID: GitRequestID
  ) async -> Result<[GitBranchEntry], GitContractError> {
    await readBranches(repoRoot: repoRoot, requestID: requestID).map(\.entries)
  }

  public func recentHistory(
    repoRoot: String, requestID: GitRequestID
  ) async -> Result<[GitHistoryEntry], GitContractError> {
    await readHistory(repoRoot: repoRoot, requestID: requestID)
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
      ] + (maxStashCount.map { ["--max-count=\($0)"] } ?? [])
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
    arguments: [String],
    environmentOverrides: [String: String] = [:]
  ) async -> Result<Data, GitContractError> {
    await runBoundedRead(
      repoRoot: repoRoot, requestID: requestID, family: family, arguments: arguments,
      environmentOverrides: environmentOverrides
    ).map { $0.data }
  }

  private func runBoundedRead(
    repoRoot: String,
    requestID: GitRequestID,
    family: GitOperationFamily,
    arguments: [String],
    environmentOverrides: [String: String] = [:]
  ) async -> Result<(data: Data, truncated: Bool), GitContractError> {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: arguments,
        environmentOverrides: environmentOverrides,
        timeout: timeout,
        requestID: requestID
      )
    )
    guard result.succeeded else {
      if Self.isEmptyHistoryFailure(result, family: family) {
        return .success((Data(), false))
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
    return .success((result.stdout, result.stdoutTruncated))
  }

  private func runReadAllowingExitOne(
    repoRoot: String,
    requestID: GitRequestID,
    family: GitOperationFamily,
    arguments: [String]
  ) async -> OptionalReadResult {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot), arguments: arguments, timeout: timeout, requestID: requestID))
    if result.succeeded { return .success(result.stdout) }
    if result.exitCode == 1, !result.outcomeUncertain, !result.timedOut, !result.cancelled { return .exitOne }
    return .failure(commandError(result, repoRoot: repoRoot, family: family))
  }

  private func branchParseFailure(repoRoot: String, _ message: String) -> GitContractError {
    GitErrorClassifier.parseFailure(
      repoRoot: repoRoot,
      operationFamily: .branch,
      diagnosticCode: "git_branch_parse_failed",
      message: message)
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
      endpoint: commandRunner.boundRepositoryID?.endpoint ?? .local,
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
    let model = await repositoryStore.model(for: request.acquisition.repositoryID)
    return GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: repoRoot, repositoryID: request.acquisition.repositoryID,
        requestID: GitRequestID(UUID().uuidString),
        refreshGeneration: request.acquisition.generation
      ),
      snapshot: model?.currentSnapshot,
      model: model,
      error: Self.cancelledError(repoRoot: repoRoot)
    )
  }

}
