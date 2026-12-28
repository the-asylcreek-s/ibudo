import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

/// Panel state and receipts belong to one verified server run.
@MainActor
final class ForwardedWorkspacePanels {
  static let portsMethods: Set<String> = ["ports.scan", "ssh.ports.scan"]
  static let activityMethods: Set<String> = ["activity.history", "activity.get", "activity.health"]
  private static let snippetsExchangeMethods: Set<String> = [
    "snippets.exchange.begin", "snippets.exchange.append", "snippets.exchange.submit",
    "snippets.exchange.status", "snippets.exchange.page", "snippets.exchange.release",
  ]
  static let snippetsMethods = snippetsExchangeMethods.union(["snippets.list", "changes.wait"])
  static let snippetReadMethods = snippetsExchangeMethods.union(["snippets.read"])
  private static let snippetSelectors: [ActionID: Set<String>] = [
    "snippets.open_create_modal": ["snippets.create"],
    "snippet.create": ["snippets.create"],
    "snippet.update": ["snippets.update"],
    "snippet.delete": ["snippets.delete"],
    "snippet.edit": ["snippets.read", "snippets.update"],
    "snippet.copy": ["snippets.read"],
    "snippet.paste": ["snippets.read"],
  ]
  static let sshExchangeMethods: Set<String> = [
    "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit",
    "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
  ]
  static let profileListMethods = sshExchangeMethods.union(["ssh.profiles.list"])

  private static let profileSelectors: [ActionID: Set<String>] = [
    "ssh.open_create_profile_modal": ["ssh.profiles.create"],
    "ssh.create_profile": ["ssh.profiles.create"],
    "ssh.edit_profile": [
      "ssh.profiles.read", "ssh.profiles.update", "ssh.profiles.recovery", "ssh.profiles.recover",
    ],
    "ssh.recover_profile": ["ssh.profiles.recovery", "ssh.profiles.recover"],
    "ssh.update_profile": ["ssh.profiles.read", "ssh.profiles.update"],
    "ssh.set_profile_favorite": ["ssh.profiles.read", "ssh.profiles.favorite"],
    "ssh.duplicate_profile": ["ssh.profiles.read", "ssh.profiles.duplicate"],
    "ssh.delete_profile": [
      "ssh.profiles.read", "ssh.profiles.delete", "ssh.profiles.invalidDeletionToken",
      "ssh.profiles.deleteInvalid",
    ],
    "ssh.import_openssh_config": ["ssh.import.preview", "ssh.import.commit"],
  ]

  static let snippetsActions = Set(snippetSelectors.keys)
  static let profilesActions = Set(profileSelectors.keys)
  static let sidebarMethods: [ActionID: Set<String>] = [
    "workspace_tab.toggle_ports_sidebar": portsMethods,
    "workspace_tab.toggle_activity_sidebar": activityMethods,
    "workspace_tab.toggle_snippets_sidebar": snippetsMethods,
    "workspace_tab.toggle_ssh_sidebar": profileListMethods,
  ]

  private weak var graph: ForwardedWorkspaceGraph?
  private let pasteboard: NSPasteboard
  let ports: PortsPanelController
  let activity: ActivityDiagnosticsPanelController
  let snippets: ServerSnippetsRuntime
  let snippetEditor = SnippetsPanelEditIntentState()
  let profiles: SSHProfileRuntimeStore
  let profileState = SSHProfilesPanelState()
  let profileInvalidation = SSHProfilesRuntimeInvalidationState()
  let importState = SSHImportPreviewState()
  private(set) lazy var importCoordinator = SSHImportCoordinator(
    state: importState, service: sshService,
    refreshProfiles: { [weak self] in self?.refreshProfiles() })
  private let sshService: ServerSSHService
  private let profileBackend: ServerSSHProfileActionBackend
  private var profileObservation: SSHProfileRuntimeViewObservation?
  private var paletteProfileObservation: SSHProfileRuntimeObservation?
  private var active = false
  private(set) var generation = 0
  @TaskLocal private static var actionOrigin: PresentationOrigin?

  init(graph: ForwardedWorkspaceGraph) {
    self.graph = graph
    let client = graph.serviceClient
    let pasteboard = graph.pasteboard
    self.pasteboard = pasteboard
    let copy = pasteboard.textWriter()
    ports = Self.makePorts(graph: graph, client: client, copy: copy)
    activity = makeForwardedActivityPanel(client: client, copy: copy)
    let snippetsService = ServerSnippetsService(client: client)
    snippets = ServerSnippetsRuntime(service: snippetsService) { operation in
      let result = try await snippetsService.mutationResult(operation: operation)
      return try result.value.deleted || result.value.updatedSnippet() != nil
    }
    let sshService = ServerSSHService(client: client)
    self.sshService = sshService
    profileBackend = ServerSSHProfileActionBackend(service: sshService)
    profiles = SSHProfileRuntimeStore(service: sshService)
  }

