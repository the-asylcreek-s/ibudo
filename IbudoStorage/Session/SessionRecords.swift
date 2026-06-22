import Foundation

public struct SessionWindowRow: Equatable, Sendable {
  public let id: String
  public let selectedWorkspaceID: String
  public let payload: String
  public let updatedAt: Date

  public init(
    id: String,
    selectedWorkspaceID: String = "base",
    payload: String,
    updatedAt: Date
  ) {
    self.id = id
    self.selectedWorkspaceID = selectedWorkspaceID
    self.payload = payload
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionWindowRow {
    SessionWindowRow(
      id: id,
      selectedWorkspaceID: selectedWorkspaceID,
      payload: payload,
      updatedAt: updatedAt
    )
  }
}

public struct SessionWorkspaceRow: Equatable, Sendable {
  public let id: String
  public let windowID: String
  public let position: Int
  public let payload: String
  public let updatedAt: Date

  public init(
    id: String,
    windowID: String,
    position: Int,
    payload: String,
    updatedAt: Date
  ) {
    self.id = id
    self.windowID = windowID
    self.position = position
    self.payload = payload
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionWorkspaceRow {
    SessionWorkspaceRow(
      id: id,
      windowID: windowID,
      position: position,
      payload: payload,
      updatedAt: updatedAt
    )
  }
}

public struct SessionWorkspaceTabRow: Equatable, Sendable {
  public let id: String
  public let windowID: String
  public let workspaceID: String
  public let position: Int
  public let payload: String
  public let updatedAt: Date

  public init(
    id: String,
    windowID: String,
    workspaceID: String = "base",
    position: Int,
    payload: String,
    updatedAt: Date
  ) {
    self.id = id
    self.windowID = windowID
    self.workspaceID = workspaceID
    self.position = position
    self.payload = payload
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionWorkspaceTabRow {
    SessionWorkspaceTabRow(
      id: id,
      windowID: windowID,
      workspaceID: workspaceID,
      position: position,
      payload: payload,
      updatedAt: updatedAt
    )
  }
}

public struct SessionPaneTabRow: Equatable, Sendable {
  public let id: String
  public let workspaceTabID: String
  public let position: Int
  public let kind: String
  public let payload: String
  public let updatedAt: Date

  public init(
    id: String,
    workspaceTabID: String,
    position: Int,
    kind: String,
    payload: String,
    updatedAt: Date
  ) {
    self.id = id
    self.workspaceTabID = workspaceTabID
    self.position = position
    self.kind = kind
    self.payload = payload
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: id,
      workspaceTabID: workspaceTabID,
      position: position,
      kind: kind,
      payload: payload,
      updatedAt: updatedAt
    )
  }
}

public struct SessionLayoutSnapshotRow: Equatable, Sendable {
  public let workspaceTabID: String
  public let layoutVersion: Int
  public let payload: String
  public let updatedAt: Date

  public init(
    workspaceTabID: String,
    layoutVersion: Int,
    payload: String,
    updatedAt: Date
  ) {
    self.workspaceTabID = workspaceTabID
    self.layoutVersion = layoutVersion
    self.payload = payload
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionLayoutSnapshotRow {
    SessionLayoutSnapshotRow(
      workspaceTabID: workspaceTabID,
      layoutVersion: layoutVersion,
      payload: payload,
      updatedAt: updatedAt
    )
  }
}

public struct SessionRowSnapshot: Equatable, Sendable {
  public var windows: [SessionWindowRow]
  public var workspaces: [SessionWorkspaceRow]
  public var workspaceTabs: [SessionWorkspaceTabRow]
  public var paneTabs: [SessionPaneTabRow]
  public var layoutSnapshots: [SessionLayoutSnapshotRow]
  public var updatedAt: Date

  public init(
    windows: [SessionWindowRow],
    workspaces: [SessionWorkspaceRow] = [],
    workspaceTabs: [SessionWorkspaceTabRow],
    paneTabs: [SessionPaneTabRow],
    layoutSnapshots: [SessionLayoutSnapshotRow],
    updatedAt: Date
  ) {
    self.windows = windows
    self.workspaces = workspaces
    self.workspaceTabs = workspaceTabs
    self.paneTabs = paneTabs
    self.layoutSnapshots = layoutSnapshots
    self.updatedAt = updatedAt
  }

  public func withUpdatedAt(_ updatedAt: Date) -> SessionRowSnapshot {
    SessionRowSnapshot(
      windows: windows.map { $0.withUpdatedAt(updatedAt) },
      workspaces: workspaces.map { $0.withUpdatedAt(updatedAt) },
      workspaceTabs: workspaceTabs.map { $0.withUpdatedAt(updatedAt) },
      paneTabs: paneTabs.map { $0.withUpdatedAt(updatedAt) },
      layoutSnapshots: layoutSnapshots.map { $0.withUpdatedAt(updatedAt) },
      updatedAt: updatedAt
    )
  }
}
