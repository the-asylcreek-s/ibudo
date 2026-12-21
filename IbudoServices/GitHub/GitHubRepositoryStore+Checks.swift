import Foundation
import IbudoCore

extension GitHubRepositoryStore {
  /// Re-reads the checks that can still change: never read, still pending, or a fresh head with
  /// none yet. Settled checks stay as they are.
  public func refreshUnsettledChecks(
    binding: GitHubRepositoryBinding, selection: GitHubPullRequestListSelection
  ) async -> Bool {
    guard let model = acceptedState(binding)?.model, model.selectedList == selection else {
      return false
    }
    let awaiting = model.awaitingCheckIDs(now: now())
    let ids = openPullRequestIDs(binding: binding).filter { id in
      let check = model.checks[id]
      guard check?.refreshState != .pending else { return false }
      guard let value = check?.value else { return check?.lastError == nil }
      return value.hasPending || awaiting.contains(id)
    }
    return await acquireChecks(binding: binding, ids: ids)
  }

  func acquireChecks(
    binding: GitHubRepositoryBinding, ids: [GitHubPullRequestID]
  ) async -> Bool {
    if !GitHubEnvironmentScope.contains(binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(binding.localRepositoryID) {
        await self.acquireChecks(binding: binding, ids: ids)
      }
    }
    let accepted = await readChecks(binding: binding, ids: ids)
    // A checks read that reports another head than the held one means the pull request moved,
    // e.g. a push from outside the app. Adopt the new head from the list and the current branch,
    // either of which may hold the pull request, then read again.
    let moved = ids.filter { acceptedState(binding)?.model.checks[$0]?.lastError == .staleContext }
    guard !moved.isEmpty else { return accepted }
    let listRead = await rereadSelectedList(binding: binding)
    let currentRead = await rereadCurrent(binding: binding, moved: moved)
    guard listRead || currentRead else { return accepted }
    return await readChecks(binding: binding, ids: moved)
  }

  private func rereadCurrent(
    binding: GitHubRepositoryBinding, moved: [GitHubPullRequestID]
  ) async -> Bool {
    guard let state = acceptedState(binding), let query = state.currentQuery,
      let current = state.model.current.value.flatMap({ $0 }), moved.contains(current.id)
    else { return false }
    // A read already in flight adopts the new head; a second one would supersede it and fail its caller.
    return await refreshCurrent(binding: binding, query: query, skipIfPending: true)
  }

  private func rereadSelectedList(binding: GitHubRepositoryBinding) async -> Bool {
    guard let selection = acceptedState(binding)?.model.selectedList,
      let query = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: binding.contextGeneration)
    else { return false }
    // A list read already in flight adopts the new head and resets the checks itself; a second
    // checks read now would only fail `staleContext` against the old head again.
    guard case .started(let token) = beginListRefresh(binding: binding, query: query) else {
      return false
    }
    return await refreshList(binding: binding, query: query, token: token)
  }

  private func readChecks(
    binding: GitHubRepositoryBinding, ids: [GitHubPullRequestID]
  ) async -> Bool {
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
          accepted =
            acceptChecks(value, id: id, generation: generation, binding: binding) && accepted
        case .failure(let error):
          accepted =
            failChecks(failureClass(error), id: id, generation: generation, binding: binding)
            && accepted
        case nil:
          accepted =
            failChecks(.malformedOutput, id: id, generation: generation, binding: binding)
            && accepted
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
      state.model.checks[id]?.generation == generation
    else { return false }
    let held = acceptedSummaries(binding: binding).filter { $0.id == id }
    guard !held.isEmpty else { return false }
    guard held.contains(where: { $0.headObjectID == value.headObjectID }) else {
      // Checks of another commit never show; the failure keeps the row from waiting forever.
      return failChecks(.staleContext, id: id, generation: generation, binding: binding)
    }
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
