import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
extension LocalControlEndpoint {
  func layoutResponse(_ request: LocalControlRequest) -> LocalControlResponse {
    do {
      let resolver = bridge.resolver
      try resolver.resolveWindow(request.address?.window)
      let workspaceID = try request.address?.workspace.map(resolver.realWorkspaceID)
      let tabID = try request.address?.workspaceTab.map(resolver.realWorkspaceTabID)
      guard request.address?.pane == nil else {
        throw LocalControlRequestError(code: .invalidSelector)
      }

      let workspaces = workspaceStore.workspaces.filter { workspace in
        (workspaceID == nil || workspace.id == workspaceID)
          && (tabID == nil || workspace.tabStore.tabs.contains { $0.id == tabID })
      }
      if workspaces.isEmpty, workspaceID != nil || tabID != nil {
        throw LocalControlRequestError(code: .targetNotFound)
      }
      var data: [String: LocalControlJSONValue] = [
        "context_generation": .number(Double(identity.contextGeneration)),
        "windows": .array([
          .object([
            "handle": .string(LocalControlHandle.window("main").rawValue),
            "focused_pane": workspaceStore.selectedWorkspace?.tabStore.selectedTab?
              .focusState.selectedPaneContentID.map(paneHandle) ?? .null,
            "workspaces": .array(workspaces.map { layoutWorkspace($0, tabID: tabID) }),
          ])
        ]),
      ]
      if workspaceID == nil, tabID == nil {
        let local = workspaceInventoryLocalStore ?? workspaceStore
        let sections = remoteServers()?.connectedWorkspaceSections(local: local)
          ?? [local.workspaceSwitcherModel().local]
        data["workspaces"] = .array(sections.flatMap { section in
          section.workspaces.map { workspace in
            .object([
              "workspace_id": .string(workspace.id.rawValue),
              "name": .string(workspace.name),
              "machine_id": .string(section.id),
              "machine_name": .string(section.name),
            ])
          }
        })
      }
      return .success(requestID: request.requestID, data: data)
    } catch let error as LocalControlRequestError {
      return failure(requestID: request.requestID, error: error)
    } catch {
      return .failure(requestID: request.requestID, code: .internalError)
    }
  }

  private func layoutWorkspace(
    _ workspace: WorkspaceRecord, tabID: WorkspaceTabID?
  ) -> LocalControlJSONValue {
    let isSelected = workspace.id == workspaceStore.selectedWorkspaceID
    return .object([
      "handle": .string(LocalControlHandle.workspace(workspace.id.rawValue).rawValue),
      "index": .number(Double(workspace.displayIndex)),
      "name": .string(workspace.name),
      "selected": .bool(isSelected),
      "tabs": .array(
        workspace.tabStore.tabs
          .filter { tabID == nil || $0.id == tabID }
          .map { tab in
            layoutTab(tab, selected: tab.id == workspace.tabStore.selectedTabID)
          }),
    ])
  }

  private func layoutTab(_ tab: WorkspaceTabRecord, selected: Bool) -> LocalControlJSONValue {
    let panes = Dictionary(uniqueKeysWithValues: tab.paneContents.map { ($0.id, $0) })
    return .object([
      "handle": .string(LocalControlHandle.tab(tab.id.rawValue).rawValue),
      "index": .number(Double(tab.displayIndex)),
      "title": .string(tab.effectiveTitle),
      "selected": .bool(selected),
      "selected_slot": tab.layoutState.selectedSlotID.map(slotHandle) ?? .null,
      "selected_pane": tab.focusState.selectedPaneContentID.map(paneHandle) ?? .null,
      "maximized_pane": tab.maximizedPaneContentID.map(paneHandle) ?? .null,
      "split_tree": splitTree(tab.layoutState.root),
      "slots": .array(
        tab.layoutState.slotRecords.map { slot in
          .object([
            "handle": slotHandle(slot.id),
            "selected_pane": slot.selectedContentID.map(paneHandle) ?? .null,
            "panes": .array(
              slot.contentIDs.compactMap { panes[$0] }.map(layoutPane)),
          ])
        }),
    ])
  }

