import Foundation
import IbudoDiagnostics
import Testing

@Suite("DiagnosticsPathResolverSwiftPMTests")
struct DiagnosticsPathResolverSwiftPMTests {
  @Test
  func tracePathUsesInjectedStorageNamespace() {
    let resolver = DiagnosticsPathResolver(
      homeDirectory: URL(fileURLWithPath: "/Users/example"),
      storageNamespace: "IbudoDebug"
    )

    #expect(
      resolver.runtimeTraceURL.path == "/Users/example/Library/Logs/IbudoDebug/runtime.trace.ndjson"
    )
  }
}
