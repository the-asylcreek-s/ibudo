import Foundation
import IbudoCore

public enum FileWatchRefreshKey: Sendable, Codable, Equatable, Hashable {
  case treeDirectory(FileWatchTreeRefreshKey)
  case previewPane(FileWatchPreviewRefreshKey)
}

public protocol FileWatchCoalescerScheduler: Sendable {
  func schedule(after duration: Duration, _ operation: @escaping @Sendable () async -> Void) async
}

public struct TaskFileWatchScheduler: FileWatchCoalescerScheduler {
  public init() {}

  public func schedule(after duration: Duration, _ operation: @escaping @Sendable () async -> Void)
    async
  {
    Task {
      try? await Task.sleep(for: duration)
      await operation()
    }
  }
}

public actor ManualFileWatchScheduler: FileWatchCoalescerScheduler {
  private var operations: [@Sendable () async -> Void] = []
  private var waiters: [CheckedContinuation<Void, Never>] = []

  public init() {}

  public func schedule(after duration: Duration, _ operation: @escaping @Sendable () async -> Void)
  {
    operations.append(operation)
    let waiters = waiters
    self.waiters.removeAll()
    waiters.forEach { $0.resume() }
  }

  public func advance() async {
    if operations.isEmpty {
      await withCheckedContinuation { continuation in
        waiters.append(continuation)
      }
    }

    let scheduled = operations
    operations.removeAll()
    for operation in scheduled {
      Task {
        await operation()
      }
    }
  }
}

public actor FileWatchCoalescer {
  public typealias Refresh = @Sendable (FileWatchRefreshKey, LocalFileWatchEvent) async -> Void

  private struct KeyState {
    var latestEvent: LocalFileWatchEvent?
    var scheduled = false
    var refreshing = false
    var waiters: [CheckedContinuation<Void, Never>] = []
  }

  private let throttle: Duration
  private let scheduler: any FileWatchCoalescerScheduler
  private let refresh: Refresh
  private var states: [FileWatchRefreshKey: KeyState] = [:]

  public init(
    throttle: Duration = .milliseconds(275),
    scheduler: any FileWatchCoalescerScheduler = TaskFileWatchScheduler(),
    refresh: @escaping Refresh
  ) {
    self.throttle = throttle
    self.scheduler = scheduler
    self.refresh = refresh
  }

  @discardableResult
  public func submit(key: FileWatchRefreshKey, event: LocalFileWatchEvent) async
    -> LocalFileWatchEvent?
  {
    var state = states[key] ?? KeyState()
    let supersededEvent = state.latestEvent
    state.latestEvent = event
    states[key] = state

    if state.refreshing || state.scheduled {
      return supersededEvent
    }

    await schedule(key)
    return supersededEvent
  }

  public func drain(_ key: FileWatchRefreshKey) async {
    while true {
      guard let state = states[key], state.scheduled || state.refreshing else {
        return
      }

      await withCheckedContinuation { continuation in
        states[key, default: KeyState()].waiters.append(continuation)
      }
    }
  }

  private func schedule(_ key: FileWatchRefreshKey) async {
    states[key, default: KeyState()].scheduled = true
    let throttle = throttle
    let scheduler = scheduler
    await scheduler.schedule(after: throttle) { [weak self] in
      await self?.fire(key)
    }
  }

  private func fire(_ key: FileWatchRefreshKey) async {
    guard var state = states[key] else {
      return
    }

    guard let event = state.latestEvent else {
      state.scheduled = false
      states[key] = state
      resumeDrainWaitersIfIdle(key)
      return
    }

    state.latestEvent = nil
    state.scheduled = false
    state.refreshing = true
    states[key] = state

    await refresh(key, event)

    state = states[key] ?? KeyState()
    state.refreshing = false
    states[key] = state

    if state.latestEvent != nil {
      await schedule(key)
    } else {
      resumeDrainWaitersIfIdle(key)
    }
  }

  private func resumeDrainWaitersIfIdle(_ key: FileWatchRefreshKey) {
    guard var state = states[key], state.scheduled == false, state.refreshing == false else {
      return
    }

    let waiters = state.waiters
    state.waiters.removeAll()
    if state.latestEvent == nil {
      states.removeValue(forKey: key)
    } else {
      states[key] = state
    }
    waiters.forEach { $0.resume() }
  }
}
