import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

/// Panel state and receipts belong to one verified server run.
@MainActor
final class ForwardedWorkspacePanels {
  static let portsMethods: Set<String> = ["ports.scan"]
  static let activityMethods: Set<String> = ["activity.history", "activity.get", "activity.health"]
  static let snippetsMethods: Set<String> = [
    "snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit",
    "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release", "changes.wait",
  ]
  static let profilesMethods: Set<String> = [
    "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.create", "ssh.profiles.update",
    "ssh.profiles.favorite", "ssh.profiles.duplicate", "ssh.profiles.delete",
    "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit",
    "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
  ]

  static func unavailableModes(for panels: ForwardedWorkspacePanels?) -> Set<PanelModeID> {
    let methods: [PanelModeID: Set<String>] = [
      .ports: portsMethods, .activity: activityMethods,
      .snippets: snippetsMethods, .ssh: profilesMethods,
    ]
    return Set(methods.compactMap { mode, methods in
      panels?.supports(methods) == true ? nil : mode
    })
  }

  static let snippetsActions: Set<ActionID> = [
    "snippets.open_create_modal", "snippet.create", "snippet.edit", "snippet.update",
    "snippet.delete", "snippet.copy", "snippet.paste",
  ]
  static let profilesActions: Set<ActionID> = [
    "ssh.open_create_profile_modal", "ssh.create_profile", "ssh.edit_profile", "ssh.update_profile",
    "ssh.set_profile_favorite", "ssh.duplicate_profile", "ssh.delete_profile",
  ]
  static let sidebarActions: Set<ActionID> = [
    "workspace_tab.toggle_ports_sidebar", "workspace_tab.toggle_activity_sidebar",
    "workspace_tab.toggle_snippets_sidebar", "workspace_tab.toggle_ssh_sidebar",
  ]

  private weak var graph: ForwardedWorkspaceGraph?
  let ports: PortsPanelController
  let activity: ActivityDiagnosticsPanelController
  let snippets: ServerSnippetsRuntime
  let snippetEditor = SnippetsPanelEditIntentState()
  let profiles: SSHProfileRuntimeStore
  let profileState = SSHProfilesPanelState()
  let profileInvalidation = SSHProfilesRuntimeInvalidationState()
  private let sshService: ServerSSHService
  private let profileBackend: ServerSSHProfileActionBackend
  private var profileObservation: SSHProfileRuntimeViewObservation?
  private var active = false
  private(set) var generation = 0
  @TaskLocal private static var actionOrigin: PresentationOrigin?

  init(graph: ForwardedWorkspaceGraph) {
    self.graph = graph
    let client = graph.serviceClient
    ports = Self.makePorts(client: client)
    activity = makeForwardedActivityPanel(client: client, copy: Self.copyPanelText)
    let snippetsService = ServerSnippetsService(client: client)
    snippets = ServerSnippetsRuntime(service: snippetsService) { operation in
      let result = try await snippetsService.mutationResult(operation: operation)
      return try result.value.deleted || result.value.updatedSnippet() != nil
    }
    let sshService = ServerSSHService(client: client)
    self.sshService = sshService
    profileBackend = ServerSSHProfileActionBackend(service: sshService)
    profiles = SSHProfileRuntimeStore(loadProfiles: { try await sshService.profiles().value })
  }

  func setActive(_ active: Bool) {
    guard self.active != active else { return }
    self.active = active
    generation += 1
    ports.setActive(active && supports(Self.portsMethods))
    activity.setActive(active && supports(Self.activityMethods))
    if active {
      if supports(Self.snippetsMethods) { snippets.refresh() }
      if supports(Self.profilesMethods) {
        profileObservation = SSHProfileRuntimeViewObservation(
          store: profiles, invalidationState: profileInvalidation)
        profiles.refresh()
      }
    } else {
      snippets.stopObserving()
      snippetEditor.clear()
      profiles.cancelLoads()
      profileObservation = nil
      profileState.invalidatePresentation()
    }
  }

  func supports(_ methods: Set<String>) -> Bool {
    guard active, let graph, graph.servicesAvailable else { return false }
    return methods.isSubset(of: graph.handshake.info.methods)
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    let methods: Set<String>
    if Self.snippetsActions.contains(id) { methods = Self.snippetsMethods }
    else if Self.profilesActions.contains(id) { methods = Self.profilesMethods }
    else { return nil }
    return supports(methods) ? nil : Self.unavailable
  }

  func scopedHandler(_ handler: AsyncActionHandler?, for id: ActionID) -> AsyncActionHandler? {
    guard Self.profilesActions.contains(id), let handler else { return handler }
    return { [weak self] request, context, confirmation, execute in
      guard let self else { return .unavailable(Self.unavailable) }
      let origin = self.presentationOrigin
      let result = try await Self.$actionOrigin.withValue(origin) {
        try await handler(request, context, confirmation, execute)
      }
      return self.presentationOrigin == origin ? result : .unavailable(Self.unavailable)
    }
  }

  nonisolated static let unavailable = ActionUnavailable(
    reason: "This panel is unavailable on the owning server.",
    diagnosticCode: "workspace_panel_unavailable")

  private static func makePorts(client: ServerServiceClient) -> PortsPanelController {
    let scanner = ServerPortScanner(client: client)
    return PortsPanelController(
      scan: { _ in await scanner.scan(requestID: nil, generation: 0) },
      allowsListenerURLs: false)
  }

