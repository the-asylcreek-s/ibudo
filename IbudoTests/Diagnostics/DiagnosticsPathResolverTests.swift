import IbudoDiagnostics
import XCTest

final class DiagnosticsPathResolverTests: XCTestCase {
  func testDefaultTracePathLivesUnderLibraryLogsIbudo() {
    let resolver = DiagnosticsPathResolver(homeDirectory: URL(fileURLWithPath: "/Users/example"))

    XCTAssertEqual(
      resolver.runtimeTraceURL.path,
      "/Users/example/Library/Logs/Ibudo/runtime.trace.ndjson"
    )
  }
}
