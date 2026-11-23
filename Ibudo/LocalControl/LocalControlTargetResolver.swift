import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
struct LocalControlResolvedTarget {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let tabStore: WorkspaceTabStore
  let paneID: PaneContentID?
  let focusedPaneIDAtResolution: PaneContentID?
  let actionContext: ActionContextSnapshot
  let canonicalTargetHandles: [String: String]
}

@MainActor
struct LocalControlTargetResolver {
  let workspaceStore: WorkspaceStore
  let identity: LocalControlRuntimeIdentity
  var confirmationOwner: LocalControlConfirmationBinding.Owner = .local
  var terminalContextProviders: @MainActor () -> TerminalContextProviderStoreSnapshot = {
    TerminalContextProviderStore().snapshot()
  }

  func resolve(
    address: LocalControlAddress?,
    freshness: LocalControlFreshnessRequirement
  ) -> Result<LocalControlResolvedTarget, LocalControlRequestError> {
    do {
      let target = try resolveTarget(address: address, freshness: freshness)
      try validateFreshness(address: address, target: target, freshness: freshness)
      return .success(target)
    } catch let error as LocalControlRequestError {
      return .failure(error)
    } catch {
      return .failure(LocalControlRequestError(code: .internalError))
    }
  }

  private func resolveTarget(
    address: LocalControlAddress?,
    freshness: LocalControlFreshnessRequirement
  ) throws -> LocalControlResolvedTarget {
    try resolveWindow(address?.window)
    let paneOwner = address?.pane.flatMap {
      raw -> (workspaceID: WorkspaceID, tabID: WorkspaceTabID)? in
      guard case .pane(let id)? = try? LocalControlHandle.parse(raw),
        let owner = workspaceStore.workspace(containingPaneContentID: PaneContentID(id)),
        let tabID = owner.workspaceTabID
      else { return nil }
      return (owner.workspaceID, tabID)
    }
    let tabOwner = address?.workspaceTab.flatMap { raw -> WorkspaceID? in
      guard case .tab(let id)? = try? LocalControlHandle.parse(raw) else { return nil }
      return workspaceStore.workspace(containingTabID: WorkspaceTabID(id))?.workspaceID
    }
    let owningWorkspace = tabOwner ?? paneOwner?.workspaceID
    let workspace = try resolveWorkspace(
      address?.workspace
        ?? owningWorkspace.map { LocalControlHandle.workspace($0.rawValue).rawValue })
    let tab = try resolveTab(
      address?.workspaceTab ?? paneOwner.map { LocalControlHandle.tab($0.tabID.rawValue).rawValue },
      in: workspace)
    let pane = try resolvePane(
      address?.pane,
      in: tab.record,
      defaultToFocusedPane: freshness.defaultsToFocusedPane
    )
    let workspaceContext = WorkspaceActionContext(
      id: workspace.record.id,
      index: workspace.record.displayIndex,
      name: workspace.record.name
    )
    let providers = terminalContextProviders()
    var context = workspace.record.tabStore.actionContext(
      tabID: tab.record.id,
      workspace: workspaceContext,
      terminalContextProviders: providers
    )
    if let pane {
      let resolvedPaneContext = paneContext(
        for: pane.record,
        workspaceID: workspace.record.id,
        workspaceTabID: tab.record.id,
        providers: providers
      )
      context.deliveryTargetPane = resolvedPaneContext
      context.lastTerminalLikePane =
        pane.record.kind.isTerminalLike
        ? terminalLikeContext(
          for: pane.record,
          workspaceID: workspace.record.id,
          workspaceTabID: tab.record.id,
          providers: providers
        )
        : context.lastTerminalLikePane
    }
    return LocalControlResolvedTarget(
      workspaceID: workspace.record.id,
      workspaceTabID: tab.record.id,
      tabStore: workspace.record.tabStore,
      paneID: pane?.record.id,
      focusedPaneIDAtResolution: tab.record.focusState.selectedPaneContentID,
      actionContext: context,
      canonicalTargetHandles: Self.canonicalHandles(
        workspaceID: workspace.record.id,
        tabID: tab.record.id,
        paneID: pane?.record.id
      )
    )
  }

