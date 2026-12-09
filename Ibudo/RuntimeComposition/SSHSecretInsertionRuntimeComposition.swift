import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

private let sshSecretInsertionUnavailableReason = ActionUnavailable(
  reason: "SSH secret insertion is not available.",
  diagnosticCode: "ssh_secret_insertion_unavailable")
private let sshSecretInsertionNotConfiguredReason = ActionUnavailable(
  reason: "This SSH secret is not configured for the focused profile.",
  diagnosticCode: "ssh_secret_insertion_not_configured")
private let sshSecretInsertionProfileUnavailableReason = ActionUnavailable(
  reason: "The focused SSH profile is unavailable.",
  diagnosticCode: "ssh_secret_insertion_profile_unavailable")
private let sshSecretInsertionNotAuthenticatingReason = ActionUnavailable(
  reason: "Insert this secret while SSH is asking for it during login.",
  diagnosticCode: "ssh_secret_insertion_not_authenticating")
private let sshSecretInsertionNotConnectedReason = ActionUnavailable(
  reason: "Insert the administrator password after SSH has connected.",
  diagnosticCode: "ssh_secret_insertion_not_connected")

struct SSHSecretInsertionWindowState: Equatable {
  let windowIdentity: AnyObject
  let isEligible: Bool
  let workspaceID: WorkspaceID
  let tabID: WorkspaceTabID
  let keyboardOwnerPaneID: PaneContentID

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.windowIdentity === rhs.windowIdentity
      && lhs.isEligible == rhs.isEligible
      && lhs.workspaceID == rhs.workspaceID
      && lhs.tabID == rhs.tabID
      && lhs.keyboardOwnerPaneID == rhs.keyboardOwnerPaneID
  }
}

enum SSHSecretInsertionPaneIdentity: Equatable {
  case localTerminal
  case profile(UUID)
}

enum SSHSecretInsertionProfileState: Equatable {
  case valid
  case missing
  case invalid
}

struct SSHSecretInsertionCredentialLink: Equatable {
  let purpose: SSHCredentialPurpose
  let credentialID: SSHCredentialID
}

struct SSHSecretInsertionProcessState: Equatable {
  let generation: SSHProcessGeneration
  /// Whether the pane's connection is in the state where the owner accepts this purpose.
  let acceptsSecret: Bool
}

@MainActor
final class SSHSecretInsertionRuntimeComposition {
  struct Dependencies {
    let resolveWindow: @MainActor () -> SSHSecretInsertionWindowState?
    let resolveCapturedWindow: @MainActor (ActionContextSnapshot) -> SSHSecretInsertionWindowState?
    let resolvePane:
      @MainActor (PaneContentID, WorkspaceTabID, WorkspaceID) ->
        SSHSecretInsertionPaneIdentity?
    let readProfile: @MainActor (UUID) -> SSHSecretInsertionProfileState
    let readCredentialLinks: @MainActor (UUID) throws -> [SSHSecretInsertionCredentialLink]
    let verifyCredentialLink: @MainActor (SSHSecretInsertionTarget) async -> Bool
    let processSnapshot:
      @MainActor (PaneContentID, SSHCredentialPurpose) -> SSHSecretInsertionProcessState?
    let isFocusRealized: @MainActor (PaneContentID, AnyObject) -> Bool
    let supportsDelivery:
      @MainActor (PaneContentID, SSHProcessGeneration, SSHCredentialPurpose) -> Bool
    let retrieve: SSHSecretInsertionCoordinator.Retrieval
    let scheduler: SSHSecretRetrievalScheduler
    let deliver: @MainActor (Data, PaneContentID, SSHProcessGeneration) -> SSHSecretDeliveryResult
    let prepareDelivery:
      @MainActor (PaneContentID, SSHProcessGeneration, SSHCredentialPurpose) async -> SSHSecretInsertionPreparedDelivery?
    let diagnostics: SSHSecretInsertionDiagnostics.Sink
    let awaitPostRetrievalReadiness: @MainActor () async -> Bool

