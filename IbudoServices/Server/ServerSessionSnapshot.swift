/// The stored rows on the session exchange. Payload and timestamp fields use SQLite text.
public struct ServerSessionSnapshot: Codable, Sendable {
  public let windows: [Window]
  public let workspaces: [Workspace]
  public let workspaceTabs: [WorkspaceTab]
  public let paneTabs: [PaneTab]
  public let layoutSnapshots: [Layout]

  public var isEmpty: Bool {
    windows.isEmpty && workspaces.isEmpty && workspaceTabs.isEmpty && paneTabs.isEmpty
      && layoutSnapshots.isEmpty
  }

  public init(
    windows: [Window], workspaces: [Workspace], workspaceTabs: [WorkspaceTab],
    paneTabs: [PaneTab], layoutSnapshots: [Layout]
  ) {
    self.windows = windows
    self.workspaces = workspaces
    self.workspaceTabs = workspaceTabs
    self.paneTabs = paneTabs
    self.layoutSnapshots = layoutSnapshots
  }

  public struct Window: Codable, Sendable {
    public let id: String
    public let selectedWorkspaceID: String
    public let payload: String
    public let updatedAt: String

    public init(
      id: String, selectedWorkspaceID: String, payload: String, updatedAt: String
    ) {
      self.id = id
      self.selectedWorkspaceID = selectedWorkspaceID
      self.payload = payload
      self.updatedAt = updatedAt
    }
  }

  public struct Workspace: Codable, Sendable {
    public let id: String
    public let windowID: String
    public let position: Int
    public let payload: String
    public let updatedAt: String

    public init(
      id: String, windowID: String, position: Int, payload: String, updatedAt: String
    ) {
      self.id = id
      self.windowID = windowID
      self.position = position
      self.payload = payload
      self.updatedAt = updatedAt
    }
  }

  public struct WorkspaceTab: Codable, Sendable {
    public let id: String
    public let windowID: String
    public let workspaceID: String
    public let position: Int
    public let payload: String
    public let updatedAt: String

    public init(
      id: String, windowID: String, workspaceID: String, position: Int, payload: String,
      updatedAt: String
    ) {
      self.id = id
      self.windowID = windowID
      self.workspaceID = workspaceID
      self.position = position
      self.payload = payload
      self.updatedAt = updatedAt
    }
  }

  public struct PaneTab: Codable, Sendable {
    public let id: String
    public let workspaceTabID: String
    public let position: Int
    public let kind: String
    public let payload: String
    public let updatedAt: String

    public init(
      id: String, workspaceTabID: String, position: Int, kind: String, payload: String,
      updatedAt: String
    ) {
      self.id = id
      self.workspaceTabID = workspaceTabID
      self.position = position
      self.kind = kind
      self.payload = payload
      self.updatedAt = updatedAt
    }
  }

  public struct Layout: Codable, Sendable {
    public let workspaceTabID: String
    public let layoutVersion: Int
    public let payload: String
    public let updatedAt: String

    public init(
      workspaceTabID: String, layoutVersion: Int, payload: String, updatedAt: String
    ) {
      self.workspaceTabID = workspaceTabID
      self.layoutVersion = layoutVersion
      self.payload = payload
      self.updatedAt = updatedAt
    }
  }
}