  func resolveWindow(_ raw: String?) throws {
    guard let raw else {
      return
    }
    guard (try? LocalControlSelector.parse(raw)) == .windowMain else {
      throw LocalControlRequestError(
        code: .targetNotFound,
        diagnosticCode: "window_not_found"
      )
    }
  }

  private func resolveWorkspace(_ raw: String?) throws -> ResolvedWorkspace {
    if let raw {
      if let selector = try? LocalControlSelector.parse(raw) {
        switch selector {
        case .workspaceActive:
          return try selectedWorkspace()
        case .workspaceIndex(let index):
          let matches = workspaceStore.workspaces.filter { $0.displayIndex == index }
          guard
            let workspace = try onlyDisplayIndexMatch(
              matches,
              notFoundDiagnosticCode: "workspace_not_found",
              ambiguousDiagnosticCode: "workspace_selector_ambiguous"
            )
          else {
            throw LocalControlRequestError(
              code: .targetNotFound,
              diagnosticCode: "workspace_not_found"
            )
          }
          return ResolvedWorkspace(record: workspace)
        default:
          throw LocalControlRequestError(code: .invalidSelector)
        }
      }
      guard case .workspace(let id) = try LocalControlHandle.parse(raw) else {
        throw LocalControlRequestError(code: .invalidSelector)
      }
      guard let owner = workspaceStore.workspaceRuntimeOwner(for: WorkspaceID(id)),
        let workspace = workspaceStore.workspaces.first(where: { $0.id == owner.workspaceID })
      else {
        throw LocalControlRequestError(
          code: .staleTarget,
          diagnosticCode: "workspace_stale"
        )
      }
      return ResolvedWorkspace(record: workspace)
    }
    return try selectedWorkspace()
  }

  private func selectedWorkspace() throws -> ResolvedWorkspace {
    guard let workspace = workspaceStore.selectedWorkspace else {
      throw LocalControlRequestError(
        code: .targetNotFound,
        diagnosticCode: "workspace_not_found"
      )
    }
    return ResolvedWorkspace(record: workspace)
  }

  private func resolveTab(
    _ raw: String?,
    in workspace: ResolvedWorkspace
  ) throws -> ResolvedTab {
    if let raw {
      if let selector = try? LocalControlSelector.parse(raw) {
        switch selector {
        case .tabActive:
          return try selectedTab(in: workspace.record.tabStore)
        case .tabIndex(let index):
          let matches = workspace.record.tabStore.tabs.filter { $0.displayIndex == index }
          guard
            let tab = try onlyDisplayIndexMatch(
              matches,
              notFoundDiagnosticCode: "workspace_tab_not_found",
              ambiguousDiagnosticCode: "workspace_tab_selector_ambiguous"
            )
          else {
            throw LocalControlRequestError(
              code: .targetNotFound,
              diagnosticCode: "workspace_tab_not_found"
            )
          }
          return ResolvedTab(record: tab)
        default:
          throw LocalControlRequestError(code: .invalidSelector)
        }
      }
      guard case .tab(let id) = try LocalControlHandle.parse(raw) else {
        throw LocalControlRequestError(code: .invalidSelector)
      }
      guard let tab = workspace.record.tabStore.tabs.first(where: { $0.id == WorkspaceTabID(id) })
      else {
        throw LocalControlRequestError(
          code: .staleTarget,
          diagnosticCode: "workspace_tab_stale"
        )
      }
      return ResolvedTab(record: tab)
    }
    return try selectedTab(in: workspace.record.tabStore)
  }

  private func selectedTab(in store: WorkspaceTabStore) throws -> ResolvedTab {
    guard let tab = store.selectedTab else {
      throw LocalControlRequestError(
        code: .targetNotFound,
        diagnosticCode: "workspace_tab_not_found"
      )
    }
    return ResolvedTab(record: tab)
  }

