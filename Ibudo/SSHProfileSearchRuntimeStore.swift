import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices

typealias SSHProfileRuntimeLoader = @Sendable () async throws -> [SSHProfileReadResult]

enum SSHProfileRuntimePublicationKind: Sendable, Hashable, CaseIterable {
  case databaseSnapshot
  case paneProjection
}

@MainActor
final class SSHProfileRuntimeObservation {
  fileprivate let id: UUID
  private weak var store: SSHProfileRuntimeStore?

  fileprivate init(id: UUID, store: SSHProfileRuntimeStore) {
    self.id = id
    self.store = store
  }

  func cancel() {
    store?.removeObserver(id: id)
    store = nil
  }

  isolated deinit {
    store?.removeObserver(id: id)
  }
}

@MainActor
final class SSHProfileRuntimeViewObservation {
  let invalidationState: SSHProfilesRuntimeInvalidationState
  private var observation: SSHProfileRuntimeObservation?

  init(
    store: SSHProfileRuntimeStore,
    invalidationState: SSHProfilesRuntimeInvalidationState
  ) {
    self.invalidationState = invalidationState
    observation = store.addObserver { [weak invalidationState] in
      invalidationState?.invalidate()
    }
  }

  func cancel() {
    observation?.cancel()
    observation = nil
  }

  isolated deinit {
    observation?.cancel()
  }
}

/// A listing plus a wait for the server's next profile change, both from one cursor.
struct SSHProfileChangeFeed: Sendable {
  let load: @Sendable () async throws -> ServerServiceResult<[SSHProfileReadResult]>
  let wait: @Sendable (ServerChangeCursor) async throws -> ServerChangeCursor
}

@MainActor
final class SSHProfileRuntimeStore {
  static var retryDelayForTesting: Duration?
  private let loadProfiles: SSHProfileRuntimeLoader
  private let changeFeed: SSHProfileChangeFeed?
  private var observation: Task<Void, Never>?
  private var generation = 0
  private var loadedGeneration = -1
  private var latestLoadTask: Task<Void, Never>?
  private var pendingLoadTasks: [UUID: Task<Void, Never>] = [:]
  private struct Observer {
    let kinds: Set<SSHProfileRuntimePublicationKind>
    let publish: @MainActor () -> Void
  }

  private var observers: [UUID: Observer] = [:]
  private(set) var snapshot: SSHProfilesRuntimeSnapshot = .initialLoading
  private(set) var paneProjection: [SSHProfilePaneProjectionInput] = []

  var validProfiles: [SSHProfile] {
    effectiveLoadedSnapshot?.validProfiles ?? []
  }

  var panelProjection: SSHProfilesPanelProjection? {
    effectiveLoadedSnapshot.map {
      SSHProfilesPanelProjection.make(loadedSnapshot: $0, panes: paneProjection)
    }
  }

  init(loadProfiles: @escaping SSHProfileRuntimeLoader) {
    self.loadProfiles = loadProfiles
    changeFeed = nil
  }

  init(changeFeed: SSHProfileChangeFeed) {
    loadProfiles = { try await changeFeed.load().value }
    self.changeFeed = changeFeed
  }

  convenience init(service: ServerSSHService) {
    self.init(
      changeFeed: SSHProfileChangeFeed(
        load: { try await service.profiles() },
        wait: { try await service.waitForProfileChanges(after: $0) }))
  }

  isolated deinit { observation?.cancel() }

  /// One load, or with a change feed a load that then follows the server's profile changes.
  func refresh() {
    generation += 1
    let loadGeneration = generation
    if let changeFeed {
      observe(changeFeed, generation: loadGeneration)
      return
    }
    let loadID = UUID()
    let loadProfiles = loadProfiles
    let task = Task.detached(priority: .utility) {
      let result: LoadResult
      do {
        result = .loaded(Self.loadedSnapshot(from: try await loadProfiles()))
      } catch {
        result = .failed
      }
      await MainActor.run {
        defer { self.pendingLoadTasks[loadID] = nil }
        self.apply(result, generation: loadGeneration)
      }
    }
    latestLoadTask = task
    pendingLoadTasks[loadID] = task
  }

  /// Returns whether the result was current and published.
  @discardableResult
  private func apply(_ result: LoadResult, generation loadGeneration: Int) -> Bool {
    guard generation == loadGeneration else { return false }
    switch result {
    case .loaded(let loaded):
      snapshot = .loaded(loaded)
    case .failed:
      snapshot = .refreshFailed(failure: .loadFailed, lastSafeSnapshot: effectiveLoadedSnapshot)
    }
    loadedGeneration = loadGeneration
    publish(.databaseSnapshot)
    return true
  }

