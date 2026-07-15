import Foundation

@MainActor
final class EnvironmentSessionPersistenceScheduler: SessionPersistenceScheduling {
  private var scheduled: [@MainActor () -> Void] = []

  func schedule(
    after delay: TimeInterval,
    _ operation: @escaping @MainActor () -> Void
  ) -> SessionPersistenceScheduledWork {
    let index = scheduled.count
    scheduled.append(operation)
    return EnvironmentSessionPersistenceScheduledWork { [weak self] in
      self?.scheduled[index] = {}
    }
  }
}

@MainActor
private final class EnvironmentSessionPersistenceScheduledWork: SessionPersistenceScheduledWork {
  private let cancelOperation: () -> Void

  init(cancel: @escaping () -> Void) {
    cancelOperation = cancel
  }

  func cancel() {
    cancelOperation()
  }
}