  private func resolvePane(
    _ raw: String?,
    in tab: WorkspaceTabRecord,
    defaultToFocusedPane: Bool
  ) throws -> ResolvedPane? {
    guard let raw else {
      guard defaultToFocusedPane else {
        return nil
      }
      guard let paneID = tab.focusState.selectedPaneContentID,
        let pane = tab.paneContents.first(where: { $0.id == paneID })
      else {
        throw LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
      }
      return ResolvedPane(record: pane)
    }
    if let selector = try? LocalControlSelector.parse(raw) {
      switch selector {
      case .paneFocused:
        guard let paneID = tab.focusState.selectedPaneContentID,
          let pane = tab.paneContents.first(where: { $0.id == paneID })
        else {
          throw LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
        }
        return ResolvedPane(record: pane)
      case .paneLastTerminal:
        guard let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
          let pane = tab.paneContents.first(where: { $0.id == paneID })
        else {
          throw LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
        }
        return ResolvedPane(record: pane)
      case .paneIndex(let index):
        let matches = tab.paneContents.filter { $0.displayIndex == index }
        guard
          let pane = try onlyDisplayIndexMatch(
            matches,
            notFoundDiagnosticCode: "pane_not_found",
            ambiguousDiagnosticCode: "pane_selector_ambiguous"
          )
        else {
          throw LocalControlRequestError(code: .targetNotFound, diagnosticCode: "pane_not_found")
        }
        return ResolvedPane(record: pane)
      default:
        throw LocalControlRequestError(code: .invalidSelector)
      }
    }
    switch try LocalControlHandle.parse(raw) {
    case .pane(let id):
      guard let pane = tab.paneContents.first(where: { $0.id == PaneContentID(id) }) else {
        throw LocalControlRequestError(code: .staleTarget, diagnosticCode: "pane_stale")
      }
      return ResolvedPane(record: pane)
    case .slot:
      throw LocalControlRequestError(
        code: .invalidSelector,
        diagnosticCode: "slot_not_action_target"
      )
    default:
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private func validateFreshness(
    address: LocalControlAddress?,
    target: LocalControlResolvedTarget,
    freshness: LocalControlFreshnessRequirement
  ) throws {
    guard freshness != .none else {
      return
    }
    guard let appBootID = address?.appBootID else {
      throw LocalControlRequestError(code: .invalidRequest, diagnosticCode: "missing_app_boot_id")
    }
    guard appBootID == identity.appBootID else {
      throw LocalControlRequestError(code: .staleRequest, diagnosticCode: "app_boot_id_mismatch")
    }
    if freshness == .paneTargetCurrentAppBoot {
      _ = try resolvedOriginIdentity(address: address, requiresPane: true)
      return
    }
    guard let contextGeneration = address?.contextGeneration else {
      throw LocalControlRequestError(
        code: .invalidRequest,
        diagnosticCode: "missing_context_generation"
      )
    }
    guard contextGeneration == identity.contextGeneration else {
      throw LocalControlRequestError(
        code: .staleRequest,
        diagnosticCode: "context_generation_mismatch"
      )
    }
    switch freshness {
    case .none:
      return
    case .workspaceTab:
      _ = try resolvedOriginIdentity(address: address, requiresPane: false)
    case .paneTarget, .paneTargetCurrentAppBoot:
      _ = try resolvedOriginIdentity(address: address, requiresPane: true)
    case .originPane:
      let origin = try resolvedOriginIdentity(address: address, requiresPane: true)
      try validateOriginFreshness(origin)
    }
  }

  private func resolvedOriginIdentity(
    address: LocalControlAddress?,
    requiresPane: Bool
  ) throws -> LocalControlOriginIdentity {
    let originWorkspaceID = try requiredOriginWorkspaceID(
      explicit: address?.originWorkspace,
      fallback: address?.workspace
    )
    guard let workspace = workspaceStore.workspaces.first(where: { $0.id == originWorkspaceID })
    else {
      throw LocalControlRequestError(
        code: .staleRequest,
        diagnosticCode: "origin_workspace_mismatch"
      )
    }
    let originWorkspaceTabID = try requiredOriginWorkspaceTabID(
      explicit: address?.originWorkspaceTab,
      fallback: address?.workspaceTab
    )
    guard
      let tab = workspace.tabStore.tabs.first(where: { $0.id == originWorkspaceTabID })
    else {
      throw LocalControlRequestError(
        code: .staleRequest,
        diagnosticCode: "origin_workspace_tab_mismatch"
      )
    }
    guard requiresPane else {
      return LocalControlOriginIdentity(
        workspaceID: originWorkspaceID,
        workspaceTabID: originWorkspaceTabID,
        paneID: nil
      )
    }
    let originPaneID = try requiredOriginPaneID(
      explicit: address?.originPane,
      fallback: address?.pane
    )
    guard tab.paneContents.contains(where: { $0.id == originPaneID }) else {
      throw LocalControlRequestError(
        code: .staleRequest,
        diagnosticCode: "origin_pane_mismatch"
      )
    }
    return LocalControlOriginIdentity(
      workspaceID: originWorkspaceID,
      workspaceTabID: originWorkspaceTabID,
      paneID: originPaneID
    )
  }

  private func requiredOriginWorkspaceID(
    explicit: String?,
    fallback: String?
  ) throws -> WorkspaceID {
    if let explicit {
      return try realWorkspaceID(from: explicit)
    }
    guard let id = try fallback.flatMap({ try realWorkspaceIDIfNotSelector(from: $0) }) else {
      throw LocalControlRequestError(
        code: .invalidRequest,
        diagnosticCode: "missing_origin_workspace"
      )
    }
    return id
  }

  private func requiredOriginWorkspaceTabID(
    explicit: String?,
    fallback: String?
  ) throws -> WorkspaceTabID {
    if let explicit {
      return try realWorkspaceTabID(from: explicit)
    }
    guard let id = try fallback.flatMap({ try realWorkspaceTabIDIfNotSelector(from: $0) }) else {
      throw LocalControlRequestError(
        code: .invalidRequest,
        diagnosticCode: "missing_origin_workspace_tab"
      )
    }
    return id
  }

  private func requiredOriginPaneID(
    explicit: String?,
    fallback: String?
  ) throws -> PaneContentID {
    if let explicit {
      return try realPaneID(from: explicit)
    }
    guard let id = try fallback.flatMap({ try realPaneIDIfNotSelector(from: $0) }) else {
      throw LocalControlRequestError(code: .invalidRequest, diagnosticCode: "missing_origin_pane")
    }
    return id
  }

  private func realWorkspaceIDIfNotSelector(from raw: String) throws -> WorkspaceID? {
    if isSelector(raw) {
      return nil
    }
    return try realWorkspaceID(from: raw)
  }

  private func realWorkspaceTabIDIfNotSelector(from raw: String) throws -> WorkspaceTabID? {
    if isSelector(raw) {
      return nil
    }
    return try realWorkspaceTabID(from: raw)
  }

  private func realPaneIDIfNotSelector(from raw: String) throws -> PaneContentID? {
    if isSelector(raw) {
      return nil
    }
    return try realPaneID(from: raw)
  }

  func realWorkspaceID(from raw: String) throws -> WorkspaceID {
    guard !isSelector(raw), case .workspace(let id) = try LocalControlHandle.parse(raw) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
    return WorkspaceID(id)
  }

  func realWorkspaceTabID(from raw: String) throws -> WorkspaceTabID {
    guard !isSelector(raw), case .tab(let id) = try LocalControlHandle.parse(raw) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
    return WorkspaceTabID(id)
  }

  private func realPaneID(from raw: String) throws -> PaneContentID {
    guard !isSelector(raw), case .pane(let id) = try LocalControlHandle.parse(raw) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }
    return PaneContentID(id)
  }

  private func isSelector(_ raw: String) -> Bool {
    (try? LocalControlSelector.parse(raw)) != nil
  }

  private func onlyDisplayIndexMatch<T>(
    _ matches: [T],
    notFoundDiagnosticCode: String,
    ambiguousDiagnosticCode: String
  ) throws -> T? {
    switch matches.count {
    case 0:
      throw LocalControlRequestError(
        code: .targetNotFound,
        diagnosticCode: notFoundDiagnosticCode
      )
    case 1:
      return matches[0]
    default:
      throw LocalControlRequestError(
        code: .ambiguousTarget,
        diagnosticCode: ambiguousDiagnosticCode
      )
    }
  }

  private func validateOriginFreshness(_ origin: LocalControlOriginIdentity) throws {
    guard let paneID = origin.paneID else {
      throw LocalControlRequestError(code: .invalidRequest, diagnosticCode: "missing_origin_pane")
    }
    if workspaceStore.selectedWorkspaceID == origin.workspaceID,
      let workspace = workspaceStore.workspaces.first(where: { $0.id == origin.workspaceID }),
      workspace.tabStore.selectedTabID == origin.workspaceTabID,
      workspace.tabStore.selectedTab?.focusState.selectedPaneContentID == paneID
    {
      return
    }
    guard let observation = identity.focusObservation(for: paneID) else {
      throw LocalControlRequestError(code: .staleRequest, diagnosticCode: "origin_focus_mismatch")
    }
    guard observation.workspaceID == origin.workspaceID,
      observation.workspaceTabID == origin.workspaceTabID
    else {
      throw LocalControlRequestError(code: .staleRequest, diagnosticCode: "origin_focus_mismatch")
    }
    guard identity.now().timeIntervalSince(observation.observedAt) <= 2 else {
      throw LocalControlRequestError(code: .staleRequest, diagnosticCode: "origin_focus_stale")
    }
  }

  private func paneContext(
    for pane: PaneContentRecord,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    providers: TerminalContextProviderStoreSnapshot
  ) -> PaneActionContext {
    let terminalContext =
      pane.kind.isTerminalLike
      ? TerminalContextResolver.resolve(
        pane: pane,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        providers: providers,
        now: identity.now()
      )
      : nil
    return PaneActionContext(
      id: pane.id,
      index: pane.displayIndex,
      kind: pane.kind,
      title: pane.effectiveTitle,
      localCWD: terminalContext?.localCWD,
      remoteCWD: terminalContext?.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  private func terminalLikeContext(
    for pane: PaneContentRecord,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    providers: TerminalContextProviderStoreSnapshot
  ) -> TerminalLikeActionContext {
    let terminalContext = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      providers: providers,
      now: identity.now()
    )
    return TerminalLikeActionContext(
      id: pane.id,
      localCWD: terminalContext.localCWD,
      remoteCWD: terminalContext.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  static func canonicalHandles(
    workspaceID: WorkspaceID,
    tabID: WorkspaceTabID,
    paneID: PaneContentID?
  ) -> [String: String] {
    var handles = [
      "window": LocalControlHandle.window("main").rawValue,
      "workspace": LocalControlHandle.workspace(workspaceID.rawValue).rawValue,
      "workspace_tab": LocalControlHandle.tab(tabID.rawValue).rawValue,
    ]
    if let paneID {
      handles["pane"] = LocalControlHandle.pane(paneID.rawValue).rawValue
    }
    return handles
  }
}

enum LocalControlFreshnessRequirement: Equatable {
  case none
  case workspaceTab
  case paneTarget
  case paneTargetCurrentAppBoot
  case originPane

  var defaultsToFocusedPane: Bool {
    switch self {
    case .paneTarget, .paneTargetCurrentAppBoot, .originPane:
      true
    case .none, .workspaceTab:
      false
    }
  }
}

private struct ResolvedWorkspace {
  let record: WorkspaceRecord
}

private struct ResolvedTab {
  let record: WorkspaceTabRecord
}

private struct ResolvedPane {
  let record: PaneContentRecord
}

private struct LocalControlOriginIdentity {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let paneID: PaneContentID?
}