  private func observe(_ feed: SSHProfileChangeFeed, generation observedGeneration: Int) {
    observation?.cancel()
    observation = Task { [weak self] in
      var backoff = RetryBackoff()
      while !Task.isCancelled {
        do {
          let result = try await feed.load()
          backoff.reset()
          guard !Task.isCancelled,
            self?.apply(
              .loaded(Self.loadedSnapshot(from: result.value)), generation: observedGeneration)
              == true
          else { return }
          var cursor = result.cursor
          while !Task.isCancelled {
            let next = try await feed.wait(cursor)
            guard self?.generation == observedGeneration else { return }
            guard next.identity == cursor.identity else { throw ServerServiceError.staleIdentity }
            if next != cursor { break }
            cursor = next
          }
        } catch {
          guard let self, self.generation == observedGeneration, !Task.isCancelled else { return }
          if case ServerServiceError.staleIdentity = error {
            self.snapshot = .initialLoading
            self.publish(.databaseSnapshot)
          } else {
            self.apply(.failed, generation: observedGeneration)
          }
          do { try await Task.sleep(for: Self.retryDelayForTesting ?? backoff.nextDelay()) } catch {
            return
          }
        }
      }
    }
  }

  func cancelLoads(preservingSnapshot: Bool = false) {
    generation += 1
    for task in pendingLoadTasks.values { task.cancel() }
    observation?.cancel()
    observation = nil
    guard !preservingSnapshot else { return }
    snapshot = .initialLoading
    publish(.databaseSnapshot)
  }

  @discardableResult
  func addObserver(
    for kinds: Set<SSHProfileRuntimePublicationKind> = Set(
      SSHProfileRuntimePublicationKind.allCases),
    _ observer: @escaping @MainActor () -> Void
  ) -> SSHProfileRuntimeObservation {
    let id = UUID()
    observers[id] = Observer(kinds: kinds, publish: observer)
    let observation = SSHProfileRuntimeObservation(id: id, store: self)
    return observation
  }

  func removeObserver(_ observation: SSHProfileRuntimeObservation) {
    observation.cancel()
  }

  fileprivate func removeObserver(id: UUID) {
    observers[id] = nil
  }

  func publishPaneProjection(_ panes: [SSHProfilePaneProjectionInput]) {
    guard paneProjection != panes else { return }
    paneProjection = panes
    publish(.paneProjection)
  }

  func waitForPendingLoadForTesting() async {
    guard changeFeed != nil else { return await latestLoadTask?.value ?? () }
    // A change feed has no per-load task: wait for the current generation's first result.
    while observation != nil, loadedGeneration != generation {
      try? await Task.sleep(for: .milliseconds(2))
    }
  }

  func waitForAllPendingLoadsForTesting() async {
    if changeFeed != nil { return await waitForPendingLoadForTesting() }
    while let task = pendingLoadTasks.values.first {
      await task.value
    }
  }

  private var effectiveLoadedSnapshot: SSHProfilesLoadedSnapshot? {
    switch snapshot {
    case .initialLoading:
      nil
    case .loaded(let loaded):
      loaded
    case .refreshFailed(_, let lastSafeSnapshot):
      lastSafeSnapshot
    }
  }

  private func publish(_ kind: SSHProfileRuntimePublicationKind) {
    for observer in Array(observers.values) where observer.kinds.contains(kind) {
      observer.publish()
    }
  }

  nonisolated private static func loadedSnapshot(
    from results: [SSHProfileReadResult]
  ) -> SSHProfilesLoadedSnapshot {
    var validProfiles: [SSHProfile] = []
    var invalidProfiles: [SSHProfilesInvalidRowInput] = []
    for result in results {
      switch result {
      case .valid(let profile):
        validProfiles.append(profile)
      case .invalid(let invalid):
        guard
          let row = try? SSHProfilesInvalidRowInput(
            profileID: invalid.profileID,
            reasonCodes: invalid.reasonCodes
          )
        else { continue }
        invalidProfiles.append(row)
      }
    }
    return SSHProfilesLoadedSnapshot(
      validProfiles: validProfiles,
      invalidProfiles: invalidProfiles
    )
  }

  private enum LoadResult: Sendable {
    case loaded(SSHProfilesLoadedSnapshot)
    case failed
  }
}
