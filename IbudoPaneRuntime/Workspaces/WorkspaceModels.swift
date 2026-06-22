import Foundation
import IbudoCore

public struct WorkspaceIDGenerator: Sendable {
  private var nextIndex: Int
  private let makeID: @Sendable (Int) -> WorkspaceID

  public init(makeID: @escaping @Sendable (Int) -> WorkspaceID) {
    self.nextIndex = 1
    self.makeID = makeID
  }

  public static func deterministic(prefix: String) -> WorkspaceIDGenerator {
    WorkspaceIDGenerator { index in
      WorkspaceID("\(prefix)-\(index)")
    }
  }

  public static func uuid() -> WorkspaceIDGenerator {
    WorkspaceIDGenerator { _ in
      WorkspaceID(UUID().uuidString)
    }
  }

  public mutating func nextID() -> WorkspaceID {
    let id = makeID(nextIndex)
    nextIndex += 1
    return id
  }

  public mutating func advance(toNextIndex minimumNextIndex: Int) {
    nextIndex = max(nextIndex, minimumNextIndex)
  }
}

public struct PaneContentIDGenerator: Sendable {
  private var nextIndex: Int
  private let makeID: @Sendable (Int) -> PaneContentID

  public init(makeID: @escaping @Sendable (Int) -> PaneContentID) {
    self.nextIndex = 1
    self.makeID = makeID
  }

  public static func deterministic(prefix: String) -> PaneContentIDGenerator {
    PaneContentIDGenerator { index in
      PaneContentID("\(prefix)-\(index)")
    }
  }

  public static func uuid() -> PaneContentIDGenerator {
    PaneContentIDGenerator { _ in
      PaneContentID(UUID().uuidString)
    }
  }

  public mutating func nextID() -> PaneContentID {
    let id = makeID(nextIndex)
    nextIndex += 1
    return id
  }

  public mutating func advance(toNextIndex minimumNextIndex: Int) {
    nextIndex = max(nextIndex, minimumNextIndex)
  }
}

@MainActor
public final class WorkspaceRecord: Identifiable {
  public let id: WorkspaceID
  public private(set) var displayIndex: Int
  public private(set) var name: String
  public let isDefault: Bool
  public let tabStore: WorkspaceTabStore
  public let createdAt: Date
  public private(set) var updatedAt: Date

  public init(
    id: WorkspaceID,
    displayIndex: Int,
    name: String,
    isDefault: Bool,
    tabStore: WorkspaceTabStore,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.displayIndex = displayIndex
    self.name = name
    self.isDefault = isDefault
    self.tabStore = tabStore
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  func rename(to name: String, updatedAt: Date) {
    self.name = name
    self.updatedAt = updatedAt
  }

  func updateDisplayIndex(_ displayIndex: Int) {
    self.displayIndex = displayIndex
  }
}

public enum WorkspaceStoreCreateResult: Equatable, Sendable {
  case created(WorkspaceID)
}

public enum WorkspaceStoreSelectResult: Equatable, Sendable {
  case selected(WorkspaceID)
  case notFound(WorkspaceID)
  case singleWorkspace(WorkspaceID)
}

public enum WorkspaceStoreRenameResult: Equatable, Sendable {
  case renamed(WorkspaceID)
  case invalidName
  case protectedDefault(WorkspaceID)
  case notFound(WorkspaceID)
}

public struct WorkspaceDeletionPlan: Equatable, Sendable {
  public let workspaceID: WorkspaceID
  public let workspaceTabIDs: [WorkspaceTabID]
  public let paneContentIDs: [PaneContentID]

  init(
    workspaceID: WorkspaceID,
    workspaceTabIDs: [WorkspaceTabID],
    paneContentIDs: [PaneContentID]
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabIDs = workspaceTabIDs
    self.paneContentIDs = paneContentIDs
  }
}

public enum WorkspaceDeletionCleanupResult: Equatable, Sendable {
  case cleanedUp
  case blocked(diagnosticCode: String)
}

public enum WorkspaceStoreDeleteResult: Equatable, Sendable {
  case planned(WorkspaceDeletionPlan)
  case protectedDefault(WorkspaceID)
  case notFound(WorkspaceID)
}

public struct RestoredWorkspaceRecord: Equatable, Sendable, Identifiable {
  public var id: WorkspaceID
  public var displayIndex: Int
  public var name: String
  public var isDefault: Bool
  public var selectedTabID: WorkspaceTabID
  public var tabs: [WorkspaceTabRecord]
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: WorkspaceID,
    displayIndex: Int,
    name: String,
    isDefault: Bool,
    selectedTabID: WorkspaceTabID,
    tabs: [WorkspaceTabRecord],
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.displayIndex = displayIndex
    self.name = name
    self.isDefault = isDefault
    self.selectedTabID = selectedTabID
    self.tabs = tabs
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public enum WorkspaceDeletionResult: Equatable, Sendable {
  case deleted(WorkspaceID, selectedWorkspaceID: WorkspaceID)
  case protectedDefault(WorkspaceID)
  case notFound(WorkspaceID)
  case stalePlan(WorkspaceID)
  case blocked(WorkspaceID, diagnosticCode: String)
}

@MainActor
public struct WorkspaceRuntimeOwner {
  public var workspaceID: WorkspaceID
  public var workspaceTabID: WorkspaceTabID?
  public var paneContentID: PaneContentID?
  public var tabStore: WorkspaceTabStore

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID?,
    paneContentID: PaneContentID?,
    tabStore: WorkspaceTabStore
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.tabStore = tabStore
  }
}
