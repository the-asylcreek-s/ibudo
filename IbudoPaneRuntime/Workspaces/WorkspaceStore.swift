import Foundation
import IbudoCore

@MainActor
public final class WorkspaceStore {
  public static let defaultWorkspaceID = WorkspaceID("base")

  public private(set) var workspaces: [WorkspaceRecord]
  public private(set) var selectedWorkspaceID: WorkspaceID

  private var idGenerator: WorkspaceIDGenerator
  private let ownedIDAllocator: WorkspaceStoreOwnedIDAllocator
  private let defaultTerminalCWD: String
  private weak var lifecycleRecorder: WorkspaceTabLifecycleRecording?
  private weak var workspaceLifecycleRecorder: WorkspaceLifecycleRecording?
  private weak var paneLifecycleRecorder: PaneContentLifecycleRecording?
  private var pendingDeletionPlans: [WorkspaceID: WorkspaceDeletionPlan] = [:]

  public var selectedWorkspace: WorkspaceRecord? {
    workspace(for: selectedWorkspaceID)
  }

  public var selectedTabStore: WorkspaceTabStore {
    selectedWorkspace?.tabStore ?? workspaces[0].tabStore
  }

  public init(
    idGenerator: WorkspaceIDGenerator = .uuid(),
    tabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane"),
    defaultTerminalCWD: String = NSHomeDirectory(),
    now: Date = Date(),
    lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
    workspaceLifecycleRecorder: WorkspaceLifecycleRecording? = nil,
    paneLifecycleRecorder: PaneContentLifecycleRecording? = nil
  ) {
    self.idGenerator = idGenerator
    self.lifecycleRecorder = lifecycleRecorder
    self.workspaceLifecycleRecorder = workspaceLifecycleRecorder
    self.paneLifecycleRecorder = paneLifecycleRecorder
    let ownedIDAllocator = WorkspaceStoreOwnedIDAllocator(
      tabIDGenerator: tabIDGenerator,
      paneContentIDGenerator: paneContentIDGenerator
    )
    self.ownedIDAllocator = ownedIDAllocator
    self.defaultTerminalCWD = defaultTerminalCWD

    let baseTabStore = WorkspaceTabStore(
      workspaceTabIDAllocator: { ownedIDAllocator.nextWorkspaceTabID() },
      paneContentIDAllocator: { ownedIDAllocator.nextPaneContentID() },
      defaultTerminalCWD: defaultTerminalCWD,
      now: now,
      lifecycleRecorder: lifecycleRecorder,
      paneLifecycleRecorder: paneLifecycleRecorder
    )
    let base = WorkspaceRecord(
      id: Self.defaultWorkspaceID,
      displayIndex: 1,
      name: "base",
      isDefault: true,
      tabStore: baseTabStore,
      createdAt: now,
      updatedAt: now
    )

    self.workspaces = [base]
    self.selectedWorkspaceID = Self.defaultWorkspaceID
  }

  @discardableResult
  public func createWorkspace(
    name: String? = nil,
    now: Date = Date()
  ) -> WorkspaceStoreCreateResult {
    let workspaceID = nextFreshWorkspaceID()
    let displayIndex = workspaces.count + 1
    let tabStore = WorkspaceTabStore(
      workspaceTabIDAllocator: { [ownedIDAllocator] in
        ownedIDAllocator.nextWorkspaceTabID()
      },
      paneContentIDAllocator: { [ownedIDAllocator] in
        ownedIDAllocator.nextPaneContentID()
      },
      defaultTerminalCWD: defaultTerminalCWD,
      now: now,
      lifecycleRecorder: lifecycleRecorder,
      paneLifecycleRecorder: paneLifecycleRecorder
    )
    let workspace = WorkspaceRecord(
      id: workspaceID,
      displayIndex: displayIndex,
      name: workspaceName(from: name, displayIndex: displayIndex),
      isDefault: false,
      tabStore: tabStore,
      createdAt: now,
      updatedAt: now
    )

    workspaces.append(workspace)
    reindexWorkspaces()
    selectedWorkspaceID = workspaceID
    workspaceLifecycleRecorder?.recordWorkspaceCreate(
      workspaceID: workspaceID,
      workspaceName: workspace.name,
      index: workspace.displayIndex,
      selectedTabID: workspace.tabStore.selectedTabID
    )
    return .created(workspaceID)
  }

  @discardableResult
  public func selectWorkspace(_ id: WorkspaceID) -> WorkspaceStoreSelectResult {
    guard workspace(for: id) != nil else {
      return .notFound(id)
    }

    selectedWorkspaceID = id
    recordWorkspaceSelect(id)
    return .selected(id)
  }

