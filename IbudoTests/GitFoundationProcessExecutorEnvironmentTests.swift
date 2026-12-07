import Darwin
import Foundation
import IbudoServices
import XCTest

final class GitFoundationProcessExecutorEnvironmentTests: XCTestCase {
  func testDrainsOutputWhileRunningAndReportsTruncation() async {
    let executor = GitFoundationProcessExecutor()
    let script = "yes o | head -c 200000; yes e | head -c 200000 1>&2"

    let result = await executor.run(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", script],
        environment: ProcessInfo.processInfo.environment,
        timeout: 5,
        terminationGraceInterval: 0.2,
        stdoutLimit: 128,
        stderrLimit: 64
      )
    )

    XCTAssertEqual(result.exitCode, 0)
    XCTAssertEqual(result.stdout.count, 128)
    XCTAssertEqual(result.stderr.count, 64)
    XCTAssertTrue(result.stdoutTruncated)
    XCTAssertTrue(result.stderrTruncated)
  }

  func testKillsProcessThatIgnoresTerminateAfterTimeout() async throws {
    let executor = GitFoundationProcessExecutor()
    let marker = try ProcessStartMarker()
    let task = Task {
      await executor.run(
        GitProcessInvocation(
          executableURL: URL(fileURLWithPath: "/bin/sh"),
          arguments: [
            "-c", marker.script(setup: "trap '' TERM", startedThen: "while true; do sleep 1; done"),
          ],
          environment: ProcessInfo.processInfo.environment,
          timeout: 0.4,
          terminationGraceInterval: 0.1,
          stdoutLimit: 128,
          stderrLimit: 128
        )
      )
    }

    do {
      try await marker.waitForCreation(timeout: .seconds(30))
    } catch {
      task.cancel()
      _ = await task.value
      throw error
    }
    let result = await task.value

    XCTAssertTrue(result.timedOut)
    XCTAssertEqual(result.exitCode, SIGKILL)
  }

  func testPreservesCancellationWhenTerminateExitsPromptly() async throws {
    let executor = GitFoundationProcessExecutor()
    let marker = try ProcessStartMarker()
    let task = Task {
      await executor.run(
        GitProcessInvocation(
          executableURL: URL(fileURLWithPath: "/bin/sh"),
          arguments: ["-c", marker.script(startedThen: "while true; do sleep 1; done")],
          environment: ProcessInfo.processInfo.environment,
          timeout: 10,
          terminationGraceInterval: 0.5,
          stdoutLimit: 128,
          stderrLimit: 128
        )
      )
    }

    do {
      try await marker.waitForCreation()
    } catch {
      task.cancel()
      _ = await task.value
      throw error
    }
    task.cancel()
    let result = await task.value

    XCTAssertTrue(result.cancelled)
    XCTAssertFalse(result.timedOut)
  }
}

private final class ProcessStartMarker: @unchecked Sendable {
  private let directory: URL
  private let marker: URL
  private let descriptor: Int32
  private let source: DispatchSourceFileSystemObject
  private let lock = NSLock()
  private var waiter:
    (
      id: UUID,
      continuation: CheckedContinuation<Void, any Error>
    )?

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-process-start-\(UUID().uuidString)", isDirectory: true)
    marker = directory.appendingPathComponent("started")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    descriptor = open(directory.path, O_EVTONLY)
    guard descriptor >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: .write,
      queue: DispatchQueue.global(qos: .userInitiated)
    )
    source.setEventHandler { [weak self] in
      self?.resumeIfCreated()
    }
    source.resume()
  }

  deinit {
    source.cancel()
    close(descriptor)
    try? FileManager.default.removeItem(at: directory)
  }

  func script(setup: String = ":", startedThen body: String) -> String {
    "\(setup); touch '\(marker.path)'; \(body)"
  }

  func waitForCreation(timeout: Duration = .seconds(1)) async throws {
    if FileManager.default.fileExists(atPath: marker.path) {
      return
    }
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediateResult: Result<Void, any Error>? = lock.withLock {
          if FileManager.default.fileExists(atPath: marker.path) {
            return .success(())
          }
          if Task.isCancelled {
            return .failure(CancellationError())
          }
          waiter = (id, continuation)
          return nil
        }
        if let immediateResult {
          continuation.resume(with: immediateResult)
          return
        }
        Task { [weak self] in
          try? await Task.sleep(for: timeout)
          self?.failWaiter(id: id, error: ProcessStartMarkerTimeoutError())
        }
      }
    } onCancel: {
      self.failWaiter(id: id, error: CancellationError())
    }
  }

  private func failWaiter(id: UUID, error: any Error) {
    let continuation: CheckedContinuation<Void, any Error>? = lock.withLock {
      guard waiter?.id == id else { return nil }
      defer { waiter = nil }
      return waiter?.continuation
    }
    continuation?.resume(throwing: error)
  }

  private func resumeIfCreated() {
    guard FileManager.default.fileExists(atPath: marker.path) else { return }
    let continuation = lock.withLock {
      defer { waiter = nil }
      return waiter?.continuation
    }
    continuation?.resume()
  }
}

private struct ProcessStartMarkerTimeoutError: Error, CustomStringConvertible {
  var description: String {
    "Timed out waiting for the process-start marker."
  }
}
