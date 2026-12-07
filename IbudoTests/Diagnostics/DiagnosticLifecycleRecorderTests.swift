import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

final class AppDiagnosticsBootstrapTests: XCTestCase {
  func testRuntimeForXCTestEnvironmentHasNoWriter() {
    let runtime = AppDiagnosticsBootstrap.runtime(environment: ["XCTestSessionIdentifier": "abc"])

    XCTAssertNil(runtime.writer)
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

  func testDetectsXCTestFromEnvironment() {
    let cases: [(label: String, environment: [String: String], expected: Bool)] = [
      ("session identifier", ["XCTestSessionIdentifier": "abc"], true),
      ("configuration path", ["XCTestConfigurationFilePath": "/tmp/session.xctestconfiguration"], true),
      ("empty environment", [:], false),
      ("PATH only", ["PATH": "/usr/bin"], false),
    ]

    for testCase in cases {
      XCTAssertEqual(
        AppDiagnosticsBootstrap.isRunningUnderXCTest(environment: testCase.environment),
        testCase.expected,
        testCase.label
      )
    }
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
