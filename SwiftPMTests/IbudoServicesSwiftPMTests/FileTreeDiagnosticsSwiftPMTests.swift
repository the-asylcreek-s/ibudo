import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("FileTreeDiagnosticsSwiftPMTests")
struct FileTreeDiagnosticsSwiftPMTests {
  @Test
  func rawRequestDiagnosticsRedactSensitivePathPayloads() {
    let diagnostics = Self.diagnostics(
      rootPath: "ssh://user:secret-root-password@example.com/project?api_key=secret-root-token",
      directoryPath: "/tmp/project/password=secret-directory-password")

    #expect(diagnostics.rootPath.contains("secret-root-password") == false)
    #expect(diagnostics.rootPath.contains("secret-root-token") == false)
    #expect(diagnostics.directoryPath.contains("secret-directory-password") == false)
    #expect(diagnostics.rootPath.contains("[redacted]"))
    #expect(diagnostics.directoryPath.contains("[redacted]"))

    let scpLike = Self.diagnostics(
      rootPath: "user:secret-scp-password@example.com:/project", directoryPath: "/tmp/project")

    #expect(scpLike.rootPath.contains("secret-scp-password") == false)
    #expect(scpLike.rootPath.contains("[redacted]"))
  }

  private static func diagnostics(rootPath: String, directoryPath: String) -> LocalFileTreeDiagnostics {
    LocalFileTreeDiagnostics(
      request: LocalFileTreeListRequest(
        workspaceID: "workspace", workspaceTabID: "tab", panelMode: .files, rootPath: rootPath,
        directoryPath: directoryPath, sourcePaneContentID: "pane", contextGeneration: .initial,
        requestID: "sensitive"),
      returnedRowCount: 0, totalEntryCount: 0, rowLimit: FileTreePolicy.defaultRowLimit,
      isLimited: false, resultState: .unavailable, executedOnMainThread: false)
  }
}
