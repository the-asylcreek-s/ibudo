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

  public init(
    restoredWorkspaces: [RestoredWorkspaceRecord],
    selectedWorkspaceID: WorkspaceID,
    idGenerator: WorkspaceIDGenerator = .uuid(),
    tabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane"),
    defaultTerminalCWD: String = NSHomeDirectory(),
    now: Date = Date(),
    lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil,
    workspaceLifecycleRecorder: WorkspaceLifecycleRecording? = nil,
    paneLifecycleRecorder: PaneContentLifecycleRecording? = nil
  ) {
    let restoredShape = Self.normalizedRestoredShape(
      from: restoredWorkspaces,
      selectedWorkspaceID: selectedWorkspaceID,
      defaultTerminalCWD: defaultTerminalCWD,
      now: now
    )
    var workspaceIDGenerator = idGenerator
    workspaceIDGenerator.advance(
      toNextIndex: Self.nextNumericSuffix(
        after: restoredShape.workspaces.map(\.id.rawValue),
        prefix: "workspace-"
      )
    )
    self.idGenerator = workspaceIDGenerator
    self.lifecycleRecorder = lifecycleRecorder
    self.workspaceLifecycleRecorder = workspaceLifecycleRecorder
    self.paneLifecycleRecorder = paneLifecycleRecorder
    let ownedIDAllocator = WorkspaceStoreOwnedIDAllocator(
      tabIDGenerator: tabIDGenerator,
      paneContentIDGenerator: paneContentIDGenerator
    )
    ownedIDAllocator.register(restoredWorkspaces: restoredShape.workspaces)
    self.ownedIDAllocator = ownedIDAllocator
    self.defaultTerminalCWD = defaultTerminalCWD

    self.workspaces = []
    self.selectedWorkspaceID = restoredShape.selectedWorkspaceID
    self.workspaces = restoredShape.workspaces.map(makeRestoredWorkspace)
  }

  public func installRestoredWorkspaces(
    _ records: [RestoredWorkspaceRecord],
    savedTerminalDirectories: [PaneContentID: String] = [:],
    savedPaneTitles: [PaneContentID: String] = [:],
    savedWorkspaceTabTitles: [WorkspaceTabID: String] = [:],
    now: Date = Date()
  ) {
    let shape = Self.normalizedRestoredShape(
      from: records, selectedWorkspaceID: selectedWorkspaceID,
      defaultTerminalCWD: defaultTerminalCWD, now: now
    )
    let incomingIDs = Set(shape.workspaces.map(\.id))
    if !incomingIDs.contains(selectedWorkspaceID) {
      let preceding = workspaces.prefix { $0.id != selectedWorkspaceID }
      selectedWorkspaceID = preceding.last { incomingIDs.contains($0.id) }?.id
        ?? shape.selectedWorkspaceID
    }

    pendingDeletionPlans.removeAll()
    idGenerator.advance(
      toNextIndex: Self.nextNumericSuffix(
        after: shape.workspaces.map(\.id.rawValue), prefix: "workspace-")
    )
    ownedIDAllocator.register(restoredWorkspaces: shape.workspaces)

    let existing = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
    workspaces = shape.workspaces.map { record in
      guard let workspace = existing[record.id] else { return makeRestoredWorkspace(record) }
      workspace.rename(to: record.name, updatedAt: record.updatedAt)
      workspace.updateDisplayIndex(record.displayIndex)
      workspace.tabStore.installRestoredTabs(
        record.tabs, savedTerminalDirectories: savedTerminalDirectories,
        savedPaneTitles: savedPaneTitles, savedWorkspaceTabTitles: savedWorkspaceTabTitles)
      return workspace
    }
  }

  /// Session-stream entry points. They change one workspace at a time and never change the
  /// selected workspace except when the selected one is removed.
  @discardableResult
  public func addSessionWorkspace(_ record: RestoredWorkspaceRecord) -> Bool {
    guard workspace(for: record.id) == nil, !record.isDefault, !record.tabs.isEmpty else {
      return false
    }
    idGenerator.advance(
      toNextIndex: Self.nextNumericSuffix(after: [record.id.rawValue], prefix: "workspace-"))
    ownedIDAllocator.register(restoredWorkspaces: [record])
    workspaces.append(makeRestoredWorkspace(record))
    reindexWorkspaces()
    return true
  }

  @discardableResult
  public func renameSessionWorkspace(_ id: WorkspaceID, name: String, updatedAt: Date) -> Bool {
    guard let workspace = workspace(for: id), !workspace.isDefault else { return false }
    workspace.rename(to: name, updatedAt: updatedAt)
    return true
  }

  /// False for the base workspace and unknown ids. Selection follows `commitDeletion`.
  @discardableResult
  public func removeSessionWorkspace(_ id: WorkspaceID) -> Bool {
    guard let index = workspaces.firstIndex(where: { $0.id == id }), !workspaces[index].isDefault
    else { return false }
    workspaces.remove(at: index)
    pendingDeletionPlans[id] = nil
    reindexWorkspaces()
    if selectedWorkspaceID == id { selectedWorkspaceID = workspaces[max(index - 1, 0)].id }
    return true
  }

  /// Workspaces missing from `ids` keep their relative order after the listed ones.
  public func orderSessionWorkspaces(_ ids: [WorkspaceID]) {
    var remaining = Dictionary(
      workspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var ordered = ids.compactMap { remaining.removeValue(forKey: $0) }
    ordered += workspaces.filter { remaining[$0.id] != nil }
    workspaces = ordered
    reindexWorkspaces()
  }

  public func sessionPanes() -> [SessionPane] {
    workspaces.flatMap { workspace in
      workspace.tabStore.tabs.flatMap { tab in
        tab.paneContents.map { SessionPane(tabID: tab.id, content: $0) }
      }
    }
  }

  private func makeRestoredWorkspace(_ record: RestoredWorkspaceRecord) -> WorkspaceRecord {
    WorkspaceRecord(
      id: record.id,
      displayIndex: record.displayIndex,
      name: record.name,
      isDefault: record.isDefault,
      tabStore: WorkspaceTabStore(
        restoredTabs: record.tabs,
        selectedTabID: record.selectedTabID,
        workspaceTabIDAllocator: { [ownedIDAllocator] in ownedIDAllocator.nextWorkspaceTabID() },
        paneContentIDAllocator: { [ownedIDAllocator] in ownedIDAllocator.nextPaneContentID() },
        defaultTerminalCWD: defaultTerminalCWD,
        lifecycleRecorder: lifecycleRecorder,
        paneLifecycleRecorder: paneLifecycleRecorder
      ),
      createdAt: record.createdAt,
      updatedAt: record.updatedAt
    )
  }

  @discardableResult
  public func createWorkspace(
    name: String? = nil, id: WorkspaceID? = nil, tabID: WorkspaceTabID? = nil,
    paneID: PaneContentID? = nil, slotID: PaneSlotID? = nil,
    now: Date = Date()
  ) -> WorkspaceStoreCreateResult {
    let workspaceID = id ?? nextFreshWorkspaceID()
    let displayIndex = workspaces.count + 1
    let tabStore = WorkspaceTabStore(
      workspaceTabIDAllocator: { [ownedIDAllocator] in
        ownedIDAllocator.nextWorkspaceTabID()
      },
      paneContentIDAllocator: { [ownedIDAllocator] in
        ownedIDAllocator.nextPaneContentID()
      },
      initialTabID: tabID, initialPaneID: paneID, initialSlotID: slotID,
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

  @_spi(WorkspaceLifecycle) @discardableResult public func commitDeletionClosingTabs(
    _ plan: WorkspaceDeletionPlan
  ) -> WorkspaceDeletionCommitResult {
    guard let workspace = workspaces.first(where: { $0.id == plan.workspaceID }) else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "not_found")
      return .notFound(plan.workspaceID)
    }
    guard !workspace.isDefault else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "protected_default")
      return .protectedDefault(plan.workspaceID)
    }
    guard pendingDeletionPlans[workspace.id] == plan,
      workspace.tabStore.tabs.map(\.id) == plan.workspaceTabIDs,
      workspace.tabStore.tabs.flatMap(\.paneContents).map(\.id) == plan.paneContentIDs
    else {
      recordWorkspaceDeleteBlocked(plan.workspaceID, diagnosticCode: "stale_plan")
      return .stalePlan(plan.workspaceID)
    }

    workspace.tabStore.closeTabsForWorkspaceDeletion()
    return commitDeletion(plan)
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

  public func workspace(containingPaneContentID paneContentID: PaneContentID)
    -> WorkspaceRuntimeOwner?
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

  public func workspaceRuntimeOwner(for workspaceID: WorkspaceID) -> WorkspaceRuntimeOwner? {
    guard let workspace = workspace(for: workspaceID) else {
      return nil
    }
    return WorkspaceRuntimeOwner(
      workspaceID: workspace.id,
      workspaceTabID: workspace.tabStore.selectedTabID,
      paneContentID: nil,
      tabStore: workspace.tabStore
    )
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

  private static func normalizedRestoredShape(
    from restoredWorkspaces: [RestoredWorkspaceRecord],
    selectedWorkspaceID: WorkspaceID,
    defaultTerminalCWD: String,
    now: Date
  ) -> (workspaces: [RestoredWorkspaceRecord], selectedWorkspaceID: WorkspaceID) {
    let base = canonicalBase(
      from: restoredWorkspaces,
      defaultTerminalCWD: defaultTerminalCWD,
      now: now
    )
    var usedIDs: Set<WorkspaceID> = [base.id]
    let nonDefaultWorkspaces =
      restoredWorkspaces
      .filter { $0.id != Self.defaultWorkspaceID && !$0.isDefault }
      .sorted { lhs, rhs in
        if lhs.displayIndex == rhs.displayIndex {
          return lhs.id.rawValue < rhs.id.rawValue
        }
        return lhs.displayIndex < rhs.displayIndex
      }
      .compactMap { workspace -> RestoredWorkspaceRecord? in
        guard usedIDs.insert(workspace.id).inserted else {
          return nil
        }
        return nonDefaultWorkspace(
          from: workspace,
          displayIndex: workspace.displayIndex,
          defaultTerminalCWD: defaultTerminalCWD,
          now: now
        )
      }
    let compacted = ([base] + nonDefaultWorkspaces)
      .enumerated()
      .map { offset, workspace in
        restoredWorkspace(workspace, displayIndex: offset + 1)
      }
    let validSelection =
      compacted.contains { $0.id == selectedWorkspaceID }
      ? selectedWorkspaceID : Self.defaultWorkspaceID
    return (compacted, validSelection)
  }

  private static func canonicalBase(
    from restoredWorkspaces: [RestoredWorkspaceRecord],
    defaultTerminalCWD: String,
    now: Date
  ) -> RestoredWorkspaceRecord {
    if let base = restoredWorkspaces.first(where: { $0.id == Self.defaultWorkspaceID }) {
      return baseWorkspace(from: base, defaultTerminalCWD: defaultTerminalCWD, now: now)
    }
    if let flaggedBase = restoredWorkspaces.first(where: \.isDefault) {
      return baseWorkspace(
        from: flaggedBase,
        defaultTerminalCWD: defaultTerminalCWD,
        now: now
      )
    }
    return baseWorkspace(defaultTerminalCWD: defaultTerminalCWD, now: now)
  }

  private static func baseWorkspace(
    from restoredWorkspace: RestoredWorkspaceRecord,
    defaultTerminalCWD: String,
    now: Date
  )
    -> RestoredWorkspaceRecord
  {
    let fallback = baseWorkspace(defaultTerminalCWD: defaultTerminalCWD, now: now)
    return RestoredWorkspaceRecord(
      id: Self.defaultWorkspaceID,
      displayIndex: 1,
      name: "base",
      isDefault: true,
      selectedTabID: restoredWorkspace.tabs.isEmpty
        ? fallback.selectedTabID : restoredWorkspace.selectedTabID,
      tabs: restoredWorkspace.tabs.isEmpty ? fallback.tabs : restoredWorkspace.tabs,
      createdAt: restoredWorkspace.createdAt,
      updatedAt: restoredWorkspace.updatedAt
    )
  }

  private static func baseWorkspace(
    defaultTerminalCWD: String,
    now: Date
  ) -> RestoredWorkspaceRecord {
    emptyWorkspace(
      id: Self.defaultWorkspaceID,
      displayIndex: 1,
      name: "base",
      isDefault: true,
      defaultTerminalCWD: defaultTerminalCWD,
      now: now
    )
  }

  private static func nonDefaultWorkspace(
    from restoredWorkspace: RestoredWorkspaceRecord,
    displayIndex: Int,
    defaultTerminalCWD: String,
    now: Date
  ) -> RestoredWorkspaceRecord {
    let fallback = emptyWorkspace(
      id: restoredWorkspace.id,
      displayIndex: displayIndex,
      name: "Workspace \(displayIndex)",
      isDefault: false,
      defaultTerminalCWD: defaultTerminalCWD,
      now: now
    )
    return RestoredWorkspaceRecord(
      id: restoredWorkspace.id,
      displayIndex: displayIndex,
      name: restoredWorkspace.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? fallback.name : restoredWorkspace.name,
      isDefault: false,
      selectedTabID: restoredWorkspace.tabs.isEmpty
        ? fallback.selectedTabID : restoredWorkspace.selectedTabID,
      tabs: restoredWorkspace.tabs.isEmpty ? fallback.tabs : restoredWorkspace.tabs,
      createdAt: restoredWorkspace.createdAt,
      updatedAt: restoredWorkspace.updatedAt
    )
  }

  private static func emptyWorkspace(
    id: WorkspaceID,
    displayIndex: Int,
    name: String,
    isDefault: Bool,
    defaultTerminalCWD: String,
    now: Date
  ) -> RestoredWorkspaceRecord {
    let identity = restoredIdentitySuffix(for: id)
    let paneID = PaneContentID("pane-restored-\(identity)")
    let tabID = WorkspaceTabID("tab-restored-\(identity)")
    let slotID = PaneSlotID("slot-restored-\(identity)")
    let tab = WorkspaceTabRecord(
      id: tabID,
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
      paneContents: [
        PaneContentRecord(
          id: paneID,
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: defaultTerminalCWD),
          fallbackTitle: "Terminal 1"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: paneID,
        lastFocusedTerminalLikePaneContentID: paneID,
        focusHistory: [paneID]
      ),
      createdAt: now,
      updatedAt: now
    )
    return RestoredWorkspaceRecord(
      id: id,
      displayIndex: displayIndex,
      name: name,
      isDefault: isDefault,
      selectedTabID: tabID,
      tabs: [tab],
      createdAt: now,
      updatedAt: now
    )
  }

  private static func restoredIdentitySuffix(for id: WorkspaceID) -> String {
    let hexadecimalCharacters = Array("0123456789abcdef")
    let encoded = id.rawValue.utf8.flatMap { byte -> [Character] in
      [
        hexadecimalCharacters[Int(byte >> 4)],
        hexadecimalCharacters[Int(byte & 0x0f)],
      ]
    }
    return encoded.isEmpty ? "empty" : String(encoded)
  }

  private static func restoredWorkspace(
    _ workspace: RestoredWorkspaceRecord,
    displayIndex: Int
  ) -> RestoredWorkspaceRecord {
    RestoredWorkspaceRecord(
      id: workspace.id,
      displayIndex: displayIndex,
      name: workspace.name,
      isDefault: workspace.id == Self.defaultWorkspaceID,
      selectedTabID: workspace.selectedTabID,
      tabs: workspace.tabs,
      createdAt: workspace.createdAt,
      updatedAt: workspace.updatedAt
    )
  }

  fileprivate static func nextNumericSuffix(after ids: [String], prefix: String) -> Int {
    let maxSuffix =
      ids.compactMap { id -> Int? in
        guard id.hasPrefix(prefix) else { return nil }
        return Int(id.dropFirst(prefix.count))
      }.max() ?? 0
    return maxSuffix + 1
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

  func register(restoredWorkspaces: [RestoredWorkspaceRecord]) {
    let restoredTabs = restoredWorkspaces.flatMap(\.tabs)
    for tab in restoredTabs {
      usedWorkspaceTabIDs.insert(tab.id)
    }
    for paneID in restoredTabs.flatMap({ $0.paneContents.map(\.id) }) {
      usedPaneContentIDs.insert(paneID)
    }
    tabIDGenerator.advance(
      toNextIndex: WorkspaceStore.nextNumericSuffix(
        after: restoredTabs.map(\.id.rawValue),
        prefix: "tab-"
      )
    )
    paneContentIDGenerator.advance(
      toNextIndex: WorkspaceStore.nextNumericSuffix(
        after: restoredTabs.flatMap { $0.paneContents.map(\.id.rawValue) },
        prefix: "pane-"
      )
    )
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