  private func layoutPane(_ pane: PaneContentRecord) -> LocalControlJSONValue {
    var entry: [String: LocalControlJSONValue] = [
      "handle": paneHandle(pane.id),
      "index": .number(Double(pane.displayIndex)),
      "kind": .string(pane.kind.rawValue),
      "title": .string(pane.effectiveTitle),
    ]
    guard pane.kind.isTerminalLike else { return .object(entry) }
    entry["title_override"] = pane.titleOverride.map(LocalControlJSONValue.string) ?? .null
    entry["fallback_title"] = .string(pane.fallbackTitle)
    guard pane.kind == .sshTerminal else {
      // Local terminals use the pane ID as their daemon terminal ID.
      entry["terminal_id"] = .string(pane.id.rawValue)
      return .object(entry)
    }
    let context = pane.sshTerminalContext
    let resource = context?.serverResource
    entry["ssh_label"] = context.map { .string($0.resolvedDisplayLabel) } ?? .null
    entry["terminal_id"] = resource.map { .string($0.terminalID) } ?? .null
    entry["connection_id"] = resource.map { .string($0.connectionID) } ?? .null
    entry["generation"] = resource.map { .string($0.generation) } ?? .null
    return .object(entry)
  }

  private func splitTree(_ node: SerializedSplitLayoutNode) -> LocalControlJSONValue {
    switch node {
    case .leaf(let slotID):
      .object(["kind": .string("leaf"), "slot": slotHandle(slotID)])
    case .split(let branch):
      .object([
        "kind": .string("split"),
        "id": .string(branch.id),
        "axis": .string(branch.axis.rawValue),
        "ratio": .number(branch.ratio),
        "first": splitTree(branch.first),
        "second": splitTree(branch.second),
      ])
    }
  }

  private func slotHandle(_ id: PaneSlotID) -> LocalControlJSONValue {
    .string(LocalControlHandle.slot(id.rawValue).rawValue)
  }

  private func paneHandle(_ id: PaneContentID) -> LocalControlJSONValue {
    .string(LocalControlHandle.pane(id.rawValue).rawValue)
  }

  func sshProfilesResponse(requestID: String?) -> LocalControlResponse {
    let state: String
    let snapshot: SSHProfilesLoadedSnapshot
    switch sshProfilesSnapshot() {
    case .initialLoading:
      return .failure(
        requestID: requestID, code: .controlUnavailable, diagnosticCode: "ssh_profiles_loading")
    case .loaded(let loaded):
      snapshot = loaded
      state = "loaded"
    case .refreshFailed(_, let lastSafeSnapshot):
      guard let lastSafeSnapshot else {
        return .failure(
          requestID: requestID, code: .controlUnavailable,
          diagnosticCode: "ssh_profiles_load_failed")
      }
      snapshot = lastSafeSnapshot
      state = "refresh_failed"
    }

    let sessions = sshSessionsByProfile()
    let valid: [LocalControlJSONValue] = snapshot.validProfiles.map { profile in
      .object([
        "profile_id": .string(profile.id.uuidString),
        "display_name": .string(profile.displayName),
        "host_summary": .object([
          "host": .string(profile.address),
          "port": profile.port.map { .number(Double($0)) } ?? .null,
        ]),
        "favorite": .bool(profile.isFavorite),
        "revision": .string(String(profile.profileRevision)),
        "usable": .bool(true),
        "live_panes": .array(sessions[profile.id] ?? []),
      ])
    }
    let invalid: [LocalControlJSONValue] = snapshot.invalidProfiles.compactMap { row in
      guard let profileID = row.profileID else { return nil }
      return .object([
        "profile_id": .string(profileID.uuidString),
        "display_name": .null,
        "host_summary": .null,
        "favorite": .null,
        "revision": .null,
        "usable": .bool(false),
        "live_panes": .array(sessions[profileID] ?? []),
      ])
    }
    return .success(
      requestID: requestID,
      data: ["snapshot_state": .string(state), "profiles": .array(valid + invalid)]
    )
  }

  private func sshSessionsByProfile() -> [UUID: [LocalControlJSONValue]] {
    var sessions: [UUID: [LocalControlJSONValue]] = [:]
    for workspace in workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        for pane in tab.paneContents {
          guard let context = pane.sshTerminalContext,
            context.processState == .running,
            case .profile(let profileID, _, _) = context.launchIdentity
          else { continue }
          let handles = LocalControlTargetResolver.canonicalHandles(
            workspaceID: workspace.id, tabID: tab.id, paneID: pane.id)
          sessions[profileID, default: []].append(
            .object(handles.mapValues(LocalControlJSONValue.string)))
        }
      }
    }
    return sessions
  }
}