    init(
      resolveWindow: @escaping @MainActor () -> SSHSecretInsertionWindowState?,
      resolveCapturedWindow:
        @escaping @MainActor (ActionContextSnapshot) -> SSHSecretInsertionWindowState? = { _ in
          nil
        },
      resolvePane:
        @escaping @MainActor (PaneContentID, WorkspaceTabID, WorkspaceID) ->
        SSHSecretInsertionPaneIdentity?,
      readProfile: @escaping @MainActor (UUID) -> SSHSecretInsertionProfileState,
      readCredentialLinks:
        @escaping @MainActor (UUID) throws -> [SSHSecretInsertionCredentialLink],
      verifyCredentialLink: @escaping @MainActor (SSHSecretInsertionTarget) async -> Bool,
      processSnapshot:
        @escaping @MainActor (PaneContentID, SSHCredentialPurpose) ->
        SSHSecretInsertionProcessState?,
      isFocusRealized: @escaping @MainActor (PaneContentID, AnyObject) -> Bool,
      supportsDelivery:
        @escaping @MainActor (PaneContentID, SSHProcessGeneration, SSHCredentialPurpose) -> Bool,
      retrieve: @escaping SSHSecretInsertionCoordinator.Retrieval,
      scheduler: SSHSecretRetrievalScheduler = .live,
      deliver:
        @escaping @MainActor (Data, PaneContentID, SSHProcessGeneration) ->
        SSHSecretDeliveryResult,
      prepareDelivery:
        (
          @MainActor (PaneContentID, SSHProcessGeneration, SSHCredentialPurpose) async ->
            SSHSecretInsertionPreparedDelivery?
        )? = nil,
      diagnostics: @escaping SSHSecretInsertionDiagnostics.Sink = { _ in },
      awaitPostRetrievalReadiness: @escaping @MainActor () async -> Bool = { true }
    ) {
      self.resolveWindow = resolveWindow
      self.resolveCapturedWindow = resolveCapturedWindow
      self.resolvePane = resolvePane
      self.readProfile = readProfile
      self.readCredentialLinks = readCredentialLinks
      self.verifyCredentialLink = verifyCredentialLink
      self.processSnapshot = processSnapshot
      self.isFocusRealized = isFocusRealized
      self.supportsDelivery = supportsDelivery
      self.retrieve = retrieve
      self.scheduler = scheduler
      self.deliver = deliver
      self.prepareDelivery =
        prepareDelivery ?? { paneID, generation, _ in
          SSHSecretInsertionPreparedDelivery(
            deliver: { deliver($0, paneID, generation) }, cancel: {})
        }
      self.diagnostics = diagnostics
      self.awaitPostRetrievalReadiness = awaitPostRetrievalReadiness
    }
  }

