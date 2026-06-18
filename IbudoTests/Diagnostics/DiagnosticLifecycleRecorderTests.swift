import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

final class DiagnosticLifecycleRecorderTests: XCTestCase {
  func testLifecycleRecorderWritesExpectedTraceSpan() throws {
    let sink = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: { sink.enqueue($0) })
    let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)

    recorder.record(.configurationBootstrapLoaded("state=loaded diagnostics=0"))

    let line = try XCTUnwrap(sink.lines.first)
    XCTAssertTrue(line.contains("\"name\":\"lifecycle.configuration.bootstrap.loaded\""))
    XCTAssertTrue(line.contains("\"category\":\"startup\""))
  }
}

final class AppDiagnosticsBootstrapTests: XCTestCase {
  func testRuntimeForXCTestEnvironmentHasNoWriter() {
    let runtime = AppDiagnosticsBootstrap.runtime(environment: ["XCTestSessionIdentifier": "abc"])

    XCTAssertNil(runtime.writer)
  }

  func testRuntimeForProductionEnvironmentExposesWriterAndRecorder() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-runtime-bootstrap-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: root)
    }

    let writer = RuntimeTraceFileWriter(
      traceURL: root.appendingPathComponent("runtime.trace.ndjson"))
    let runtime = AppDiagnosticsBootstrap.runtime(environment: [:], writer: writer)

    XCTAssertNotNil(runtime.writer)
    XCTAssertNotNil(runtime.traceRecorder)
  }

  func testRuntimeTraceURLUsesBundleStorageNamespace() throws {
    let testBundle = try makeBundle(storageNamespace: "IbudoDebug")
    defer {
      try? FileManager.default.removeItem(at: testBundle.root)
    }

    let traceURL = AppDiagnosticsBootstrap.runtimeTraceURL(bundle: testBundle.bundle)

    XCTAssertEqual(traceURL.deletingLastPathComponent().lastPathComponent, "IbudoDebug")
  }

  func testDatabasePathResolverUsesBundleStorageNamespace() throws {
    let testBundle = try makeBundle(storageNamespace: "IbudoDebug")
    defer {
      try? FileManager.default.removeItem(at: testBundle.root)
    }

    let databaseURL = try AppDiagnosticsBootstrap.databasePathResolver(
      bundle: testBundle.bundle
    ).databaseURL()

    XCTAssertEqual(databaseURL.deletingLastPathComponent().lastPathComponent, "IbudoDebug")
  }

  func testBootstrapSpanHelpersEmitExpectedSpans() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-bootstrap-test-\(UUID().uuidString)", isDirectory: true)
    let configRootURL = root.appendingPathComponent("config", isDirectory: true)
    let dbURL = root.appendingPathComponent("ibudo.sqlite")
    let lines = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: lines.enqueue)

    defer {
      try? FileManager.default.removeItem(at: root)
    }

    let configuration = AppDiagnosticsBootstrap.bootstrapConfiguration(
      bootstrapper: ConfigurationBootstrapper(pathResolver: .testing(configRootURL: configRootURL)),
      recorder: InMemoryLifecycleRecorder(),
      runtimeTraceRecorder: traceRecorder
    )
    _ = AppDiagnosticsBootstrap.bootstrapStorage(
      bootstrapper: DatabaseBootstrapper(pathResolver: .testing(databaseURL: dbURL)),
      recorder: InMemoryLifecycleRecorder(),
      runtimeTraceRecorder: traceRecorder
    )

    let configurationLine = lines.lines.first { $0.contains("\"name\":\"startup.configuration\"") }
    let configurationBootstrapLine = lines.lines.first {
      $0.contains("\"name\":\"configuration.bootstrap\"")
    }
    let storageLine = lines.lines.first { $0.contains("\"name\":\"startup.storage\"") }

    XCTAssertNotNil(configurationLine)
    XCTAssertNotNil(configurationBootstrapLine)
    XCTAssertNotNil(storageLine)
    XCTAssertNotNil(configuration)
  }

  func testRuntimeTracePruneUsesConfiguredRetention() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-runtime-prune-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: root)
    }

    let traceURL = root.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(traceURL: traceURL)
    var config = IbudoConfig.defaults
    config.storage.runtimeLogRetentionDays = 3
    let configuration = ConfigurationBootstrapResult(
      config: config,
      keymap: IbudoKeymap.defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: []
    )
    createTraceFile(root: root, filename: "runtime.trace.ndjson.1", old: true)
    createTraceFile(root: root, filename: "runtime.trace.ndjson.2", old: false)

    AppDiagnosticsBootstrap.pruneRuntimeTraceStorage(for: configuration, using: writer)
    writer.pruneForTesting(policy: RuntimeTraceRetentionPolicy(retentionDays: 3))

    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("runtime.trace.ndjson.1").path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("runtime.trace.ndjson.2").path))
  }

  func testIsRunningUnderXCTestEnvironment() {
    XCTAssertTrue(
      AppDiagnosticsBootstrap.isRunningUnderXCTest(
        environment: ["XCTestSessionIdentifier": "abc"]
      )
    )
    XCTAssertTrue(
      AppDiagnosticsBootstrap.isRunningUnderXCTest(
        environment: ["XCTestConfigurationFilePath": "/tmp/session.xctestconfiguration"]
      )
    )
  }

  func testIsNotRunningUnderXCTestWithoutTestEnvironment() {
    XCTAssertFalse(
      AppDiagnosticsBootstrap.isRunningUnderXCTest(environment: [:])
    )
    XCTAssertFalse(
      AppDiagnosticsBootstrap.isRunningUnderXCTest(environment: ["PATH": "/usr/bin"])
    )
  }
}

private func createTraceFile(root: URL, filename: String, old: Bool) {
  let url = root.appendingPathComponent(filename)
  try? Data("{}".utf8).write(to: url)
  if old {
    let oldDate = Date(timeIntervalSinceNow: -14 * 24 * 60 * 60)
    try? FileManager.default.setAttributes(
      [.modificationDate: oldDate],
      ofItemAtPath: url.path
    )
  }
}

private struct TestBundle {
  let bundle: Bundle
  let root: URL
}

private func makeBundle(storageNamespace: String) throws -> TestBundle {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("ibudo-test-\(UUID().uuidString).bundle", isDirectory: true)
  let contents = root.appendingPathComponent("Contents", isDirectory: true)
  let infoURL = contents.appendingPathComponent("Info.plist")
  let plist: [String: Any] = [
    "CFBundleIdentifier": "com.ibudo.test.bundle",
    "CFBundleName": "IbudoTestBundle",
    "CFBundlePackageType": "BNDL",
    "CFBundleVersion": "1",
    "IbudoStorageNamespace": storageNamespace,
  ]

  try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
  let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
  try data.write(to: infoURL)

  return TestBundle(bundle: try XCTUnwrap(Bundle(url: root)), root: root)
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
