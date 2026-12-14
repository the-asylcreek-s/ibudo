import Foundation
import IbudoCore

public struct LocalFileTreeListRequest: Sendable, Equatable {
  private let payload: Payload
  public var filters: FileTreeFilters

  public init(identity: FileTreeRequestIdentity, filters: FileTreeFilters = FileTreeFilters()) {
    self.payload = .validated(identity)
    self.filters = filters
  }

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    panelMode: PanelModeID,
    rootPath: String,
    directoryPath: String,
    sourcePaneContentID: PaneContentID,
    contextGeneration: FileTreeContextGeneration,
    requestID: FileTreeRequestID,
    filters: FileTreeFilters = FileTreeFilters()
  ) {
    self.payload = .raw(
      RawPayload(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        panelMode: panelMode,
        rootPath: rootPath,
        directoryPath: directoryPath,
        sourcePaneContentID: sourcePaneContentID,
        contextGeneration: contextGeneration,
        requestID: requestID
      )
    )
    self.filters = filters
  }

  public var identity: FileTreeRequestIdentity? {
    guard case .validated(let identity) = payload else {
      return nil
    }
    return identity
  }

  public var workspaceID: WorkspaceID { rawPayload.workspaceID }
  public var workspaceTabID: WorkspaceTabID { rawPayload.workspaceTabID }
  public var panelMode: PanelModeID { rawPayload.panelMode }
  public var rootPath: String { rawPayload.rootPath }
  public var directoryPath: String { rawPayload.directoryPath }
  public var sourcePaneContentID: PaneContentID { rawPayload.sourcePaneContentID }
  public var contextGeneration: FileTreeContextGeneration { rawPayload.contextGeneration }
  public var requestID: FileTreeRequestID { rawPayload.requestID }

  private var rawPayload: RawPayload {
    switch payload {
    case .validated(let identity):
      RawPayload(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        panelMode: identity.panelMode,
        rootPath: identity.rootPath,
        directoryPath: identity.directoryPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        contextGeneration: identity.contextGeneration,
        requestID: identity.requestID
      )
    case .raw(let rawPayload):
      rawPayload
    }
  }

  private enum Payload: Sendable, Equatable {
    case validated(FileTreeRequestIdentity)
    case raw(RawPayload)
  }

  private struct RawPayload: Sendable, Equatable {
    var workspaceID: WorkspaceID
    var workspaceTabID: WorkspaceTabID
    var panelMode: PanelModeID
    var rootPath: String
    var directoryPath: String
    var sourcePaneContentID: PaneContentID
    var contextGeneration: FileTreeContextGeneration
    var requestID: FileTreeRequestID
  }
}

public struct LocalFileTreeListResult: Sendable, Equatable {
  public var identity: FileTreeRequestIdentity?
  public var state: FileTreeDirectoryState
  public var diagnostics: LocalFileTreeDiagnostics

  public init(
    identity: FileTreeRequestIdentity?,
    state: FileTreeDirectoryState,
    diagnostics: LocalFileTreeDiagnostics
  ) {
    self.identity = identity
    self.state = state
    self.diagnostics = diagnostics
  }
}