  private struct Resolution: Equatable {
    let windowIdentity: AnyObject
    let workspaceID: WorkspaceID
    let tabID: WorkspaceTabID
    let target: SSHSecretInsertionTarget

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.windowIdentity === rhs.windowIdentity
        && lhs.workspaceID == rhs.workspaceID
        && lhs.tabID == rhs.tabID
        && lhs.target == rhs.target
    }
  }

  private enum ResolutionFailure: Equatable {
    case generic
    case profileUnavailable
    case purposeNotConfigured
    case connectionState(SSHCredentialPurpose)

    var unavailable: ActionUnavailable {
      switch self {
      case .generic: sshSecretInsertionUnavailableReason
      case .profileUnavailable: sshSecretInsertionProfileUnavailableReason
      case .purposeNotConfigured: sshSecretInsertionNotConfiguredReason
      case .connectionState(.administratorPassword): sshSecretInsertionNotConnectedReason
      case .connectionState: sshSecretInsertionNotAuthenticatingReason
      }
    }
  }

  private let dependencies: Dependencies
  private let coordinator: SSHSecretInsertionCoordinator

  init(dependencies: Dependencies) {
    self.dependencies = dependencies
    coordinator = SSHSecretInsertionCoordinator(
      retrieve: dependencies.retrieve,
      scheduler: dependencies.scheduler,
      diagnostics: dependencies.diagnostics)
  }

  func availability(
    _ purpose: SSHCredentialPurpose,
    context: ActionContextSnapshot = ActionContextSnapshot()
  ) -> ActionAvailability {
    let liveResolution = resolve(
      purpose,
      window: dependencies.resolveWindow(),
      requiresRealizedFocus: true,
      allowingInFlight: nil)
    let capturedResolution =
      liveResolution == nil
      ? resolve(
        purpose,
        window: dependencies.resolveCapturedWindow(context),
        requiresRealizedFocus: false,
        allowingInFlight: nil)
      : nil
    if liveResolution != nil || capturedResolution != nil {
      return .available
    }
    let failure = resolutionFailure(
      purpose,
      window: dependencies.resolveWindow() ?? dependencies.resolveCapturedWindow(context))
    return .unavailable(failure.unavailable)
  }

  func execute(_ purpose: SSHCredentialPurpose) async -> SSHSecretInsertionOutcome {
    await executeResult(purpose).outcome
  }

  private func executeResult(_ purpose: SSHCredentialPurpose) async -> SSHSecretInsertionResult {
    guard
      let captured = resolve(
        purpose,
        window: dependencies.resolveWindow(),
        requiresRealizedFocus: true,
        allowingInFlight: nil)
    else {
      return SSHSecretInsertionResult(outcome: .unavailable)
    }
    var prepared: SSHSecretInsertionPreparedDelivery?
    defer { prepared?.cancel() }
    return await coordinator.insertResult(
      target: captured.target,
      authorizeBeforeRetrieval: { [weak self] in
        guard let self else { return false }
        prepared = await self.dependencies.prepareDelivery(
          captured.target.paneContentID, captured.target.processGeneration, purpose)
        guard prepared != nil,
          await self.dependencies.verifyCredentialLink(captured.target)
        else { return false }
        return self.resolve(
            purpose, window: self.dependencies.resolveWindow(), requiresRealizedFocus: true,
            allowingInFlight: captured.target) == captured
      },
      deliver: { [weak self] target, bytes in
        guard let self,
          await self.dependencies.awaitPostRetrievalReadiness(),
          await self.dependencies.verifyCredentialLink(target),
          self.resolve(
            purpose,
            window: self.dependencies.resolveWindow(),
            requiresRealizedFocus: true,
            allowingInFlight: target) == captured
        else { return .unavailable }
        return Self.mapDelivery(prepared?.deliver(bytes) ?? .unavailable)
      })
  }

  func actionHandlers() -> SSHSecretInsertionActionHandlers {
    SSHSecretInsertionActionHandlers(
      availability: { [self] purpose, _, context in
        guard Thread.isMainThread else {
          return .unavailable(sshSecretInsertionUnavailableReason)
        }
        return MainActor.assumeIsolated {
          self.availability(purpose, context: context)
        }
      },
      execute: { [self] purpose, request, _, _, _ in
        let initialFailure = self.resolutionFailure(
          purpose, window: self.dependencies.resolveWindow())
        let result = await self.executeResult(purpose)
        if result.outcome == .unavailable,
          initialFailure != .generic
        {
          return .unavailable(initialFailure.unavailable)
        }
        return SSHSecretInsertionFeedback.actionResult(result, actionID: request.id)
      })
  }

  private func resolutionFailure(
    _ purpose: SSHCredentialPurpose,
    window: SSHSecretInsertionWindowState?
  ) -> ResolutionFailure {
    guard let window, window.isEligible else { return .generic }
    let paneID = window.keyboardOwnerPaneID
    guard
      case .profile(let profileID) = dependencies.resolvePane(
        paneID, window.tabID, window.workspaceID)
    else { return .generic }
    guard dependencies.readProfile(profileID) == .valid else {
      return .profileUnavailable
    }
    guard let links = try? dependencies.readCredentialLinks(profileID) else {
      return .profileUnavailable
    }
    guard links.contains(where: { $0.purpose == purpose }) else { return .purposeNotConfigured }
    if let process = dependencies.processSnapshot(paneID, purpose), !process.acceptsSecret {
      return .connectionState(purpose)
    }
    return .generic
  }

  private func resolve(
    _ purpose: SSHCredentialPurpose,
    window: SSHSecretInsertionWindowState?,
    requiresRealizedFocus: Bool,
    allowingInFlight expectedTarget: SSHSecretInsertionTarget?
  ) -> Resolution? {
    guard let window, window.isEligible else { return nil }
    let paneID = window.keyboardOwnerPaneID
    guard
      case .profile(let profileID) = dependencies.resolvePane(
        paneID, window.tabID, window.workspaceID),
      dependencies.readProfile(profileID) == .valid,
      let process = dependencies.processSnapshot(paneID, purpose),
      process.acceptsSecret,
      !requiresRealizedFocus || dependencies.isFocusRealized(paneID, window.windowIdentity),
      dependencies.supportsDelivery(paneID, process.generation, purpose),
      let links = try? dependencies.readCredentialLinks(profileID)
    else {
      return nil
    }
    let matchingLinks = links.filter { $0.purpose == purpose }
    guard matchingLinks.count == 1, let link = matchingLinks.first else { return nil }
    let target = SSHSecretInsertionTarget(
      paneContentID: paneID,
      profileID: profileID,
      processGeneration: process.generation,
      purpose: purpose,
      credentialID: link.credentialID)
    guard
      !coordinator.isInFlight(
        paneContentID: paneID,
        processGeneration: process.generation) || expectedTarget == target
    else {
      return nil
    }
    return Resolution(
      windowIdentity: window.windowIdentity,
      workspaceID: window.workspaceID,
      tabID: window.tabID,
      target: target)
  }

  private static func mapDelivery(
    _ result: SSHSecretDeliveryResult
  ) -> SSHSecretInsertionDeliveryResult {
    switch result {
    case .delivered: .delivered
    case .unavailable: .unavailable
    case .failedBeforeDelivery: .failedBeforeDelivery
    case .failedMayBePartial: .failedMayBePartial
    }
  }

}

