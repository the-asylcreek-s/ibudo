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

    #expect(metadata["workspace.id"] == .string("workspace-1"))
    #expect(metadata["workspace_tab.id"] == .string("tab-1"))
    #expect(metadata["scope.type"] == .string("panel"))
    #expect(metadata["refresh.key"] == .string("tree_directory"))
    #expect(metadata["generation"] == .number(7))
    #expect(metadata["event.kind"] == .string("changed"))
    #expect(metadata["changed_path.count"] == .number(1))
    #expect(metadata["coalesced.count"] == .number(3))
    #expect(metadata["duration.ms"] == .number(42))
    #expect(metadata["diagnostic.code"] == .string("file_watch.refresh_failed"))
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
        location: location
      ))
    )

    #expect(metadata["scope.type"] == .string("pane"))
    #expect(metadata["pane.id"] == .string("pane-preview"))
    #expect(metadata["refresh.key"] == .string("preview_pane"))
    #expect(String(describing: metadata).contains("private") == false)
    #expect(String(describing: metadata).contains("README.md") == false)
  }

  @Test
  func activityContextUsesPanelAndPreviewWatcherScopes() throws {
    let treeContext = FileWatchDiagnostics.activityContext(for: try Self.treeScope(rootPath: "/tmp/work"))

    #expect(treeContext.scopeType == .panel)
    #expect(treeContext.scopeID == PanelModeID.files.rawValue)
    #expect(treeContext.paneKind == nil)

    let location = try LocalFileLocation(path: "/tmp/work/README.md", rootPath: "/tmp/work")
    let previewScope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: location),
      recoveryRootPath: "/tmp/work"
    )
    let previewContext = FileWatchDiagnostics.activityContext(for: previewScope)

    #expect(previewContext.scopeType == .pane)
    #expect(previewContext.scopeID == "pane-preview")
    #expect(previewContext.paneID == "pane-preview")
    #expect(previewContext.paneKind == .filePreview)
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
