import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapTmuxTests {
}

extension RuntimeLaunchBootstrapTests {
  fileprivate static func runtime(
    copyToPasteboard: @escaping @Sendable (String) -> Void,
    tmuxCommandRunner: any TmuxCommandRunning
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: copyToPasteboard,
      tmuxCommandRunner: tmuxCommandRunner
    )
  }
}

private final class CopiedTextRecorder: @unchecked Sendable {
  private enum WaitError: Error {
    case timedOut(String)
  }

  private struct Waiter {
    let continuation: CheckedContinuation<String, any Error>
    let timeoutTask: Task<Void, Never>
  }

  private let lock = NSLock()
  private var recordedValue: String?
  private var waiters: [UUID: Waiter] = [:]
  private var cancelledWaiterIDs: Set<UUID> = []
  private var timedOutWaiterIDs: Set<UUID> = []

  var value: String? {
    lock.lock()
    defer { lock.unlock() }
    return recordedValue
  }

  func record(_ text: String) {
    lock.lock()
    recordedValue = text
    let currentWaiters = Array(waiters.values)
    waiters.removeAll()
    lock.unlock()
    for waiter in currentWaiters {
      waiter.timeoutTask.cancel()
      waiter.continuation.resume(returning: text)
    }
  }

  func waitForValue(timeout: TimeInterval = 1) async throws -> String {
    let waiterID = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<String, any Error>) in
        let timeoutTask = Task.detached { [weak self] in
          try? await Task.sleep(for: .seconds(timeout))
          guard !Task.isCancelled else {
            return
          }
          self?.timeoutWaiter(waiterID)
        }
        lock.lock()
        if let recordedValue {
          lock.unlock()
          timeoutTask.cancel()
          continuation.resume(returning: recordedValue)
        } else if cancelledWaiterIDs.remove(waiterID) != nil {
          lock.unlock()
          timeoutTask.cancel()
          continuation.resume(throwing: CancellationError())
        } else if timedOutWaiterIDs.remove(waiterID) != nil {
          lock.unlock()
          timeoutTask.cancel()
          continuation.resume(
            throwing: WaitError.timedOut("copied action context"))
        } else {
          waiters[waiterID] = Waiter(
            continuation: continuation,
            timeoutTask: timeoutTask
          )
          lock.unlock()
        }
      }
    } onCancel: {
      self.cancelWaiter(waiterID)
    }
  }

  private func timeoutWaiter(_ waiterID: UUID) {
    lock.lock()
    guard let waiter = waiters.removeValue(forKey: waiterID) else {
      timedOutWaiterIDs.insert(waiterID)
      lock.unlock()
      return
    }
    lock.unlock()
    waiter.continuation.resume(
      throwing: WaitError.timedOut("copied action context"))
  }

  private func cancelWaiter(_ waiterID: UUID) {
    lock.lock()
    guard let waiter = waiters.removeValue(forKey: waiterID) else {
      cancelledWaiterIDs.insert(waiterID)
      lock.unlock()
      return
    }
    lock.unlock()
    waiter.timeoutTask.cancel()
    waiter.continuation.resume(throwing: CancellationError())
  }
}
