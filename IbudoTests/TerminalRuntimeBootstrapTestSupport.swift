import Foundation
import IbudoCore

final class MutableSSHProfileReader: @unchecked Sendable {
  private let lock = NSLock()
  private var storedResult: SSHProfileReadResult?
  private var didReadOnMainThread = false

  var result: SSHProfileReadResult? {
    get { lock.withLock { storedResult } }
    set { lock.withLock { storedResult = newValue } }
  }

  var calledOnMainThread: Bool { lock.withLock { didReadOnMainThread } }

  init(result: SSHProfileReadResult?) {
    storedResult = result
  }

  func read(_ id: UUID) throws -> SSHProfileReadResult? {
    lock.withLock {
      didReadOnMainThread = didReadOnMainThread || Thread.isMainThread
      return storedResult
    }
  }
}

final class ControlledSSHProfileReader: @unchecked Sendable {
  private let condition = NSCondition()
  private let results: [SSHProfileReadResult]
  private var releasedCalls: Set<Int> = []
  private var calls = 0
  private var didReadOnMainThread = false

  init(results: [SSHProfileReadResult]) {
    self.results = results
  }

  var calledOnMainThread: Bool {
    condition.lock()
    defer { condition.unlock() }
    return didReadOnMainThread
  }

  func read(_ profileID: UUID) throws -> SSHProfileReadResult? {
    condition.lock()
    let index = calls
    calls += 1
    didReadOnMainThread = didReadOnMainThread || Thread.isMainThread
    condition.broadcast()
    while !releasedCalls.contains(index) {
      condition.wait()
    }
    condition.unlock()
    return results[index]
  }

  func waitForCallCount(_ expectedCount: Int) async {
    while !hasReachedCallCount(expectedCount) {
      await Task.yield()
    }
  }

  func releaseCall(at index: Int) {
    condition.lock()
    releasedCalls.insert(index)
    condition.broadcast()
    condition.unlock()
  }

  private func hasReachedCallCount(_ expectedCount: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return calls >= expectedCount
  }
}
