import Foundation
import IbudoCore

typealias SSHProfileRuntimeLoader = @Sendable () throws -> [SSHProfileReadResult]

@MainActor
final class SSHProfileSearchRuntimeStore {
  private let loadProfiles: SSHProfileRuntimeLoader
  private var generation = 0
  private var latestLoadTask: Task<Void, Never>?
  private var pendingLoadTasks: [UUID: Task<Void, Never>] = [:]
  var onProfilesChanged: (@MainActor () -> Void)?
  private(set) var profiles: [SSHProfile] = []

  init(loadProfiles: @escaping SSHProfileRuntimeLoader) {
    self.loadProfiles = loadProfiles
  }

  func refresh() {
    generation += 1
    let loadGeneration = generation
    let loadID = UUID()
    let loadProfiles = loadProfiles
    let task = Task.detached(priority: .utility) {
      let loaded = (try? loadProfiles()) ?? []
      let validProfiles = loaded.compactMap { result -> SSHProfile? in
        guard case .valid(let profile) = result else { return nil }
        return profile
      }
      await MainActor.run {
        defer { self.pendingLoadTasks[loadID] = nil }
        guard self.generation == loadGeneration else { return }
        self.profiles = validProfiles
        self.onProfilesChanged?()
      }
    }
    latestLoadTask = task
    pendingLoadTasks[loadID] = task
  }

  func waitForPendingLoadForTesting() async {
    await latestLoadTask?.value
  }

  func waitForAllPendingLoadsForTesting() async {
    while let task = pendingLoadTasks.values.first {
      await task.value
    }
  }
}