  private static func copyPanelText(_ text: String) -> Bool {
    NSPasteboard.general.clearContents()
    return NSPasteboard.general.setString(text, forType: .string)
  }

  func snippetActions() -> SnippetActionHandlers {
    var handlers = SnippetActionHandlers(
      snippet: { [weak self] id in
        MainActor.assumeIsolated { self?.snippets.snippets.first { $0.id == id } }
      },
      create: { _ in throw ServerServiceError.unsupported },
      openCreateModal: { [weak self] in
        MainActor.assumeIsolated {
          self?.snippetEditor.openCreate()
        }
      },
      edit: { _ in }, update: { _, _ in nil }, delete: { _ in false },
      copyBody: { _ in }, pasteSnippet: { _, _ in .unavailable(Self.unavailable) })
    let updateAvailability = handlers.updateAvailability
    let deleteAvailability = handlers.deleteAvailability
    handlers.updateAvailability = { [weak self] request, context in
      MainActor.assumeIsolated {
        self?.snippets.hasPendingMutation == true ? .available : updateAvailability(request, context)
      }
    }
    handlers.deleteAvailability = { [weak self] request, context in
      MainActor.assumeIsolated {
        self?.snippets.hasPendingMutation == true ? .available : deleteAvailability(request, context)
      }
    }
    handlers.asyncHandler = { [weak self] request, context, confirmation, _ in
      guard let self else { return .unavailable(Self.unavailable) }
      let generation = generation
      let workspaceID = graph?.workspaceStore.selectedWorkspaceID
      let isCurrent = { @MainActor in
        self.generation == generation && self.graph?.workspaceStore.selectedWorkspaceID == workspaceID
      }
      let result = await snippets.dispatch(
        request, context: context, confirmation: confirmation,
        currentTerminalTarget: { [weak self] id in
          guard isCurrent(), let graph = self?.graph,
            let pane = graph.actionContext().commandDeliveryTargetPane, pane.id == id
          else { return nil }
          return pane.resolvedTerminalContext?.contextTarget
        }
      ) {
        canonical in
        guard isCurrent() else { return .unavailable }
        return SnippetActionHandlers(
          snippet: { _ in canonical }, create: { _ in throw ServerServiceError.unsupported },
          edit: { _ in
            MainActor.assumeIsolated {
              guard let canonical else { return }
              self.snippetEditor.open(canonical)
            }
          },
          update: { _, _ in nil }, delete: { _ in false },
          copyBody: { body in
            MainActor.assumeIsolated { _ = Self.copyPanelText(body) }
          },
          pasteSnippet: { [weak self] id, body in
            MainActor.assumeIsolated {
              guard isCurrent(), let graph = self?.graph else {
                return .unavailable(Self.unavailable)
              }
              return CommandRoutingLaunchBootstrap.snippetPasteResult(
                from: graph.terminalRuntimeRegistry.pasteText(body, to: id))
            }
          })
      }
      return isCurrent() ? result : .unavailable(Self.unavailable)
    }
    return handlers
  }

  func profileActions() -> SSHProfileActionHandlers {
    let backend = profileBackend
    let service = sshService
    return SSHProfileActionHandlers(
      resumePendingMutation: { try await backend.resumePendingMutation($0) },
      readProfile: { [weak self] id in
        guard let self, await self.canPublishProfileAction else { throw CancellationError() }
        let result = try await service.profile(id: id)
        guard await self.canPublishProfileAction else { throw CancellationError() }
        return result
      },
      readRecoveryIntent: { _ in .unavailable },
      readInvalidDeletionToken: { _ in .unavailable },
      createProfile: { try await backend.profileMutation(.create($0)) },
      updateProfile: { try await backend.profileMutation(.update($0, $1, $2)) },
      recoverProfile: { _, _, _ in .unavailable },
      duplicateProfile: { try await backend.profileMutation(.duplicate($0, $1)) },
      deleteProfile: { try await backend.deletion(.delete($0, $1)) },
      deleteInvalidProfile: { _, _ in .unavailable },
      setFavorite: { try await backend.profileMutation(.favorite($0, $1, $2)) },
      refresh: { [weak self] in
        Task { @MainActor in
          if self?.canPublishProfileAction == true { self?.refreshProfiles() }
        }
        return .succeeded
      },
      present: { [weak self] request in
        MainActor.assumeIsolated {
          guard let self, self.canPublishProfileAction else { return .unavailable }
          self.profileState.present(request, matching: nil, allowsCredentials: false)
          return .succeeded
        }
      })
  }

  private var canPublishProfileAction: Bool {
    supports(Self.profilesMethods)
      && (Self.actionOrigin == nil || Self.actionOrigin == presentationOrigin)
  }

  private var presentationOrigin: PresentationOrigin {
    PresentationOrigin(generation: generation, workspace: graph?.workspaceStore.selectedWorkspaceID)
  }

  private struct PresentationOrigin: Equatable, Sendable {
    let generation: Int
    let workspace: WorkspaceID?
  }

  func refreshProfiles() {
    if supports(Self.profilesMethods) { profiles.refresh() }
  }
}

extension IbudoRuntime {
  var forwardedPanels: ForwardedWorkspacePanels? {
    guard case .forwarded(let graph) = workspaceServices, remoteServers.isCurrent(graph) else {
      return nil
    }
    return graph.panels
  }
}