  @discardableResult
  public func selectNextWorkspace() -> WorkspaceStoreSelectResult {
    selectAdjacentWorkspace(offset: 1)
  }

  @discardableResult
  public func selectPreviousWorkspace() -> WorkspaceStoreSelectResult {
    selectAdjacentWorkspace(offset: -1)
  }

  @discardableResult
  public func renameWorkspace(
    _ id: WorkspaceID,
    name: String,
    now: Date = Date()
  ) -> WorkspaceStoreRenameResult {
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      return .invalidName
    }
    guard let workspace = workspace(for: id) else {
      return .notFound(id)
    }
    guard !workspace.isDefault else {
      return .protectedDefault(id)
    }

    workspace.rename(to: trimmedName, updatedAt: now)
    workspaceLifecycleRecorder?.recordWorkspaceRename(
      workspaceID: workspace.id,
      workspaceName: workspace.name,
      index: workspace.displayIndex,
      selectedTabID: workspace.tabStore.selectedTabID
    )
    return .renamed(id)
  }

  @_spi(WorkspaceLifecycle) public func deletionPlan(for id: WorkspaceID)
    -> WorkspaceStoreDeleteResult
  {
    guard let workspace = workspace(for: id) else {
      recordWorkspaceDeleteBlocked(id, diagnosticCode: "not_found")
      return .notFound(id)
    }
    guard !workspace.isDefault else {
      recordWorkspaceDeleteBlocked(workspace.id, diagnosticCode: "protected_default")
      return .protectedDefault(id)
    }

    workspaceLifecycleRecorder?.recordWorkspaceDeleteRequest(
      workspaceID: workspace.id,
      workspaceName: workspace.name,
      index: workspace.displayIndex,
      selectedTabID: workspace.tabStore.selectedTabID
    )
    let plan = WorkspaceDeletionPlan(
      workspaceID: workspace.id,
      workspaceTabIDs: workspace.tabStore.tabs.map(\.id),
      paneContentIDs: workspace.tabStore.tabs.flatMap(\.paneContents).map(\.id)
    )
    pendingDeletionPlans[workspace.id] = plan
    return .planned(plan)
  }

  public func recordDeleteBlocked(
    for id: WorkspaceID,
    diagnosticCode: String
  ) {
    recordWorkspaceDeleteBlocked(id, diagnosticCode: diagnosticCode)
  }

  @_spi(WorkspaceLifecycle) @discardableResult public func commitDeletion(
    _ plan: WorkspaceDeletionPlan
  ) -> WorkspaceDeletionCommitResult {
    guard let deletingIndex = workspaces.firstIndex(where: { $0.id == plan.workspaceID }) else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "not_found")
      return .notFound(plan.workspaceID)
    }
    let workspace = workspaces[deletingIndex]
    guard !workspace.isDefault else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "protected_default")
      return .protectedDefault(plan.workspaceID)
    }
    guard pendingDeletionPlans[workspace.id] == plan else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "stale_plan")
      return .stalePlan(plan.workspaceID)
    }
    guard workspace.tabStore.tabs.isEmpty else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "cleanup_incomplete")
      return .cleanupIncomplete(plan.workspaceID)
    }

    let deletedDisplayIndex = workspace.displayIndex
    let deletedSelectedTabID = workspace.tabStore.selectedTabID
    let wasSelected = selectedWorkspaceID == plan.workspaceID
    workspaces.remove(at: deletingIndex)
    pendingDeletionPlans[plan.workspaceID] = nil
    reindexWorkspaces()
    if wasSelected {
      selectedWorkspaceID = workspaces[max(deletingIndex - 1, 0)].id
    }
    workspaceLifecycleRecorder?.recordWorkspaceDelete(
      workspaceID: plan.workspaceID,
      workspaceName: workspace.name,
      index: deletedDisplayIndex,
      selectedTabID: deletedSelectedTabID
    )
    return .deleted(plan.workspaceID, selectedWorkspaceID: selectedWorkspaceID)
  }

  public func workspace(containingTabID tabID: WorkspaceTabID) -> WorkspaceRuntimeOwner? {
    for workspace in workspaces {
      if workspace.tabStore.tabs.contains(where: { $0.id == tabID }) {
        return WorkspaceRuntimeOwner(
          workspaceID: workspace.id,
          workspaceTabID: tabID,
          paneContentID: nil,
          tabStore: workspace.tabStore
        )
      }
    }

    return nil
  }

  public func workspace(containingPaneContentID paneContentID: PaneContentID) -> WorkspaceRuntimeOwner?
  {
    for workspace in workspaces {
      for tab in workspace.tabStore.tabs {
        if tab.paneContents.contains(where: { $0.id == paneContentID }) {
          return WorkspaceRuntimeOwner(
            workspaceID: workspace.id,
            workspaceTabID: tab.id,
            paneContentID: paneContentID,
            tabStore: workspace.tabStore
          )
        }
      }
    }

    return nil
  }

  private func workspace(for id: WorkspaceID) -> WorkspaceRecord? {
    workspaces.first { $0.id == id }
  }

  private func selectAdjacentWorkspace(offset: Int) -> WorkspaceStoreSelectResult {
    guard workspaces.count > 1 else {
      return .singleWorkspace(selectedWorkspaceID)
    }
    guard let selectedIndex = workspaces.firstIndex(where: { $0.id == selectedWorkspaceID }) else {
      return .notFound(selectedWorkspaceID)
    }

    let nextIndex = (selectedIndex + offset + workspaces.count) % workspaces.count
    return selectWorkspace(workspaces[nextIndex].id)
  }

  private func recordWorkspaceSelect(_ id: WorkspaceID) {
    guard let workspace = workspace(for: id) else {
      return
    }
    workspaceLifecycleRecorder?.recordWorkspaceSelect(
      workspaceID: workspace.id,
      workspaceName: workspace.name,
      index: workspace.displayIndex,
      selectedTabID: workspace.tabStore.selectedTabID
    )
  }

  private func recordWorkspaceDeleteBlocked(
    _ id: WorkspaceID,
    diagnosticCode: String
  ) {
    let workspace = workspace(for: id)
    workspaceLifecycleRecorder?.recordWorkspaceDeleteBlocked(
      workspaceID: id,
      workspaceName: workspace?.name,
      index: workspace?.displayIndex,
      selectedTabID: workspace?.tabStore.selectedTabID,
      diagnosticCode: diagnosticCode
    )
  }

  private func nextFreshWorkspaceID() -> WorkspaceID {
    let usedIDs = Set(workspaces.map(\.id))
    for _ in 0..<128 {
      let candidate = idGenerator.nextID()
      if !usedIDs.contains(candidate) {
        return candidate
      }
    }

    var fallback = WorkspaceID(UUID().uuidString)
    while usedIDs.contains(fallback) {
      fallback = WorkspaceID(UUID().uuidString)
    }
    return fallback
  }

  private func workspaceName(from name: String?, displayIndex: Int) -> String {
    let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmedName.isEmpty ? "Workspace \(displayIndex)" : trimmedName
  }

  private func reindexWorkspaces() {
    for (offset, workspace) in workspaces.enumerated() {
      workspace.updateDisplayIndex(offset + 1)
    }
  }

}

