import Foundation
import IbudoCore
import Testing

@Suite("LocalFileWatchContractSwiftPMTests")
struct LocalFileWatchContractSwiftPMTests {
  @Test
  func treeScopeNormalizesLocalRootAndCarriesTypedIdentity() throws {
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project/../project",
      sourcePaneContentID: "pane-1"
    )

    #expect(scope.workspaceID == "workspace-1")
    #expect(scope.workspaceTabID == "tab-1")
    #expect(scope.watchRootPath == "/tmp/project")
    let expectedScope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project",
      sourcePaneContentID: "pane-1"
    )

    #expect(scope == expectedScope)
  }

  @Test
  func treeScopeRejectsInvalidWatchRootsBeforeSubscription() {
    #expect(throws: LocalFileWatchValidationError.remotePath) {
      try LocalFileWatchScope.treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "ssh://prod/srv/app",
        sourcePaneContentID: "pane-1"
      )
    }
    #expect(throws: LocalFileWatchValidationError.relativePath) {
      try LocalFileWatchScope.treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "Sources",
        sourcePaneContentID: "pane-1"
      )
    }
    #expect(throws: LocalFileWatchValidationError.nulByte) {
      try LocalFileWatchScope.treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/tmp/a\u{0}b",
        sourcePaneContentID: "pane-1"
      )
    }
    #expect(throws: LocalFileWatchValidationError.malformedPath) {
      try LocalFileWatchScope.treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "file:///tmp/project",
        sourcePaneContentID: "pane-1"
      )
    }
  }

  @Test
  func treeEventNormalizesAndRejectsOutsideRootPaths() throws {
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project",
      sourcePaneContentID: "pane-1"
    )
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: .changed,
      changedPaths: ["/tmp/project/Sources/../README.md"],
      generation: .initial.next()
    )

    #expect(event.changedPaths == ["/tmp/project/README.md"])
    #expect(event.generation == LocalFileWatchGeneration(1))

    #expect(throws: LocalFileWatchValidationError.outsideRoot) {
      try LocalFileWatchEvent(
        scope: scope,
        kind: .changed,
        changedPaths: ["/tmp/other/README.md"],
        generation: .initial
      )
    }
  }

  @Test
  func previewScopeUsesCapturedLocationAndRecoveryRoot() throws {
    let location = try LocalFileLocation(path: "/tmp/project/README.md", rootPath: "/tmp/project")
    let context = FilePreviewPaneContext(location: location)
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: context,
      recoveryRootPath: "/tmp/project/../project"
    )

    #expect(scope.workspaceID == "workspace-1")
    #expect(scope.workspaceTabID == "tab-1")
    #expect(scope.watchRootPath == "/tmp/project")
    let expectedScope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: context,
      recoveryRootPath: "/tmp/project"
    )

    #expect(scope == expectedScope)
  }

  @Test
  func previewScopeRejectsInvalidLocationAndRecoveryRoots() throws {
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      let location = try LocalFileLocation(path: "ssh://prod/srv/app.log")
      _ = try LocalFileWatchScope.previewPane(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        context: FilePreviewPaneContext(location: location),
        recoveryRootPath: "/tmp/project"
      )
    }

    let location = try LocalFileLocation(path: "/tmp/project/README.md")

    #expect(throws: LocalFileWatchValidationError.relativePath) {
      try LocalFileWatchScope.previewPane(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        context: FilePreviewPaneContext(location: location),
        recoveryRootPath: "project"
      )
    }
    #expect(throws: LocalFileWatchValidationError.nulByte) {
      try LocalFileWatchScope.previewPane(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        context: FilePreviewPaneContext(location: location),
        recoveryRootPath: "/tmp/pro\u{0}ject"
      )
    }
    #expect(throws: LocalFileWatchValidationError.malformedPath) {
      try LocalFileWatchScope.previewPane(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        paneID: "pane-1",
        context: FilePreviewPaneContext(location: location),
        recoveryRootPath: "file:///tmp/project"
      )
    }
  }

  @Test
  func previewEventAllowsWatchedFileParentAndRecoveryAncestorOnly() throws {
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: LocalFileLocation(path: "/tmp/project/README.md", rootPath: "/tmp/project")
      ),
      recoveryRootPath: "/tmp/project"
    )

    #expect(try LocalFileWatchEvent(
      scope: scope,
      kind: .changed,
      changedPaths: ["/tmp/project/README.md"],
      generation: .initial
    ).changedPaths == ["/tmp/project/README.md"])
    #expect(try LocalFileWatchEvent(
      scope: scope,
      kind: .removed,
      changedPaths: ["/tmp/project"],
      generation: .initial
    ).changedPaths == ["/tmp/project"])

    #expect(throws: LocalFileWatchValidationError.remotePath) {
      try LocalFileWatchEvent(scope: scope, kind: .changed, changedPaths: ["ssh://prod/a"], generation: .initial)
    }
    #expect(throws: LocalFileWatchValidationError.relativePath) {
      try LocalFileWatchEvent(scope: scope, kind: .changed, changedPaths: ["README.md"], generation: .initial)
    }
    #expect(throws: LocalFileWatchValidationError.nulByte) {
      try LocalFileWatchEvent(scope: scope, kind: .changed, changedPaths: ["/tmp/a\u{0}b"], generation: .initial)
    }
    #expect(throws: LocalFileWatchValidationError.malformedPath) {
      try LocalFileWatchEvent(scope: scope, kind: .changed, changedPaths: ["file:///tmp/project/README.md"], generation: .initial)
    }
    #expect(throws: LocalFileWatchValidationError.outsideRoot) {
      try LocalFileWatchEvent(scope: scope, kind: .changed, changedPaths: ["/tmp/project/Notes.md"], generation: .initial)
    }
  }

  @Test
  func previewEventAllowsIntermediateWatchedAncestorsButRejectsSiblings() throws {
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: LocalFileLocation(
          path: "/tmp/project/Sources/App/Feature/View.swift",
          rootPath: "/tmp/project"
        )
      ),
      recoveryRootPath: "/tmp/project"
    )

    #expect(try LocalFileWatchEvent(
      scope: scope,
      kind: .changed,
      changedPaths: ["/tmp/project/Sources/App"],
      generation: .initial
    ).changedPaths == ["/tmp/project/Sources/App"])

    #expect(throws: LocalFileWatchValidationError.outsideRoot) {
      try LocalFileWatchEvent(
        scope: scope,
        kind: .changed,
        changedPaths: ["/tmp/project/Sources/Other"],
        generation: .initial
      )
    }
  }

  @Test
  func watchFailureCarriesScopeReasonAndDiagnosticBoundary() throws {
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/tmp/project",
      sourcePaneContentID: "pane-1"
    )
    let failure = LocalFileWatchFailure(
      scope: scope,
      reason: .invalidPath,
      diagnosticCode: "invalid_scope",
      message: "Invalid watch root"
    )

    #expect(failure.scope == scope)
    #expect(failure.reason == .invalidPath)
    #expect(failure.diagnosticCode == "invalid_scope")
    #expect(failure.message == "Invalid watch root")
  }

  @Test
  func contractsRoundTripThroughCodable() throws {
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(location: LocalFileLocation(path: "/tmp/project/README.md")),
      recoveryRootPath: "/tmp/project"
    )
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: .rescan,
      changedPaths: ["/tmp/project"],
      generation: .initial.next()
    )

    let data = try JSONEncoder().encode(event)
    let decoded = try JSONDecoder().decode(LocalFileWatchEvent.self, from: data)

    #expect(decoded == event)
  }

  @Test
  func boundaryValuesAreHashableAcrossCodableRoundTrip() throws {
    let previewScope = try LocalFilePreviewWatchScope(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(location: LocalFileLocation(path: "/tmp/project/README.md")),
      recoveryRootPath: "/tmp/project"
    )
    let scope = LocalFileWatchScope.previewPane(previewScope)
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: .changed,
      changedPaths: ["/tmp/project/README.md"],
      generation: .initial
    )
    let failure = LocalFileWatchFailure(
      scope: scope,
      reason: .streamFailed,
      diagnosticCode: "stream_failed",
      message: "Stream failed"
    )

    let decodedPreviewScope = try JSONDecoder().decode(
      LocalFilePreviewWatchScope.self,
      from: JSONEncoder().encode(previewScope)
    )
    let decodedScope = try JSONDecoder().decode(
      LocalFileWatchScope.self,
      from: JSONEncoder().encode(scope)
    )
    let decodedEvent = try JSONDecoder().decode(
      LocalFileWatchEvent.self,
      from: JSONEncoder().encode(event)
    )
    let decodedFailure = try JSONDecoder().decode(
      LocalFileWatchFailure.self,
      from: JSONEncoder().encode(failure)
    )

    #expect(Set([previewScope, decodedPreviewScope]).count == 1)
    #expect(Set([scope, decodedScope]).count == 1)
    #expect(Set([event, decodedEvent]).count == 1)
    #expect(Set([failure, decodedFailure]).count == 1)
  }

  @Test
  func previewScopeIdentityIgnoresNonLocationPreviewContextState() throws {
    let location = try LocalFileLocation(path: "/tmp/project/README.md", rootPath: "/tmp/project")
    let textScope = try LocalFilePreviewWatchScope(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: location,
        mode: .text,
        scroll: FilePreviewScrollPosition(line: 12),
        selection: FilePreviewSelection(range: 1..<3),
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text)
      ),
      recoveryRootPath: "/tmp/project"
    )
    let imageScope = try LocalFilePreviewWatchScope(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneID: "pane-1",
      context: FilePreviewPaneContext(
        location: location,
        mode: .image,
        scroll: FilePreviewScrollPosition(line: 30),
        selection: nil,
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .image)
      ),
      recoveryRootPath: "/tmp/project"
    )

    #expect(textScope == imageScope)
    #expect(Set([textScope, imageScope]).count == 1)
  }

  @Test
  func eventAndFailureReasonRawValuesMatchPlanContract() {
    #expect(Set(LocalFileWatchEventKind.allCases.map(\.rawValue)) == [
      "changed",
      "created",
      "removed",
      "directoryChanges",
      "rescan",
      "unknown",
    ])
    #expect(Set(LocalFileWatchFailureReason.allCases.map(\.rawValue)) == [
      "startFailed",
      "streamFailed",
      "invalidPath",
      "unavailable",
    ])
  }
}
