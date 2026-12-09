import Foundation
import Testing

func XCTAssertEqual<T: Equatable>(
  _ actual: T,
  _ expected: T
) {
  #expect(actual == expected)
}

func XCTAssertNotEqual<T: Equatable>(
  _ actual: T,
  _ expected: T
) {
  #expect(actual != expected)
}

func XCTAssertTrue(_ condition: Bool) {
  #expect(condition)
}

func XCTAssertLessThan<T: Comparable>(
  _ actual: T,
  _ expected: T
) {
  #expect(actual < expected)
}

/// Polls `condition` until it holds or `timeout` elapses, so real-process waits
/// last as long as the machine needs instead of a fixed number of iterations.
@MainActor
func waitUntil(
  timeout: Duration = .seconds(5),
  step: Duration = .milliseconds(5),
  _ condition: () -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while !condition() {
    if ContinuousClock.now >= deadline { return false }
    try? await Task.sleep(for: step)
  }
  return true
}

extension Process {
  /// Use this instead of `waitUntilExit()` in async tests. That call sleeps on
  /// the current thread's run loop, but the exit wake-up goes to the thread that
  /// launched the process; after an `await` those can differ and it never returns.
  func exit(within seconds: Double = 10) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while isRunning {
      if ProcessInfo.processInfo.systemUptime >= deadline {
        terminate()
        try #require(Bool(false), "process did not exit within \(seconds)s")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
