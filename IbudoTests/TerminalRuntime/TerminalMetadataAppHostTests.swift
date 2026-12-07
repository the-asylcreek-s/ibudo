import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class TerminalMetadataAppHostTests: XCTestCase {
  func testAppHostCoordinatorUpdatesRegistryActionContextAndTrace() throws {
    let directory = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lines = TerminalMetadataTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    runtime.terminalMetadataCoordinator.applyServerMetadata([
      "pane-1": .init(cwd: directory.path, title: "zsh"),
    ])

    let snapshot = try XCTUnwrap(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1"))
    XCTAssertEqual(snapshot.requestedCWD, "/Users/example")
    XCTAssertEqual(snapshot.reportedCWD, directory.path)
    XCTAssertEqual(snapshot.effectiveCWD, directory.path)
    XCTAssertEqual(snapshot.titleMetadata.programTitle, "zsh")
    XCTAssertNil(runtime.currentActionContext().keyboardOwnerPane)
    XCTAssertEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.localCWD, directory.path)
    XCTAssertEqual(runtime.currentActionContext().lastTerminalLikePane?.localCWD, directory.path)
    XCTAssertTrue(
      lines.lines.contains { $0.contains("\"name\":\"terminal.metadata.cwd_changed\"") })
  }

  private static func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-metadata-app-host-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}

private final class TerminalMetadataTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
