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
  case manual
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
  let isRunning: Bool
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
    let processSnapshot: @MainActor (PaneContentID) -> SSHSecretInsertionProcessState?
    let isFocusRealized: @MainActor (PaneContentID, AnyObject) -> Bool
    let supportsDelivery: @MainActor (PaneContentID, SSHProcessGeneration) -> Bool
    let retrieve: SSHSecretInsertionCoordinator.Retrieval
    let scheduler: SSHSecretRetrievalScheduler
    let deliver: @MainActor (Data, PaneContentID, SSHProcessGeneration) -> SSHSecretDeliveryResult
    let diagnostics: SSHSecretInsertionDiagnostics.Sink
    let transitionRevision: @MainActor () -> UInt64
    let observeProfileChanges:
      (@MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void)?
    let monitorsApplicationTransitions: Bool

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
      processSnapshot:
        @escaping @MainActor (PaneContentID) -> SSHSecretInsertionProcessState?,
      isFocusRealized: @escaping @MainActor (PaneContentID, AnyObject) -> Bool,
      supportsDelivery:
        @escaping @MainActor (PaneContentID, SSHProcessGeneration) -> Bool,
      retrieve: @escaping SSHSecretInsertionCoordinator.Retrieval,
      scheduler: SSHSecretRetrievalScheduler = .live,
      deliver:
        @escaping @MainActor (Data, PaneContentID, SSHProcessGeneration) ->
        SSHSecretDeliveryResult,
      diagnostics: @escaping SSHSecretInsertionDiagnostics.Sink = { _ in },
      transitionRevision: @escaping @MainActor () -> UInt64 = { 0 },
      observeProfileChanges:
        (@MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void)? = nil,
      monitorsApplicationTransitions: Bool = false
    ) {
      self.resolveWindow = resolveWindow
      self.resolveCapturedWindow = resolveCapturedWindow
      self.resolvePane = resolvePane
      self.readProfile = readProfile
      self.readCredentialLinks = readCredentialLinks
      self.processSnapshot = processSnapshot
      self.isFocusRealized = isFocusRealized
      self.supportsDelivery = supportsDelivery
      self.retrieve = retrieve
      self.scheduler = scheduler
      self.deliver = deliver
      self.diagnostics = diagnostics
      self.transitionRevision = transitionRevision
      self.observeProfileChanges = observeProfileChanges
      self.monitorsApplicationTransitions = monitorsApplicationTransitions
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

    var unavailable: ActionUnavailable {
      switch self {
      case .generic: sshSecretInsertionUnavailableReason
      case .profileUnavailable: sshSecretInsertionProfileUnavailableReason
      case .purposeNotConfigured: sshSecretInsertionNotConfiguredReason
      }
    }
  }

  private struct ContinuitySnapshot {
    let transitionRevision: UInt64
    let applicationRevision: UInt64
  }

  private let dependencies: Dependencies
  private let coordinator: SSHSecretInsertionCoordinator
  private var activeTargets: [UUID: SSHSecretInsertionTarget] = [:]
  private var invalidatedOperations: Set<UUID> = []
  private var applicationRevision: UInt64 = 0
  private var cancelProfileObservation: (@MainActor () -> Void)?
  private var applicationObservers: [NSObjectProtocol] = []

  init(dependencies: Dependencies) {
    self.dependencies = dependencies
    coordinator = SSHSecretInsertionCoordinator(
      retrieve: dependencies.retrieve,
      scheduler: dependencies.scheduler,
      diagnostics: dependencies.diagnostics)
    cancelProfileObservation = dependencies.observeProfileChanges? { [weak self] in
      self?.invalidateChangedPurposeLinks()
    }
    if dependencies.monitorsApplicationTransitions {
      installApplicationObservers()
    }
  }

  isolated deinit {
    cancelProfileObservation?()
    applicationObservers.forEach(NotificationCenter.default.removeObserver)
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
    let operationID = UUID()
    activeTargets[operationID] = captured.target
    let continuity = ContinuitySnapshot(
      transitionRevision: dependencies.transitionRevision(),
      applicationRevision: applicationRevision)
    defer {
      activeTargets[operationID] = nil
      invalidatedOperations.remove(operationID)
    }
    return await coordinator.insertResult(target: captured.target) { [weak self] target, bytes in
      guard let self,
        !self.invalidatedOperations.contains(operationID),
        self.dependencies.transitionRevision() == continuity.transitionRevision,
        self.applicationRevision == continuity.applicationRevision,
        self.resolve(
          purpose,
          window: self.dependencies.resolveWindow(),
          requiresRealizedFocus: true,
          allowingInFlight: target) == captured
      else { return .targetChanged }
      return Self.mapDelivery(
        self.dependencies.deliver(bytes, target.paneContentID, target.processGeneration))
    }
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
    return links.contains(where: { $0.purpose == purpose })
      ? .generic : .purposeNotConfigured
  }

  private func invalidateChangedPurposeLinks() {
    for (operationID, target) in activeTargets {
      guard dependencies.readProfile(target.profileID) == .valid,
        let links = try? dependencies.readCredentialLinks(target.profileID),
        links.filter({ $0.purpose == target.purpose }).map(\.credentialID)
          == [target.credentialID]
      else {
        invalidatedOperations.insert(operationID)
        continue
      }
    }
  }

  private func installApplicationObservers() {
    let center = NotificationCenter.default
    applicationObservers.append(
      center.addObserver(
        forName: NSApplication.didResignActiveNotification,
        object: NSApp,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.applicationRevision &+= 1 }
      })
    applicationObservers.append(
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, !self.activeTargets.isEmpty,
            let window = NSApp.keyWindow,
            self.dependencies.resolveWindow()?.windowIdentity !== window
          else { return }
          self.applicationRevision &+= 1
        }
      })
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
      let process = dependencies.processSnapshot(paneID),
      process.isRunning,
      !requiresRealizedFocus || dependencies.isFocusRealized(paneID, window.windowIdentity),
      dependencies.supportsDelivery(paneID, process.generation),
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
          switch context.launchIdentity {
          case .manual: return .manual
          case .profile(let profileID, _, _): return .profile(profileID)
          }
        },
        readProfile: { profileID in
          do {
            guard let result = try inputs.ssh.readProfile(profileID) else { return .missing }
            guard case .valid = result else { return .invalid }
            return .valid
          } catch {
            return .missing
          }
        },
        readCredentialLinks: { profileID in
          try inputs.ssh.credentialReferences(profileID).map {
            SSHSecretInsertionCredentialLink(
              purpose: $0.purpose,
              credentialID: $0.reference.id)
          }
        },
        processSnapshot: { paneID in
          registry.sshProcessSnapshot(for: paneID).map {
            SSHSecretInsertionProcessState(
              generation: $0.generation,
              isRunning: $0.state == .running)
          }
        },
        isFocusRealized: { paneID, windowIdentity in
          guard let window = windowIdentity as? NSWindow else { return false }
          return registry.isFocusRealized(paneID, in: window)
        },
        supportsDelivery: { paneID, generation in
          registry.supportsSSHSecretDelivery(
            to: paneID,
            expectedGeneration: generation)
        },
        retrieve: inputs.ssh.retrieveCredential,
        deliver: { bytes, paneID, generation in
          registry.deliverSSHSecret(
            bytes,
            to: paneID,
            expectedGeneration: generation)
        },
        diagnostics: inputs.ssh.secretInsertionDiagnostics,
        transitionRevision: {
          runtimeReference.runtime?.focusTransitionCoordinator.transitionRevision ?? 0
        },
        observeProfileChanges: { observer in
          let observation = inputs.ssh.observeProfileChanges([.databaseSnapshot], observer)
          return { observation.cancel() }
        },
        monitorsApplicationTransitions: true))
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
    guard let context = AppShellRouteContextProvider.actionContextForWindow(window),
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
      let liveContext = AppShellRouteContextProvider.actionContextForWindow(window),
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
