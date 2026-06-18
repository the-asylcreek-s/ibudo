import Foundation

@MainActor
final class TerminalMetadataTestScheduler: TerminalMetadataScheduling {
  private var pending: [TerminalMetadataScheduledTask] = []
  private(set) var delays: [TimeInterval] = []

  @discardableResult
  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> TerminalMetadataScheduledTask
  {
    let task = TerminalMetadataScheduledTask(operation)
    delays.append(delay)
    pending.append(task)
    return task
  }

  func run() {
    let tasks = pending
    pending = []
    tasks.forEach { $0.runIfNeeded() }
  }
}