  func setActive(_ active: Bool) {
    let preservingSnapshot = !active && graph?.retired == false
    // An already hidden graph can still be retired.
    guard self.active != active || (!active && !preservingSnapshot) else { return }
    self.active = active
    generation += 1
    ports.setActive(active && supports(Self.portsMethods), preservingSnapshot: preservingSnapshot)
    activity.setActive(
      active && supports(Self.activityMethods), preservingSnapshot: preservingSnapshot)
    if active {
      if supports(Self.snippetsMethods) {
        snippets.refresh()
      } else {
        snippets.stopObserving()
      }
      if supports(Self.profileListMethods) {
        profileObservation = SSHProfileRuntimeViewObservation(
          store: profiles, invalidationState: profileInvalidation)
        profiles.refresh()
      }
    } else {
      snippets.stopObserving(preservingSnapshot: preservingSnapshot)
      snippetEditor.clear()
      importCoordinator.cancel()
      profiles.cancelLoads(preservingSnapshot: preservingSnapshot)
      profileObservation = nil
      profileState.invalidatePresentation()
    }
  }

  /// The open palette ranks again when the owner's snippets or profiles change, unless its scope
  /// shows neither. A hidden graph must not refresh the palette another workspace is showing.
  func bindPalette(to controller: CommandPaletteController) {
    snippets.didChange = { [weak self, weak controller] in
      guard self?.graph?.isDisplayed == true else { return }
      controller?.refreshResultsIfOpen(whenShowing: [.snippet])
    }
    paletteProfileObservation = profiles.addObserver(for: [.databaseSnapshot]) {
      [weak self, weak controller] in
      guard self?.graph?.isDisplayed == true else { return }
      controller?.refreshResultsIfOpen(whenShowing: [.ssh])
    }
  }

  func supports(_ methods: Set<String>) -> Bool {
    guard active, let graph, graph.servicesAvailable else { return false }
    return methods.isSubset(of: graph.handshake.info.methods)
  }

  var unavailableActions: Set<ActionID> {
    Set(Self.snippetsActions.union(Self.profilesActions).filter { actionRefusal($0) != nil })
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    let methods: Set<String>
    if let selectors = Self.snippetSelectors[id] {
      methods = Self.snippetsExchangeMethods.union(selectors)
    } else if let selectors = Self.profileSelectors[id] {
      methods = Self.sshExchangeMethods.union(selectors)
    } else if let sidebar = Self.sidebarMethods[id] {
      methods = sidebar
    } else { return nil }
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
      if case .succeeded = result { return result }
      return self.presentationOrigin == origin ? result : .unavailable(Self.unavailable)
    }
  }

  nonisolated static let unavailable = ActionUnavailable(
    reason: "This panel is unavailable on the owning server.",
    diagnosticCode: "workspace_panel_unavailable")

  private static func makePorts(
    graph: ForwardedWorkspaceGraph, client: ServerServiceClient,
    copy: @escaping @Sendable (String) -> Bool
  ) -> PortsPanelController {
    let scanner = ServerPortScanner(client: client)
    return PortsPanelController(
      scan: { [weak graph] in
        let target: PortScanTarget? = graph.flatMap {
          .lastUsed(in: $0.workspaceStore.selectedTabStore, registry: $0.terminalRuntimeRegistry)
        }
        let snapshot = await scanner.scan(target)
        graph?.relay?.learnPorts(from: snapshot, sshPaneID: target?.paneID.rawValue)
        return snapshot
      },
      copyURL: copy, openURL: { NSWorkspace.shared.open($0) },
      routeURL: { [weak graph] in graph?.relayedPortURL($0, target: $1) ?? .failed })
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
      guard let self, actionRefusal(request.id) == nil else {
        return .unavailable(Self.unavailable)
      }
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
            MainActor.assumeIsolated { _ = self.pasteboard.replaceContents(withText: body) }
          },
          pasteIntoComposer: { [weak self] context, body in
            MainActor.assumeIsolated {
              guard isCurrent(), let graph = self?.graph, let tabID = context.workspaceTab?.id,
                graph.composerFocus?.tabID == tabID, graph.observesComposerTab(tabID),
                let store = graph.workspaceStore.workspace(containingTabID: tabID)?.tabStore,
                let tab = store.tabs.first(where: { $0.id == tabID })
              else {
                return .unavailable(
                  ActionUnavailable(
                    reason: "The focused composer is no longer available.",
                    diagnosticCode: "missing_composer_target"))
              }
              _ = store.updateComposerDraftBody(
                tab.composerState.composerDraft.bodyText + body, for: tabID)
              graph.refreshProjection()
              return .succeeded
            }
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
      if case .succeeded = result { return result }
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
      readRecoveryIntent: { try await service.recoveryIntent(id: $0) },
      readInvalidDeletionToken: { try await service.invalidDeletionIntent(id: $0) },
      createProfile: { try await backend.profileMutation(.create($0)) },
      updateProfile: { try await backend.profileMutation(.update($0, $1, $2)) },
      recoverProfile: { try await backend.profileMutation(.recover($0, $1, $2)) },
      duplicateProfile: { try await backend.profileMutation(.duplicate($0, $1)) },
      deleteProfile: { try await backend.deletion(.delete($0, $1)) },
      deleteInvalidProfile: { try await backend.deletion(.deleteInvalid($0, $1)) },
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
    active && graph?.servicesAvailable == true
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
    if supports(Self.profileListMethods) { profiles.refresh() }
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

extension ServerSSHService {
  func invalidDeletionIntent(id: UUID) async throws -> SSHProfileMutationOutcome<
    SSHInvalidProfileDeletionIntent
  > {
    switch try await invalidDeletionToken(id: id) {
    case .succeeded(let token): .succeeded(SSHInvalidProfileDeletionIntent(profileID: id, token: token))
    case .missing: .missing
    case .stale: .stale
    case .unavailable: .unavailable
    case .failed(let code): .failed(code)
    }
  }
}