@MainActor
extension SSHSecretInsertionRuntimeComposition {
  static func live(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly
  ) -> SSHSecretInsertionRuntimeComposition {
    let runtimeReference = foundation.runtimeReference
    let registry = terminal.registryAssembly.registry
    let localBinding = inputs.core.localBinding
    return SSHSecretInsertionRuntimeComposition(
      dependencies: Dependencies(
        resolveWindow: { liveWindowState() },
        resolveCapturedWindow: { context in
          capturedPaletteWindowState(
            context,
            controller: foundation.controllerReference.controller)
        },
        resolvePane: { paneID, tabID, workspaceID in
          guard let runtime = runtimeReference.runtime,
            let owner = runtime.paneOwner(for: paneID),
            owner.workspaceID == workspaceID,
            owner.workspaceTabID == tabID,
            runtime.paneKeyboardOwner(in: tabID) == paneID
              || capturedPalettePaneMatches(
                paneID: paneID,
                tabID: tabID,
                workspaceID: workspaceID,
                controller: foundation.controllerReference.controller),
            let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
            let pane = tab.paneContents.first(where: { $0.id == paneID })
          else {
            return nil
          }
          guard let context = pane.sshTerminalContext else { return .localTerminal }
          if let resource = context.serverResource,
            resource.owner != localBinding?.localOwnerIdentity
          {
            return nil
          }
          switch context.launchIdentity {
          case .profile(let profileID, _, _): return .profile(profileID)
          }
        },
        readProfile: { profileID in
          inputs.ssh.profileSnapshot().contains { $0.id == profileID } ? .valid : .missing
        },
        readCredentialLinks: { profileID in
          inputs.ssh.profileSnapshot().first { $0.id == profileID }?.credentialLinks.map {
            SSHSecretInsertionCredentialLink(purpose: $0.purpose, credentialID: $0.credentialID)
          } ?? []
        },
        verifyCredentialLink: { target in
          guard case .valid(let profile) = try? await inputs.ssh.readLocalCredentialProfile(target.profileID)
          else { return false }
          return profile.credentialLinks.contains {
            $0.purpose == target.purpose && $0.credentialID == target.credentialID
          }
        },
        processSnapshot: { paneID, purpose in
          processState(registry: registry, paneID: paneID, purpose: purpose)
        },
        isFocusRealized: { paneID, windowIdentity in
          guard let window = windowIdentity as? NSWindow else { return false }
          return registry.isFocusRealized(paneID, in: window)
        },
        supportsDelivery: { paneID, generation, purpose in
          supportsDelivery(
            registry: registry, localOwner: localBinding?.localOwnerIdentity,
            paneID: paneID, generation: generation, purpose: purpose)
        },
        retrieve: inputs.ssh.retrieveCredential,
        deliver: { bytes, paneID, generation in
          registry.deliverSSHSecret(
            bytes,
            to: paneID,
            expectedGeneration: generation)
        },
        prepareDelivery: { paneID, generation, purpose in
          if registry.managedSSHResource(for: paneID) != nil {
            guard let localBinding else { return nil }
            return await SSHSecretInsertionPreparedDelivery.managed(
              binding: localBinding,
              registry: registry, paneID: paneID, generation: generation, purpose: purpose)
          }
          return SSHSecretInsertionPreparedDelivery(
            deliver: { bytes in
              registry.deliverSSHSecret(bytes, to: paneID, expectedGeneration: generation)
            }, cancel: {})
        },
        diagnostics: inputs.ssh.secretInsertionDiagnostics,
        awaitPostRetrievalReadiness: { await awaitApplicationReadiness() }))
  }

  /// Managed panes accept a secret only in the owner state for that purpose;
  /// in-app ssh processes accept it while running.
  static func processState(
    registry: TerminalRuntimeRegistry, paneID: PaneContentID, purpose: SSHCredentialPurpose
  ) -> SSHSecretInsertionProcessState? {
    guard let process = registry.sshProcessSnapshot(for: paneID) else { return nil }
    let acceptsSecret =
      if registry.managedSSHResource(for: paneID) != nil {
        registry.managedSSHSecretResource(
          to: paneID, expectedGeneration: process.generation, purpose: purpose) != nil
      } else {
        process.state == .running
      }
    return SSHSecretInsertionProcessState(
      generation: process.generation, acceptsSecret: acceptsSecret)
  }

