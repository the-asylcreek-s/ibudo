import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import Observation

@MainActor
@Observable
final class GitRepositoryStatusRuntime {
  private(set) var summaries: [GitRepositoryID: GitPanelRepositoryStatus] = [:]
  @ObservationIgnored var refresh: (@MainActor (GitRepositoryID) async -> Void)?
  @ObservationIgnored var isCurrent: @MainActor () -> Bool = { false }
  @ObservationIgnored private(set) var target: GitFocusedRepoTarget?
  @ObservationIgnored private var candidates: [GitRepositoryID] = []
  @ObservationIgnored private var selected: GitRepositoryID?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var leases: [GitRefreshOwnershipLease] = []
  @ObservationIgnored private var generation = 0
  /// Whether the Git panel shows. It outlives `stop`, so the next sweep starts out knowing.
  @ObservationIgnored var polls = false
  @ObservationIgnored var pollInterval: Duration

  init(pollInterval: Duration = .seconds(5)) { self.pollInterval = pollInterval }

  func discover(_ result: GitRepositoryDiscoveryResult, target: GitFocusedRepoTarget) {
    let known = summaries.filter { result.repositories.contains($0.key) }
    stop()
    self.target = target
    candidates = result.repositories
    selected = result.selectedRepositoryID
    summaries = known
    start()
  }

  func follow(tabID: WorkspaceTabID?, polls: Bool) {
    guard target?.workspaceTabID == tabID else { stop(); return }
    self.polls = polls
    if polls { start() }
  }

  func select(_ id: GitRepositoryID) { selected = id }

  func updateSource(_ target: GitFocusedRepoTarget) {
    guard self.target?.hasSameRepositorySource(as: target) == true else { return }
    self.target = target
  }

  func contains(_ id: GitRepositoryID) -> Bool {
    target != nil && candidates.contains(id) && isCurrent()
  }

  func own(_ request: GitCoalescedRefreshRequest) {
    if request.effect.triggers == [.discovery], request.consumerReceipts.isEmpty {
      leases.append(request.ownershipLease)
    }
  }

  func update(_ model: GitRepositoryStoreModel?) {
    guard let model, contains(model.currentSnapshot.repositoryID) else { return }
    let status: GitPanelRepositoryStatus
    if model.workingTreeRefresh.hasSuccessfulValue,
      model.workingTreeRefresh.lastError == nil,
      model.currentSnapshot.availability.state == .available {
      status = GitPanelRepositoryStatus(workingTree: model.currentSnapshot.workingTree)
    } else { status = .unknown }
    summaries[model.currentSnapshot.repositoryID] = status
  }

  func stop() {
    generation += 1
    task?.cancel()
    task = nil
    leases.forEach { $0.cancel() }
    leases = []
    target = nil
    candidates = []
    summaries = [:]
  }

  private func start() {
    guard task == nil, !candidates.isEmpty, let refresh else { return }
    let generation = generation
    task = Task { [weak self] in
      guard let self else { return }
      var initial = true
      repeat {
        var remaining = Set(candidates)
        while !remaining.isEmpty {
          guard !Task.isCancelled, self.generation == generation else { return }
          guard isCurrent() else { stop(); return }
          if !initial && !polls { break }
          guard let id = selected.flatMap({ remaining.contains($0) ? $0 : nil })
            ?? candidates.first(where: { remaining.contains($0) }) else { break }
          remaining.remove(id)
          // A showing panel reads the selected repository itself and updates its badge; a read here
          // would only make it wait.
          if id != selected || !polls { await refresh(id) }
          guard self.generation == generation else { return }
          leases = []
        }
        initial = false
        guard polls else { break }
        do { try await Task.sleep(for: pollInterval) } catch { return }
        guard polls else { break }
      } while !Task.isCancelled && self.generation == generation
      if self.generation == generation { task = nil }
    }
  }
}
