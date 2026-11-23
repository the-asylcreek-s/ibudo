import Foundation

@MainActor
final class DiffRuntimeTerminationSequence {
  typealias Operation = @MainActor () async throws -> Void

  private let commitRestoreHints: Operation
  private let cancelRuntimes: @MainActor () async -> Void
  private let flushPersistence: Operation
  private let releaseRuntimes: @MainActor () async -> Void
  private(set) var operationID: UUID?
  private var task: Task<Void, Never>?

  init(
    commitRestoreHints: @escaping Operation,
    cancelRuntimes: @escaping @MainActor () async -> Void = {},
    flushPersistence: @escaping Operation,
    releaseRuntimes: @escaping @MainActor () async -> Void
  ) {
    self.commitRestoreHints = commitRestoreHints
    self.cancelRuntimes = cancelRuntimes
    self.flushPersistence = flushPersistence
    self.releaseRuntimes = releaseRuntimes
  }

  func run(onPrepared: @escaping @MainActor () -> Void = {}) -> Task<Void, Never> {
    if let task { return task }
    operationID = UUID()
    let task = Task { @MainActor in
      do { try await commitRestoreHints() } catch {}
      do { try await flushPersistence() } catch {}
      onPrepared()
      await cancelRuntimes()
      await releaseRuntimes()
    }
    self.task = task
    return task
  }
}