  static func supportsDelivery(
    registry: TerminalRuntimeRegistry, localOwner: ServerIdentity?, paneID: PaneContentID,
    generation: SSHProcessGeneration, purpose: SSHCredentialPurpose
  ) -> Bool {
    if let resource = registry.managedSSHResource(for: paneID) {
      return resource.owner == localOwner
        && registry.managedSSHSecretResource(
          to: paneID, expectedGeneration: generation, purpose: purpose) == resource
    }
    return registry.supportsSSHSecretDelivery(to: paneID, expectedGeneration: generation)
  }

  private static func awaitApplicationReadiness() async -> Bool {
    await SSHSecretInsertionApplicationReadinessWaiter().wait()
  }

  private static func liveWindowState() -> SSHSecretInsertionWindowState? {
    guard NSApp.isActive,
      let window = NSApp.keyWindow,
      window.attachedSheet == nil,
      window.sheetParent == nil,
      NSApp.modalWindow == nil
    else {
      return nil
    }
    guard let context = AppShellRouteContextProvider.actionContext(for: window),
      context.modalState == nil,
      let workspaceID = context.workspace?.id,
      let tabID = context.workspaceTab?.id,
      let paneID = context.keyboardOwnerPane?.id
    else {
      return nil
    }
    return SSHSecretInsertionWindowState(
      windowIdentity: window,
      isEligible: true,
      workspaceID: workspaceID,
      tabID: tabID,
      keyboardOwnerPaneID: paneID)
  }

  private static func capturedPaletteWindowState(
    _ context: ActionContextSnapshot,
    controller: CommandPaletteController?
  ) -> SSHSecretInsertionWindowState? {
    guard NSApp.isActive,
      let window = NSApp.keyWindow,
      window.attachedSheet == nil,
      window.sheetParent == nil,
      NSApp.modalWindow == nil,
      controller?.isOpen == true,
      controller?.openedContext == context,
      controller?.openedCapturedOwner == .terminal || controller?.openedCapturedOwner == .pane,
      context.modalState == nil,
      let liveContext = AppShellRouteContextProvider.actionContext(for: window),
      liveContext.modalState == nil,
      let workspaceID = context.workspace?.id,
      liveContext.workspace?.id == workspaceID,
      let tabID = context.workspaceTab?.id,
      liveContext.workspaceTab?.id == tabID,
      let paneID = context.keyboardOwnerPane?.id
    else {
      return nil
    }
    return SSHSecretInsertionWindowState(
      windowIdentity: window,
      isEligible: true,
      workspaceID: workspaceID,
      tabID: tabID,
      keyboardOwnerPaneID: paneID)
  }

  private static func capturedPalettePaneMatches(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    workspaceID: WorkspaceID,
    controller: CommandPaletteController?
  ) -> Bool {
    guard controller?.isOpen == true,
      controller?.openedCapturedOwner == .terminal || controller?.openedCapturedOwner == .pane,
      let context = controller?.openedContext
    else {
      return false
    }
    return context.workspace?.id == workspaceID
      && context.workspaceTab?.id == tabID
      && context.keyboardOwnerPane?.id == paneID
  }
}

@MainActor
private final class SSHSecretInsertionApplicationReadinessWaiter {
  private var continuation: CheckedContinuation<Bool, Never>?
  private var observer: NSObjectProtocol?
  private var timeoutTask: Task<Void, Never>?

  func wait() async -> Bool {
    guard !Task.isCancelled else { return false }
    if NSApp.isActive {
      await Task.yield()
      return !Task.isCancelled && NSApp.isActive
    }
    let isReady = await withCheckedContinuation { continuation in
      self.continuation = continuation
      observer = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: NSApp,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          await Task.yield()
          self?.finish(NSApp.isActive)
        }
      }
      timeoutTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(1))
        self?.finish(false)
      }
      if NSApp.isActive {
        Task { @MainActor [weak self] in
          await Task.yield()
          self?.finish(NSApp.isActive)
        }
      }
    }
    return isReady && !Task.isCancelled
  }

  private func finish(_ isReady: Bool) {
    guard let continuation else { return }
    self.continuation = nil
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    timeoutTask?.cancel()
    timeoutTask = nil
    continuation.resume(returning: isReady)
  }
}