public enum WorkspaceDeletionCommitResult: Equatable, Sendable {
  case deleted(WorkspaceID, selectedWorkspaceID: WorkspaceID)
  case protectedDefault(WorkspaceID)
  case notFound(WorkspaceID)
  case stalePlan(WorkspaceID)
  case cleanupIncomplete(WorkspaceID)
}

@MainActor
private final class WorkspaceStoreOwnedIDAllocator {
  private var tabIDGenerator: WorkspaceTabIDGenerator
  private var paneContentIDGenerator: PaneContentIDGenerator
  private var usedWorkspaceTabIDs: Set<WorkspaceTabID> = []
  private var usedPaneContentIDs: Set<PaneContentID> = []

  init(
    tabIDGenerator: WorkspaceTabIDGenerator,
    paneContentIDGenerator: PaneContentIDGenerator
  ) {
    self.tabIDGenerator = tabIDGenerator
    self.paneContentIDGenerator = paneContentIDGenerator
  }

  func nextWorkspaceTabID() -> WorkspaceTabID {
    for _ in 0..<128 {
      let candidate = tabIDGenerator.nextID()
      if usedWorkspaceTabIDs.insert(candidate).inserted {
        return candidate
      }
    }

    var fallback = WorkspaceTabID(UUID().uuidString)
    while !usedWorkspaceTabIDs.insert(fallback).inserted {
      fallback = WorkspaceTabID(UUID().uuidString)
    }
    return fallback
  }

  func nextPaneContentID() -> PaneContentID {
    for _ in 0..<128 {
      let candidate = paneContentIDGenerator.nextID()
      if usedPaneContentIDs.insert(candidate).inserted {
        return candidate
      }
    }

    var fallback = PaneContentID(UUID().uuidString)
    while !usedPaneContentIDs.insert(fallback).inserted {
      fallback = PaneContentID(UUID().uuidString)
    }
    return fallback
  }
}
