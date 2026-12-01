import Foundation
import IbudoAppShell
import IbudoCore

typealias SSHProfileRuntimeLoader = @Sendable () async throws -> [SSHProfileReadResult]

enum SSHProfileLaunchAttemptFailureCode: String, Sendable, Equatable {
  case missing
  case stale
  case unavailable
  case persistenceUnavailable = "persistence_unavailable"
  case transactionFailed = "transaction_failed"
}

struct SSHProfileLaunchAttemptDiagnostic: Sendable, Equatable {
  let operation: String
  let result: String
  let failureCode: SSHProfileLaunchAttemptFailureCode
}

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

@MainActor
final class SSHProfileRuntimeStore {
  private let loadProfiles: SSHProfileRuntimeLoader
  private var generation = 0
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
  }

  func refresh() {
    generation += 1
    let loadGeneration = generation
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
        guard self.generation == loadGeneration else { return }
        switch result {
        case .loaded(let loaded):
          self.snapshot = .loaded(loaded)
        case .failed:
          self.snapshot = .refreshFailed(
            failure: .loadFailed,
            lastSafeSnapshot: self.effectiveLoadedSnapshot
          )
        }
        self.publish(.databaseSnapshot)
      }
    }
    latestLoadTask = task
    pendingLoadTasks[loadID] = task
  }

  func cancelLoads(preservingSnapshot: Bool = false) {
    generation += 1
    for task in pendingLoadTasks.values { task.cancel() }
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
    await latestLoadTask?.value
  }

  func waitForAllPendingLoadsForTesting() async {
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
