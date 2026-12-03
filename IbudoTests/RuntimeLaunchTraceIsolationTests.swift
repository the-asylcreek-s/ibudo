import Foundation
import IbudoCore
import XCTest
@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchTraceIsolationTests: XCTestCase {
  /// A runtime built without an injected recorder must not write a trace file.
  /// The trace location is redirected to a temporary root so a regression
  /// never touches the real log directory.
  func testRuntimeWithoutRecorderWritesNoTraceFile() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-trace-isolation-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    setenv("IBUDO_DEBUG_SETTINGS_ROOT", root.path, 1)
    addTeardownBlock {
      unsetenv("IBUDO_DEBUG_SETTINGS_ROOT")
      try? FileManager.default.removeItem(at: root)
    }
    XCTAssertEqual(DebugSettingsEnvironment.root()?.path, root.standardizedFileURL.path)

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      copyToPasteboard: { _ in })
    _ = runtime.currentActionContext(focusedWindowID: "window-1")
    try await Task.sleep(nanoseconds: 500_000_000)

    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("runtime-trace.ndjson").path))
  }
}
