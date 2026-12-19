import IbudoCore
import IbudoDiagnostics
@testable import IbudoServices
import Testing

@Suite("FileWatchDiagnosticsSwiftPMTests")
struct FileWatchDiagnosticsSwiftPMTests {
  @Test
  func traceMetadataUsesBoundedWatchScopeAndEventAttributes() throws {
    let scope = try Self.treeScope(rootPath: "/Users/example/secret-project")
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: .changed,
      changedPaths: ["/Users/example/secret-project/Sources/App.swift"],
      generation: LocalFileWatchGeneration(7)
    )
    let key = try FileWatchRefreshKey.treeDirectory(FileWatchTreeRefreshKey(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      panelMode: .files,
      rootPath: "/Users/example/secret-project",
      directoryPath: "/Users/example/secret-project/Sources",
      sourcePaneContentID: "pane-terminal",
    ))

    let metadata = FileWatchDiagnostics.traceMetadata(
      scope: scope,
      event: event,
      refreshKey: key,
      coalescedCount: 3,
      durationMS: 42,
      diagnosticCode: "file_watch.refresh_failed"
    )

    #expect(String(describing: metadata).contains("secret-project") == false)
    #expect(String(describing: metadata).contains("App.swift") == false)
  }

  @Test
  func previewTraceMetadataIncludesPaneIDWithoutRawPaths() throws {
    let location = try LocalFileLocation(
      path: "/Users/example/private/README.md",
      rootPath: "/Users/example/private"
    )
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: location),
      recoveryRootPath: "/Users/example/private"
    )

    let metadata = FileWatchDiagnostics.traceMetadata(
      scope: scope,
      event: nil,
      refreshKey: FileWatchRefreshKey.previewPane(FileWatchPreviewRefreshKey(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-preview",
        location: .local(location)
      ))
    )

    #expect(String(describing: metadata).contains("private") == false)
    #expect(String(describing: metadata).contains("README.md") == false)
  }

  private static func treeScope(rootPath: String) throws -> LocalFileWatchScope {
    try .treeRoot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: rootPath,
      sourcePaneContentID: "pane-terminal"
    )
  }
}
