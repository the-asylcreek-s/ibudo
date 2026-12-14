import Foundation
import IbudoCore

public struct GitHubRepositoryReadToken: Equatable, Sendable {
  fileprivate enum Query: Equatable, Sendable {
    case metadata
    case current(GitHubCurrentBranchQueryIdentity)
    case list(GitHubPullRequestListQuery)
  }

  fileprivate let binding: GitHubRepositoryBinding
  fileprivate let bindingEpoch: Int
  fileprivate let projectionGeneration: Int
  fileprivate let query: Query
}

public enum GitHubListCacheDecision: Equatable, Sendable {
  case fresh
  case inFlight
  case refresh(GitHubRepositoryReadToken)
  case rejected
}

public enum GitHubListRefreshStart: Equatable, Sendable {
  case started(GitHubRepositoryReadToken)
  case inFlight
  case rejected
}

public actor GitHubRepositoryStore {
  private struct State {
    var model: GitHubRepositoryModel
    var bindingEpoch: Int
  }

  private enum CacheDecision: Equatable {
    case fresh
    case refresh
    case rejected
  }

  private struct Acquisition {
    let listQuery: GitHubPullRequestListQuery
    let metadataToken: GitHubRepositoryReadToken
    let currentToken: GitHubRepositoryReadToken
    let listToken: GitHubRepositoryReadToken
  }

  private var states: [GitRepositoryID: State] = [:]
  private var activeAcquisitions: [Int: Int] = [:]
  private var nextBindingEpoch = 0
  private var persistenceTail: Task<Void, Never>?
  private var cacheExpirations: [GitHubRepositoryID: UUID] = [:]
  private let readers: GitHubRepositoryReaders?
  private let persistence: GitHubPersistenceAdapter?

  public init(
    readers: GitHubRepositoryReaders? = nil,
    persistence: GitHubPersistenceAdapter? = nil
  ) {
    self.readers = readers
    self.persistence = persistence
  }

  public var configuredCacheTTL: TimeInterval? { persistence?.cacheTTL }

  public func restoreBinding(
    localRepositoryID: GitRepositoryID, contextGeneration: Int
  ) async -> GitHubRepositoryBinding? {
    guard let persistence,
      let repositoryID = try? await persistence.loadBinding(localRepositoryID),
      let binding = try? GitHubRepositoryBinding(
        localRepositoryID: localRepositoryID, repositoryID: repositoryID,
        contextGeneration: contextGeneration)
    else { return nil }
    bind(binding)
    return binding
  }

  public func persistBinding(_ binding: GitHubRepositoryBinding) async {
    guard let persistence else { return }
    try? await persistence.saveBinding(binding.localRepositoryID, binding.repositoryID)
  }

  public func restoreCurrentQuery(
    localRepositoryID: GitRepositoryID
  ) async -> GitHubPersistedCurrentQuery? {
    guard let persistence else { return nil }
    return try? await persistence.loadCurrentQuery(localRepositoryID)
  }

  public func persistCurrentQuery(
    _ current: GitHubPersistedCurrentQuery, localRepositoryID: GitRepositoryID
  ) async {
    guard let persistence else { return }
    try? await persistence.saveCurrentQuery(localRepositoryID, current)
  }

  public func bind(_ binding: GitHubRepositoryBinding) {
    if let state = states[binding.localRepositoryID], state.model.binding == binding { return }
    nextBindingEpoch += 1
    states[binding.localRepositoryID] = State(
      model: GitHubRepositoryModel(
        binding: binding, selectedList: .initial, metadata: GitHubProjection(),
        current: GitHubProjection(), lists: [:], checks: [:]),
      bindingEpoch: nextBindingEpoch)
  }

  public func selectFilter(
    _ filter: GitHubPullRequestFilter, for localRepositoryID: GitRepositoryID
  ) {
    guard let selectedList = states[localRepositoryID]?.model.selectedList else { return }
    _ = selectList(
      GitHubPullRequestListSelection(
        filter: filter, currentBranch: selectedList.currentBranch),
      for: localRepositoryID)
  }

  @discardableResult
  public func selectList(
    _ selection: GitHubPullRequestListSelection, for localRepositoryID: GitRepositoryID
  ) -> Bool {
    guard var state = states[localRepositoryID] else { return false }
    guard state.model.selectedList != selection else { return false }
    state.model = model(state.model, selectedList: selection)
    states[localRepositoryID] = state
    return true
  }

  public func detach(localRepositoryID: GitRepositoryID) {
    states.removeValue(forKey: localRepositoryID)
  }

  public func model(for localRepositoryID: GitRepositoryID) -> GitHubRepositoryModel? {
    states[localRepositoryID]?.model
  }

  public func beginMetadataRead(binding: GitHubRepositoryBinding) -> GitHubRepositoryReadToken? {
    beginMetadataRead(binding: binding, refreshing: true)
  }

  private func beginMetadataRead(
    binding: GitHubRepositoryBinding, refreshing: Bool
  ) -> GitHubRepositoryReadToken? {
    guard var state = acceptedState(binding),
      refreshing || activeAcquisitions[state.bindingEpoch] == nil,
      refreshing || state.model.metadata.refreshState != .pending
    else { return nil }
    let projection = state.model.metadata.beginning(refreshing: refreshing)
    state.model = model(state.model, metadata: projection)
    states[binding.localRepositoryID] = state
    return token(state, projection.generation, .metadata)
  }

  public func beginCurrentRead(
    binding: GitHubRepositoryBinding, query: GitHubCurrentBranchQueryIdentity
  ) -> GitHubRepositoryReadToken? {
    beginCurrentRead(binding: binding, query: query, refreshing: true)
  }

  private func beginCurrentRead(
    binding: GitHubRepositoryBinding, query: GitHubCurrentBranchQueryIdentity, refreshing: Bool
  ) -> GitHubRepositoryReadToken? {
    guard query.repositoryID == binding.repositoryID,
      var state = acceptedState(binding),
      refreshing || activeAcquisitions[state.bindingEpoch] == nil,
      refreshing || state.model.current.refreshState != .pending
    else { return nil }
    let projection = state.model.current.beginning(refreshing: refreshing)
    state.model = model(state.model, current: projection)
    states[binding.localRepositoryID] = state
    return token(state, projection.generation, .current(query))
  }

  public func beginListRead(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery
  ) -> GitHubRepositoryReadToken? {
    beginListRead(binding: binding, query: query, refreshing: true)
  }

  private func beginListRead(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery, refreshing: Bool
  ) -> GitHubRepositoryReadToken? {
    guard query.repositoryID == binding.repositoryID,
      var state = acceptedState(binding),
      refreshing || activeAcquisitions[state.bindingEpoch] == nil,
      refreshing || state.model.lists[query.selection]?.refreshState != .pending
    else { return nil }
    var lists = state.model.lists
    let projection = (lists[query.selection] ?? GitHubProjection()).beginning(
      refreshing: refreshing)
    lists[query.selection] = projection
    state.model = model(state.model, lists: lists)
    states[binding.localRepositoryID] = state
    return token(state, projection.generation, .list(query))
  }

  public func acceptMetadata(
    _ metadata: GitHubRepositoryMetadata, for token: GitHubRepositoryReadToken,
    source: GitHubProjectionSource
  ) -> Bool {
    guard metadata.repositoryID == token.binding.repositoryID,
      var state = matchingState(token, query: .metadata),
      state.model.metadata.generation == token.projectionGeneration
    else { return false }
    state.model = model(
      state.model,
      metadata: state.model.metadata.accepting(metadata, source: source))
    states[token.binding.localRepositoryID] = state
    return true
  }

  public func acceptCurrent(
    _ value: GitHubPullRequestSummary?, for token: GitHubRepositoryReadToken,
    source: GitHubProjectionSource
  ) -> Bool {
    guard case .current(let query) = token.query,
      value?.id.repositoryID == nil || value?.id.repositoryID == query.repositoryID,
      var state = matchingState(token, query: token.query),
      state.model.current.generation == token.projectionGeneration
    else { return false }
    state.model = model(
      state.model,
      current: state.model.current.accepting(value, source: source))
    states[token.binding.localRepositoryID] = state
    return true
  }

  public func acceptList(
    _ value: [GitHubPullRequestSummary], for token: GitHubRepositoryReadToken,
    source: GitHubProjectionSource
  ) -> Bool {
    guard case .list(let query) = token.query,
      value.allSatisfy({ $0.id.repositoryID == query.repositoryID }),
      var state = matchingState(token, query: token.query),
      state.model.lists[query.selection]?.generation == token.projectionGeneration
    else { return false }
    var lists = state.model.lists
    lists[query.selection] = lists[query.selection]?.accepting(value, source: source)
    state.model = model(state.model, lists: lists)
    states[token.binding.localRepositoryID] = state
    return true
  }

  public func projectCache(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity?
  ) async -> Bool {
    guard let state = acceptedState(binding) else { return false }
    if activeAcquisitions[state.bindingEpoch] != nil { return true }
    guard
      let listQuery = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: state.model.selectedList,
        generation: currentQuery?.generation ?? binding.contextGeneration)
    else { return false }
    let metadataToken = beginMetadataRead(binding: binding, refreshing: false)
    let listToken = beginListRead(binding: binding, query: listQuery, refreshing: false)
    let currentToken = currentQuery.flatMap {
      beginCurrentRead(binding: binding, query: $0, refreshing: false)
    }
    var metadata = CacheDecision.fresh
    var list = CacheDecision.fresh
    var current = CacheDecision.fresh
    if let metadataToken {
      metadata = await projectCachedMetadata(binding: binding, token: metadataToken)
    }
    if let listToken {
      list = await projectCachedList(binding: binding, query: listQuery, token: listToken)
    }
    if let currentQuery, let currentToken {
      current = await projectCachedCurrent(
        binding: binding, query: currentQuery, token: currentToken)
    }
    return metadata != .rejected && current != .rejected && list != .rejected
  }

  public func sync(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.sync(binding: binding, currentQuery: currentQuery)
      }
    }
    guard let acquisition = beginAcquisition(binding: binding, currentQuery: currentQuery) else {
      return false
    }
    let epoch = acquisition.metadataToken.bindingEpoch
    activeAcquisitions[epoch, default: 0] += 1
    defer {
      activeAcquisitions[epoch] = activeAcquisitions[epoch].flatMap { $0 > 1 ? $0 - 1 : nil }
    }
    let metadataCache = await projectCachedMetadata(
      binding: binding, token: acquisition.metadataToken)
    let currentCache = await projectCachedCurrent(
      binding: binding, query: currentQuery, token: acquisition.currentToken)
    let listCache = await projectCachedList(
      binding: binding, query: acquisition.listQuery, token: acquisition.listToken)
    guard metadataCache != .rejected, currentCache != .rejected, listCache != .rejected else {
      return false
    }
    // The three reads are independent; their network waits overlap.
    async let metadata = acquireMetadata(
      binding: binding, token: acquisition.metadataToken, forceRuntime: true,
      projectCache: false)
    async let current = acquireCurrent(
      binding: binding, query: currentQuery, token: acquisition.currentToken,
      forceRuntime: true, projectCache: false)
    async let list = acquireList(
      binding: binding, query: acquisition.listQuery, token: acquisition.listToken,
      forceRuntime: true, projectCache: false)
    let (metadataAccepted, currentAccepted, listAccepted) = await (metadata, current, list)
    guard metadataAccepted && currentAccepted && listAccepted else { return false }
    _ = await acquireChecks(binding: binding, ids: openPullRequestIDs(binding: binding))
    return true
  }

  public func syncCurrentAndList(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.syncCurrentAndList(binding: binding, currentQuery: currentQuery)
      }
    }
    guard let selection = acceptedState(binding)?.model.selectedList,
      let listQuery = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: currentQuery.generation),
      let currentToken = beginCurrentRead(binding: binding, query: currentQuery),
      let listToken = beginListRead(binding: binding, query: listQuery)
    else { return false }
    let epoch = currentToken.bindingEpoch
    activeAcquisitions[epoch, default: 0] += 1
    defer {
      activeAcquisitions[epoch] = activeAcquisitions[epoch].flatMap { $0 > 1 ? $0 - 1 : nil }
    }
    let currentCache = await projectCachedCurrent(
      binding: binding, query: currentQuery, token: currentToken)
    let listCache = await projectCachedList(
      binding: binding, query: listQuery, token: listToken)
    async let current = currentCache == .rejected ? false : acquireCurrent(
      binding: binding, query: currentQuery, token: currentToken,
      forceRuntime: true, projectCache: false)
    async let list = listCache == .rejected ? false : acquireList(
      binding: binding, query: listQuery, token: listToken,
      forceRuntime: true, projectCache: false)
    let (currentAccepted, listAccepted) = await (current, list)
    guard currentAccepted && listAccepted else { return false }
    _ = await acquireChecks(binding: binding, ids: openPullRequestIDs(binding: binding))
    return true
  }

  public func refreshAfterAppliedCreate(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity
  ) async -> Bool {
    await sync(binding: binding, currentQuery: currentQuery)
  }

  public func acquireMetadata(binding: GitHubRepositoryBinding) async -> Bool {
    guard let token = beginMetadataRead(binding: binding) else { return false }
    return await acquireMetadata(binding: binding, token: token)
  }

  public func refreshMetadata(binding: GitHubRepositoryBinding) async -> Bool {
    guard let token = beginMetadataRead(binding: binding) else { return false }
    return await acquireMetadata(
      binding: binding, token: token,
      forceRuntime: true, projectCache: false)
  }

  private func acquireMetadata(
    binding: GitHubRepositoryBinding, token: GitHubRepositoryReadToken,
    forceRuntime: Bool = false, projectCache: Bool = true
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.acquireMetadata(binding: binding, token: token, forceRuntime: forceRuntime, projectCache: projectCache)
      }
    }
    let epoch = token.bindingEpoch
    activeAcquisitions[epoch, default: 0] += 1
    defer {
      activeAcquisitions[epoch] = activeAcquisitions[epoch].flatMap { $0 > 1 ? $0 - 1 : nil }
    }
    if projectCache {
      switch await projectCachedMetadata(binding: binding, token: token) {
      case .fresh:
        if !forceRuntime { return true }
      case .rejected:
        return false
      case .refresh:
        break
      }
    }
    guard let readers else { return false }
    do {
      let value = try await readers.metadata(binding)
      guard acceptMetadata(value, for: token, source: .runtime) else { return false }
      if let persistence {
        await persistAccepted(token) {
          try await persistence.saveRepository(binding.localRepositoryID, value)
        }
      }
      return true
    } catch {
      failMetadata(failureClass(error), for: token)
      return false
    }
  }

  public func acquireCurrent(
    binding: GitHubRepositoryBinding, query: GitHubCurrentBranchQueryIdentity
  ) async -> Bool {
    guard let token = beginCurrentRead(binding: binding, query: query) else { return false }
    let accepted = await acquireCurrent(binding: binding, query: query, token: token)
    guard accepted else { return false }
    let current = acceptedState(binding)?.model.current.value.flatMap { $0 }
    let ids = current?.state == .open ? current.map { [$0.id] } ?? [] : []
    _ = await acquireChecks(binding: binding, ids: ids)
    return true
  }

  public func refreshCurrent(
    binding: GitHubRepositoryBinding, query: GitHubCurrentBranchQueryIdentity,
    skipIfPending: Bool = false
  ) async -> Bool {
    guard !skipIfPending || acceptedState(binding)?.model.current.refreshState != .pending,
      let token = beginCurrentRead(binding: binding, query: query)
    else { return false }
    return await acquireCurrent(
      binding: binding, query: query, token: token,
      forceRuntime: true, projectCache: false)
  }

  private func acquireCurrent(
    binding: GitHubRepositoryBinding, query: GitHubCurrentBranchQueryIdentity,
    token: GitHubRepositoryReadToken, forceRuntime: Bool = false,
    projectCache: Bool = true
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.acquireCurrent(binding: binding, query: query, token: token, forceRuntime: forceRuntime, projectCache: projectCache)
      }
    }
    let epoch = token.bindingEpoch
    activeAcquisitions[epoch, default: 0] += 1
    defer {
      activeAcquisitions[epoch] = activeAcquisitions[epoch].flatMap { $0 > 1 ? $0 - 1 : nil }
    }
    if projectCache {
      switch await projectCachedCurrent(binding: binding, query: query, token: token) {
      case .fresh:
        if !forceRuntime { return true }
      case .rejected:
        return false
      case .refresh:
        break
      }
    }
    guard let readers else { return false }
    do {
      let value = try await readers.current(query)
      guard acceptCurrent(value, for: token, source: .runtime) else { return false }
      if let persistence {
        await persistAccepted(token) {
          try await persistence.saveCurrent(binding.localRepositoryID, query, value)
        }
      }
      return true
    } catch {
      failCurrent(failureClass(error), for: token)
      return false
    }
  }

  public func acquireList(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery
  ) async -> Bool {
    guard let token = beginListRead(binding: binding, query: query) else { return false }
    return await acquireList(binding: binding, query: query, token: token)
  }

  public func projectListCache(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery
  ) async -> GitHubListCacheDecision {
    if acceptedState(binding)?.model.lists[query.selection]?.refreshState == .pending {
      return .inFlight
    }
    guard let token = beginListRead(binding: binding, query: query) else { return .rejected }
    switch await projectCachedList(binding: binding, query: query, token: token) {
    case .fresh: return .fresh
    case .refresh:
      guard markListPending(for: token) else { return .rejected }
      return .refresh(token)
    case .rejected: return .rejected
    }
  }

  public func beginListRefresh(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery
  ) -> GitHubListRefreshStart {
    guard let state = acceptedState(binding), query.repositoryID == binding.repositoryID else {
      return .rejected
    }
    if state.model.lists[query.selection]?.refreshState == .pending {
      return .inFlight
    }
    guard let token = beginListRead(binding: binding, query: query) else { return .rejected }
    return .started(token)
  }

  public func refreshList(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery
  ) async -> Bool {
    switch beginListRefresh(binding: binding, query: query) {
    case .started(let token):
      return await refreshList(binding: binding, query: query, token: token)
    case .inFlight:
      return true
    case .rejected:
      return false
    }
  }

  public func refreshList(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery,
    token: GitHubRepositoryReadToken
  ) async -> Bool {
    guard case .list(let tokenQuery) = token.query, tokenQuery == query,
      matchingState(token, query: token.query)?.model.lists[query.selection]?.generation
        == token.projectionGeneration
    else { return false }
    return await acquireList(
      binding: binding, query: query, token: token,
      forceRuntime: true, projectCache: false)
  }

  public func refreshOpenChecks(
    binding: GitHubRepositoryBinding, selection: GitHubPullRequestListSelection,
    includingCurrent: Bool = false
  ) async -> Bool {
    guard let state = acceptedState(binding), state.model.selectedList == selection else {
      return false
    }
    let ids = includingCurrent ? openPullRequestIDs(binding: binding)
      : (state.model.lists[selection]?.value ?? []).filter { $0.state == .open }.map(\.id)
    return await acquireChecks(binding: binding, ids: ids)
  }

  /// Swaps a pull request read straight from GitHub in for the held one with its id, in the
  /// current slice and every list. Freshness and refresh state stay as they were, so a full
  /// refresh can follow later. Returns false when no accepted projection holds the pull request.
  public func replacePullRequest(
    _ summary: GitHubPullRequestSummary, binding: GitHubRepositoryBinding
  ) -> Bool {
    guard var state = acceptedState(binding) else { return false }
    var replaced = false
    var current = state.model.current
    if let held = current.value, held?.id == summary.id {
      current = current.replacingValue(summary)
      replaced = true
    }
    var lists = state.model.lists
    for (selection, projection) in state.model.lists {
      guard let rows = projection.value, rows.contains(where: { $0.id == summary.id }) else {
        continue
      }
      lists[selection] = projection.replacingValue(rows.map { $0.id == summary.id ? summary : $0 })
      replaced = true
    }
    guard replaced else { return false }
    state.model = model(state.model, current: current, lists: lists)
    states[binding.localRepositoryID] = state
    return true
  }

  private func markListPending(for token: GitHubRepositoryReadToken) -> Bool {
    guard case .list(let query) = token.query,
      var state = matchingState(token, query: token.query),
      let projection = state.model.lists[query.selection],
      projection.generation == token.projectionGeneration
    else { return false }
    var lists = state.model.lists
    lists[query.selection] = projection.pending()
    state.model = model(state.model, lists: lists)
    states[token.binding.localRepositoryID] = state
    return true
  }

  private func acquireList(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery,
    token: GitHubRepositoryReadToken, forceRuntime: Bool = false,
    projectCache: Bool = true
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.acquireList(binding: binding, query: query, token: token, forceRuntime: forceRuntime, projectCache: projectCache)
      }
    }
    let epoch = token.bindingEpoch
    activeAcquisitions[epoch, default: 0] += 1
    defer {
      activeAcquisitions[epoch] = activeAcquisitions[epoch].flatMap { $0 > 1 ? $0 - 1 : nil }
    }
    if projectCache {
      switch await projectCachedList(binding: binding, query: query, token: token) {
      case .fresh:
        if !forceRuntime { return true }
      case .rejected:
        return false
      case .refresh:
        break
      }
    }
    guard let readers, markListPending(for: token) else { return false }
    do {
      let value = try await readers.list(query)
      guard acceptList(value, for: token, source: .runtime) else { return false }
      if let persistence {
        await persistAccepted(token) {
          try await persistence.saveList(binding.localRepositoryID, query, value)
        }
      }
      return true
    } catch {
      failList(failureClass(error), for: token)
      return false
    }
  }

  public func failCurrent(_ error: GitHubFailureClass, for token: GitHubRepositoryReadToken) {
    guard case .current = token.query, var state = matchingState(token, query: token.query),
      state.model.current.generation == token.projectionGeneration
    else { return }
    state.model = model(state.model, current: state.model.current.failing(error))
    states[token.binding.localRepositoryID] = state
  }

  public func failMetadata(_ error: GitHubFailureClass, for token: GitHubRepositoryReadToken) {
    guard var state = matchingState(token, query: .metadata),
      state.model.metadata.generation == token.projectionGeneration
    else { return }
    state.model = model(state.model, metadata: state.model.metadata.failing(error))
    states[token.binding.localRepositoryID] = state
  }

  public func failList(_ error: GitHubFailureClass, for token: GitHubRepositoryReadToken) {
    guard case .list(let query) = token.query,
      var state = matchingState(token, query: token.query),
      state.model.lists[query.selection]?.generation == token.projectionGeneration
    else { return }
    var lists = state.model.lists
    lists[query.selection] = lists[query.selection]?.failing(error)
    state.model = model(state.model, lists: lists)
    states[token.binding.localRepositoryID] = state
  }

  public func invalidateMutationProjections(
    binding: GitHubRepositoryBinding, pullRequestID: GitHubPullRequestID?
  ) async {
    let repositoryID = binding.repositoryID
    for (checkout, var state) in states where state.model.binding.repositoryID == repositoryID {
      let lists = state.model.lists.mapValues { list in
        GitHubProjection(
          value: pullRequestID.flatMap { id in list.value?.filter { $0.id != id } },
          generation: list.generation + 1, source: list.source)
      }
      var checks = state.model.checks
      if let pullRequestID, let check = checks[pullRequestID] {
        checks[pullRequestID] = GitHubProjection(generation: check.generation + 1)
      }
      state.model = model(
        state.model, current: GitHubProjection(generation: state.model.current.generation + 1),
        lists: lists, checks: checks)
      states[checkout] = state
    }

    guard let persistence else { return }
    let expiration = UUID()
    cacheExpirations[repositoryID] = expiration
    let previous = persistenceTail
    let task = Task {
      await previous?.value
      // Keep bypassing disk for this repository if eviction fails.
      guard (try? await persistence.expirePullRequests(repositoryID)) != nil else { return }
      if cacheExpirations[repositoryID] == expiration {
        cacheExpirations[repositoryID] = nil
      }
    }
    persistenceTail = task
    await task.value
  }

  public func invalidateCurrent(localRepositoryID: GitRepositoryID) {
    guard var state = states[localRepositoryID] else { return }
    state.model = model(
      state.model,
      current: GitHubProjection(generation: state.model.current.generation + 1))
    states[localRepositoryID] = state
  }

  public func acceptNoCurrent(binding: GitHubRepositoryBinding) {
    guard var state = acceptedState(binding) else { return }
    state.model = model(
      state.model,
      current: GitHubProjection<GitHubPullRequestSummary?>(
        value: .some(nil), generation: state.model.current.generation + 1,
        freshness: .fresh, refreshState: .accepted, source: .runtime))
    states[binding.localRepositoryID] = state
  }

  private func acceptedState(_ binding: GitHubRepositoryBinding) -> State? {
    guard let state = states[binding.localRepositoryID], state.model.binding == binding else {
      return nil
    }
    return state
  }

  private func matchingState(
    _ token: GitHubRepositoryReadToken, query: GitHubRepositoryReadToken.Query
  ) -> State? {
    guard let state = acceptedState(token.binding), state.bindingEpoch == token.bindingEpoch,
      token.query == query
    else { return nil }
    return state
  }

  private func token(
    _ state: State, _ generation: Int, _ query: GitHubRepositoryReadToken.Query
  ) -> GitHubRepositoryReadToken {
    GitHubRepositoryReadToken(
      binding: state.model.binding, bindingEpoch: state.bindingEpoch,
      projectionGeneration: generation, query: query)
  }

  private func beginAcquisition(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity
  ) -> Acquisition? {
    guard currentQuery.repositoryID == binding.repositoryID,
      let selection = acceptedState(binding)?.model.selectedList,
      let listQuery = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: currentQuery.generation),
      let metadataToken = beginMetadataRead(binding: binding),
      let currentToken = beginCurrentRead(binding: binding, query: currentQuery),
      let listToken = beginListRead(binding: binding, query: listQuery)
    else { return nil }
    return Acquisition(
      listQuery: listQuery, metadataToken: metadataToken, currentToken: currentToken,
      listToken: listToken)
  }

  private func projectCachedMetadata(
    binding: GitHubRepositoryBinding, token: GitHubRepositoryReadToken
  ) async -> CacheDecision {
    guard let persistence else { return .refresh }
    let cached: GitHubCachedProjection<GitHubRepositoryMetadata>?
    do {
      cached = try await persistence.loadRepository(
        binding.localRepositoryID, binding.repositoryID)
    } catch {
      return .refresh
    }
    guard let cached else { return .refresh }
    guard acceptMetadata(cached.value, for: token, source: .cache(cached.freshness)) else {
      return .rejected
    }
    return cached.freshness == .fresh ? .fresh : .refresh
  }

  private func projectCachedCurrent(
    binding: GitHubRepositoryBinding, query: GitHubCurrentBranchQueryIdentity,
    token: GitHubRepositoryReadToken
  ) async -> CacheDecision {
    guard let persistence, cacheExpirations[binding.repositoryID] == nil else { return .refresh }
    let cached: GitHubCachedProjection<GitHubPullRequestSummary?>?
    do {
      cached = try await persistence.loadCurrent(binding.localRepositoryID, query)
    } catch {
      return .refresh
    }
    guard let cached else { return .refresh }
    guard acceptCurrent(cached.value, for: token, source: .cache(cached.freshness)) else {
      return .rejected
    }
    return cached.freshness == .fresh ? .fresh : .refresh
  }

  private func projectCachedList(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery,
    token: GitHubRepositoryReadToken
  ) async -> CacheDecision {
    guard let persistence, cacheExpirations[binding.repositoryID] == nil else { return .refresh }
    let cached: GitHubCachedProjection<[GitHubPullRequestSummary]>?
    do {
      cached = try await persistence.loadList(binding.localRepositoryID, query)
    } catch {
      return .refresh
    }
    guard let cached else { return .refresh }
    guard acceptList(cached.value, for: token, source: .cache(cached.freshness)) else {
      return .rejected
    }
    return cached.freshness == .fresh ? .fresh : .refresh
  }

  private func failureClass(_ error: Error) -> GitHubFailureClass {
    guard let error = error as? GitHubServiceError else { return .malformedOutput }
    switch error {
    case .unsupportedNetworkConfiguration: return .unsupportedNetworkConfiguration
    case .environmentUnavailable: return .environmentUnavailable
    case .executableMissing: return .executableMissing
    case .repositoryUnresolved: return .repositoryUnresolved
    case .repositoryAmbiguous: return .repositoryAmbiguous
    case .authenticationRequired: return .authenticationRequired
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    default: return .malformedOutput
    }
  }

  private func persistAccepted(
    _ token: GitHubRepositoryReadToken,
    operation: @escaping @Sendable () async throws -> Void
  ) async {
    guard isAcceptedRuntimeToken(token) else { return }
    let previous = persistenceTail
    let task = Task {
      await previous?.value
      try? await operation()
    }
    persistenceTail = task
    await task.value
  }

  private func isAcceptedRuntimeToken(_ token: GitHubRepositoryReadToken) -> Bool {
    guard let state = matchingState(token, query: token.query),
      state.model.metadata.value?.repositoryID == state.model.binding.repositoryID,
      state.model.metadata.freshness == .fresh,
      state.model.metadata.refreshState == .accepted,
      state.model.metadata.lastError == nil,
      state.model.metadata.source == .runtime
    else { return false }
    switch token.query {
    case .metadata:
      return state.model.metadata.generation == token.projectionGeneration
        && state.model.metadata.freshness == .fresh
        && state.model.metadata.refreshState == .accepted
        && state.model.metadata.source == .runtime
    case .current:
      return state.model.current.generation == token.projectionGeneration
        && state.model.current.freshness == .fresh
        && state.model.current.refreshState == .accepted
        && state.model.current.source == .runtime
    case .list(let query):
      return state.model.lists[query.selection]?.generation == token.projectionGeneration
        && state.model.lists[query.selection]?.freshness == .fresh
        && state.model.lists[query.selection]?.refreshState == .accepted
        && state.model.lists[query.selection]?.source == .runtime
    }
  }

  private func model(
    _ existing: GitHubRepositoryModel,
    selectedList: GitHubPullRequestListSelection? = nil,
    metadata: GitHubProjection<GitHubRepositoryMetadata>? = nil,
    current: GitHubProjection<GitHubPullRequestSummary?>? = nil,
    lists:
      [GitHubPullRequestListSelection: GitHubProjection<[GitHubPullRequestSummary]>]? = nil,
    checks: [GitHubPullRequestID: GitHubProjection<GitHubCheckSummary>]? = nil
  ) -> GitHubRepositoryModel {
    GitHubRepositoryModel(
      binding: existing.binding, selectedList: selectedList ?? existing.selectedList,
      metadata: metadata ?? existing.metadata,
      current: current ?? existing.current, lists: lists ?? existing.lists,
      checks: checks ?? existing.checks)
  }

  private func acceptedSummaries(binding: GitHubRepositoryBinding) -> [GitHubPullRequestSummary] {
    guard let model = acceptedState(binding)?.model else { return [] }
    var values = model.current.value.flatMap { $0 }.map { [$0] } ?? []
    values.append(contentsOf: model.lists[model.selectedList]?.value ?? [])
    return Array(values.reduce(into: [:]) { $0[$1.id] = $1 }.values)
  }

  private func openPullRequestIDs(binding: GitHubRepositoryBinding) -> [GitHubPullRequestID] {
    acceptedSummaries(binding: binding)
      .filter { $0.state == .open }
      .map(\.id)
  }

  private func acquireChecks(
    binding: GitHubRepositoryBinding, ids: [GitHubPullRequestID]
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.acquireChecks(binding: binding, ids: ids)
      }
    }
    guard let readers, readers.checks != nil || readers.checksBatch != nil else { return true }
    let unique = Set(ids)
    guard !unique.isEmpty else { return true }
    var generations: [GitHubPullRequestID: Int] = [:]
    if var state = acceptedState(binding) {
      var checks = state.model.checks
      for id in unique {
        let projection = (checks[id] ?? GitHubProjection()).beginning()
        checks[id] = projection
        generations[id] = projection.generation
      }
      state.model = model(state.model, checks: checks)
      states[binding.localRepositoryID] = state
    }
    guard generations.count == unique.count else { return false }
    if let batch = readers.checksBatch {
      let results = await batch(Array(unique))
      var accepted = true
      for (id, generation) in generations {
        switch results[id] {
        case .success(let value):
          accepted = acceptChecks(value, id: id, generation: generation, binding: binding) && accepted
        case .failure(let error):
          accepted = failChecks(failureClass(error), id: id, generation: generation, binding: binding) && accepted
        case nil:
          accepted = failChecks(.malformedOutput, id: id, generation: generation, binding: binding) && accepted
        }
      }
      return accepted
    }
    guard let read = readers.checks else { return true }
    return await withTaskGroup(of: Bool.self) { group in
      for (id, generation) in generations {
        group.addTask { [read] in
          do {
            let value = try await read(id)
            return await self.acceptChecks(
              value, id: id, generation: generation, binding: binding)
          } catch {
            return await self.failChecks(
              self.failureClass(error), id: id, generation: generation, binding: binding)
          }
        }
      }
      var accepted = true
      for await result in group { accepted = result && accepted }
      return accepted
    }
  }

  private func acceptChecks(
    _ value: GitHubCheckSummary, id: GitHubPullRequestID, generation: Int,
    binding: GitHubRepositoryBinding
  ) -> Bool {
    guard var state = acceptedState(binding),
      state.model.checks[id]?.generation == generation,
      acceptedSummaries(binding: binding).contains(where: { $0.id == id })
    else { return false }
    var checks = state.model.checks
    checks[id] = checks[id]?.accepting(value, source: .runtime)
    state.model = model(state.model, checks: checks)
    states[binding.localRepositoryID] = state
    return true
  }

  private func failChecks(
    _ failure: GitHubFailureClass, id: GitHubPullRequestID, generation: Int,
    binding: GitHubRepositoryBinding
  ) -> Bool {
    guard var state = acceptedState(binding), state.model.checks[id]?.generation == generation
    else { return false }
    var checks = state.model.checks
    checks[id] = checks[id]?.failing(failure)
    state.model = model(state.model, checks: checks)
    states[binding.localRepositoryID] = state
    return false
  }
}
