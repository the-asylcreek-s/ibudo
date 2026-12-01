import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI

typealias TerminalRuntimeAdapterFactory =
  @MainActor (
    ConfigurationBootstrapResult?,
    RuntimeTraceRecorder,
    any ActivityEventSink
  ) -> TerminalRuntimeAdapter

@MainActor
enum ExistingTerminalLaunchMode {
  case freshRuntime
  case deferRestoredSession
}

@MainActor
struct TerminalDefaultCWDResolver {
  func defaultLocalCWD() -> String {
    NSHomeDirectory()
  }
}

@MainActor
struct TerminalCWDResolutionWarning: Equatable {
  let workspaceTabID: WorkspaceTabID
  let paneContentID: PaneContentID
  let diagnosticCode: String
}

@MainActor
struct TerminalLocalControlEnvironmentContext: Equatable {
  let socketPath: String
  let appBootID: String
  let workspaceID: WorkspaceID
}

typealias TerminalLocalControlEnvironmentProvider =
  @MainActor (WorkspaceTabID, PaneContentRecord) -> TerminalLocalControlEnvironmentContext?

@MainActor
struct TerminalRuntimeRegistryAssembly {
  let registry: TerminalRuntimeRegistry
  let inputKeyDeliveryService: InputKeyDeliveryService
}

@MainActor
struct TerminalRuntimeLaunchAssembly {
  let registryAssembly: TerminalRuntimeRegistryAssembly
  let bootstrap: TerminalRuntimeBootstrap
}

@MainActor
struct TerminalRuntimeRegistryInputs {
  let configuration: ConfigurationBootstrapResult?
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let activityEventStore: any ActivityEventSink
  let adapterFactory: TerminalRuntimeAdapterFactory
  let sshRemoteCapabilityRuntime: (any SSHRemoteCapabilityRuntimeManaging)?
}

@MainActor
struct TerminalRuntimeLaunchInputs {
  let registryAssembly: TerminalRuntimeRegistryAssembly
  let defaultCWD: String
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let activityEventStore: any ActivityEventSink
  let configuration: ConfigurationBootstrapResult?
  let localControlEnvironmentProvider: TerminalLocalControlEnvironmentProvider
  let cwdWarningRecorder: (TerminalCWDResolutionWarning) -> Void
}

@MainActor
struct TerminalRuntimeConfigurationInputs {
  let configuration: ConfigurationBootstrapResult?
  let storeProvider: @MainActor () -> WorkspaceTabStore
  let allStoreProvider: @MainActor () -> [WorkspaceTabStore]
  let registry: TerminalRuntimeRegistry
  let activityEventStore: any ActivityEventSink
}

@MainActor
struct TerminalRuntimeMetadataAssembly {
  let coordinator: TerminalMetadataCoordinator
}

@MainActor
struct TerminalRuntimeMetadataInputs {
  let workspaceTabStore: WorkspaceTabStore
  let registry: TerminalRuntimeRegistry
  let traceRecorder: @MainActor @Sendable (TerminalRuntimeTraceEvent) -> Void
  let activityEventStore: any ActivityEventSink
  let scheduler: TerminalMetadataScheduling
  let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  let onSessionMetadataChanged: () -> Void
  let onProjectionInvalidated: () -> Void
  let onTerminalWorkingDirectoryReported: (PaneContentID, String, Bool) -> Void
  let syncVisiblePaneContent: (WorkspaceTabID, PaneContentRecord) -> Void
}

@MainActor
struct TerminalRuntimeExitAssembly {
  let router: TerminalExitRouter
}

@MainActor
struct TerminalRuntimeExitInputs {
  let store: WorkspaceTabStore
  let registry: TerminalRuntimeRegistry
  let bootstrap: TerminalRuntimeBootstrap
  let surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let lastPaneExitPolicy: TerminalLastPaneExitPolicy
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let activityEventStore: any ActivityEventSink
  let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  let focusPane: @MainActor @Sendable (PaneContentID, WorkspaceTabID) -> Void
}

@MainActor
final class TerminalLaunchCWDResolver {
  private let defaultTerminalCWD: String
  private let fileManager: FileManager
  private let warningRecorder: (TerminalCWDResolutionWarning) -> Void

  init(
    defaultTerminalCWD: String,
    fileManager: FileManager = .default,
    warningRecorder: @escaping (TerminalCWDResolutionWarning) -> Void = { _ in }
  ) {
    self.defaultTerminalCWD = defaultTerminalCWD
    self.fileManager = fileManager
    self.warningRecorder = warningRecorder
  }

  func resolve(
    requestedCWD: String,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID
  ) -> String {
    if requestedCWD == defaultTerminalCWD || isValidLocalDirectory(requestedCWD) {
      return requestedCWD
    }

    warningRecorder(
      TerminalCWDResolutionWarning(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        diagnosticCode: "invalid_inherited_cwd"
      )
    )
    return defaultTerminalCWD
  }

  private func isValidLocalDirectory(_ path: String) -> Bool {
    guard path.hasPrefix("/") else {
      return false
    }

    var isDirectory = ObjCBool(false)
    guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return false
    }

    return fileManager.isReadableFile(atPath: path)
  }
}

@MainActor
public final class TerminalRuntimeBootstrap {
  let registry: TerminalRuntimeRegistry
  var managedSSHRuntime: ManagedSSHConnectionRuntime?
  /// Replaces an SSH pane with a fresh connection to its saved profile.
  var reconnectSSHPane: @MainActor (PaneContentID) async -> Bool = { _ in false }
  /// Whether `reconnectSSHPane` could replace the pane's connection now, without starting it.
  var canReconnectSSHPane: @MainActor (PaneContentID) -> Bool = { _ in false }
  private let defaultTerminalCWD: String
  private let isForwarded: Bool
  private let cwdResolver: TerminalLaunchCWDResolver
  private let configuration: ConfigurationBootstrapResult?
  var workspaceIDProvider: ((WorkspaceTabID) -> WorkspaceID?)?
  var configurationProvider: (() -> ConfigurationBootstrapResult?)?
  private let configResolver: TerminalRuntimeConfigResolver?
  private let runtimeTraceRecorder: RuntimeTraceRecorder?
  private let activityEventStore: (any ActivityEventSink)?
  private let localControlEnvironmentProvider: TerminalLocalControlEnvironmentProvider?
  private let processEnvironmentProvider: @MainActor () -> [String: String]
  private let hostRepairCoordinator = TerminalHostRepairCoordinator()
  private var recordedRestoredPreparationPaneIDs = Set<PaneContentID>()

  init(
    registry: TerminalRuntimeRegistry,
    defaultTerminalCWD: String,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    cwdResolver: TerminalLaunchCWDResolver? = nil,
    configuration: ConfigurationBootstrapResult? = nil,
    configResolver: TerminalRuntimeConfigResolver? = nil,
    localControlEnvironmentProvider: TerminalLocalControlEnvironmentProvider? = nil,
    isForwarded: Bool = false,
    processEnvironmentProvider: @escaping @MainActor () -> [String: String] = {
      ProcessInfo.processInfo.environment
    }
  ) {
    self.registry = registry
    self.isForwarded = isForwarded
    self.defaultTerminalCWD = defaultTerminalCWD
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.configuration = configuration
    self.configResolver = configResolver
    self.localControlEnvironmentProvider = localControlEnvironmentProvider
    self.processEnvironmentProvider = processEnvironmentProvider
    self.cwdResolver =
      cwdResolver
      ?? TerminalLaunchCWDResolver(
        defaultTerminalCWD: defaultTerminalCWD
      )
  }

  static func makeRegistryAssembly(
    inputs: TerminalRuntimeRegistryInputs
  ) -> TerminalRuntimeRegistryAssembly {
    let registry = registry(
      configuration: inputs.configuration,
      runtimeTraceRecorder: inputs.runtimeTraceRecorder,
      activityEventStore: inputs.activityEventStore,
      adapterFactory: inputs.adapterFactory,
      sshRemoteCapabilityRuntime: inputs.sshRemoteCapabilityRuntime
    )
    return TerminalRuntimeRegistryAssembly(
      registry: registry,
      inputKeyDeliveryService: InputKeyDeliveryService(terminalRuntimeRegistry: registry)
    )
  }

  static func makeLaunchAssembly(
    inputs: TerminalRuntimeLaunchInputs
  ) -> TerminalRuntimeLaunchAssembly {
    let cwdResolver = TerminalLaunchCWDResolver(
      defaultTerminalCWD: inputs.defaultCWD,
      warningRecorder: inputs.cwdWarningRecorder
    )
    let bootstrap = TerminalRuntimeBootstrap(
      registry: inputs.registryAssembly.registry,
      defaultTerminalCWD: inputs.defaultCWD,
      runtimeTraceRecorder: inputs.runtimeTraceRecorder,
      activityEventStore: inputs.activityEventStore,
      cwdResolver: cwdResolver,
      configuration: inputs.configuration,
      configResolver: TerminalConfigRuntimeBridge().resolve,
      localControlEnvironmentProvider: inputs.localControlEnvironmentProvider
    )
    return TerminalRuntimeLaunchAssembly(
      registryAssembly: inputs.registryAssembly,
      bootstrap: bootstrap
    )
  }

  static func makeConfigurationActions(
    inputs: TerminalRuntimeConfigurationInputs
  ) -> TerminalConfigActionHandlers {
    let coordinator = TerminalConfigReloadCoordinator(
      storeProvider: inputs.storeProvider,
      allStoreProvider: inputs.allStoreProvider,
      registry: inputs.registry,
      activityEventStore: inputs.activityEventStore
    )
    return TerminalConfigActionHandlers.reloadBacked(
      coordinator,
      configuration: inputs.configuration
    )
  }

  static func bindMetadata(
    inputs: TerminalRuntimeMetadataInputs
  ) -> TerminalRuntimeMetadataAssembly {
    let terminalMetadataCoordinator = TerminalMetadataCoordinator(
      workspaceTabStore: inputs.workspaceTabStore,
      terminalRuntimeRegistry: inputs.registry,
      traceRecorder: inputs.traceRecorder,
      activityEventStore: inputs.activityEventStore,
      scheduler: inputs.scheduler,
      paneOwnerProvider: inputs.paneOwnerProvider,
      selectedWorkspaceTabStoreProvider: inputs.selectedWorkspaceTabStoreProvider,
      onSessionMetadataChanged: inputs.onSessionMetadataChanged,
      onProjectionInvalidated: inputs.onProjectionInvalidated,
      onTerminalWorkingDirectoryReported: inputs.onTerminalWorkingDirectoryReported,
      syncVisiblePaneContent: inputs.syncVisiblePaneContent
    )
    inputs.registry.bindMetadataHandler {
      [weak terminalMetadataCoordinator] paneContentID, signal in
      terminalMetadataCoordinator?.handle(signal, for: paneContentID)
    }
    return TerminalRuntimeMetadataAssembly(coordinator: terminalMetadataCoordinator)
  }

  static func bindExitRouting(
    inputs: TerminalRuntimeExitInputs
  ) -> TerminalRuntimeExitAssembly {
    let terminalExitRouter = TerminalExitRouter(
      store: inputs.store,
      registry: inputs.registry,
      bootstrap: inputs.bootstrap,
      bonsplitSurfaceRegistry: inputs.surfaceRegistry,
      lastPaneExitPolicy: inputs.lastPaneExitPolicy,
      runtimeTraceRecorder: inputs.runtimeTraceRecorder,
      activityEventStore: inputs.activityEventStore,
      paneOwnerProvider: inputs.paneOwnerProvider,
      selectedWorkspaceTabStoreProvider: inputs.selectedWorkspaceTabStoreProvider,
      workspaceTabMutationObserver: inputs.workspaceTabMutationObserver,
      focusPane: inputs.focusPane
    )
    inputs.bootstrap.managedSSHRuntime?.handleCleanExit = { [weak terminalExitRouter] paneID, resource in
      terminalExitRouter?.handleManagedSSHExit(paneID, resource: resource)
    }
    inputs.registry.bindProcessExitHandler { [weak terminalExitRouter] paneContentID, report in
      terminalExitRouter?.handleExit(paneContentID: paneContentID, report: report)
    }
    return TerminalRuntimeExitAssembly(router: terminalExitRouter)
  }

  func managedSSHPaneIDs(in paneIDs: Set<PaneContentID>) -> Set<PaneContentID> {
    managedSSHRuntime?.managedPaneIDs(in: paneIDs) ?? []
  }

  func repairPreparedTerminalHost(_ paneID: PaneContentID) {
    hostRepairCoordinator.repairHost(for: paneID)
  }

  func closeManagedSSH(paneIDs: Set<PaneContentID>) async throws {
    guard !paneIDs.isEmpty else { return }
    guard let managedSSHRuntime else {
      throw ServerServiceError.unsupported
    }
    try await managedSSHRuntime.close(paneIDs: paneIDs)
  }

  func prepareExistingTerminals(
    in store: WorkspaceTabStore,
    launchMode: ExistingTerminalLaunchMode = .freshRuntime
  ) {
    guard launchMode == .freshRuntime else {
      return
    }
    for tab in store.tabs {
      for paneContent in tab.paneContents
      where paneContent.kind.isTerminalLike && (!isForwarded || paneContent.kind == .terminal) {
        prepare(paneContent, in: tab.id)
      }
    }
  }

  func prepareRestoredLocalTerminals(
    in workspaces: [RestoredWorkspaceRecord],
    restoredTerminalPaneIDs: Set<PaneContentID>
  ) {
    prepareRestoredTerminals(
      in: workspaces,
      restoredLocalTerminalPaneIDs: restoredTerminalPaneIDs,
      restoredSSHTerminalPaneIDs: []
    )
  }

  func prepareRestoredManagedSSH(in store: WorkspaceTabStore) {
    for tab in store.tabs {
      for pane in tab.paneContents where pane.kind == .sshTerminal {
        prepare(pane, in: tab.id, isRestoredLaunch: true)
      }
    }
  }

  func prepareRestoredTerminals(
    in workspaces: [RestoredWorkspaceRecord],
    restoredLocalTerminalPaneIDs: Set<PaneContentID>,
    restoredSSHTerminalPaneIDs: Set<PaneContentID>
  ) {
    var launchedPaneIDs = Set<PaneContentID>()
    for workspace in workspaces {
      for tab in workspace.tabs {
        for paneContent in tab.paneContents
        where paneContent.kind == .terminal
          && restoredLocalTerminalPaneIDs.contains(paneContent.id)
          && launchedPaneIDs.insert(paneContent.id).inserted
        {
          prepare(paneContent, in: tab.id, isRestoredLaunch: true)
        }
        for paneContent in tab.paneContents
        where paneContent.kind == .sshTerminal
          && restoredSSHTerminalPaneIDs.contains(paneContent.id)
          && launchedPaneIDs.insert(paneContent.id).inserted
        {
          prepare(paneContent, in: tab.id, isRestoredLaunch: true)
        }
      }
    }
  }

  func connectCommittedSSHPane(_ pane: PaneContentRecord, in tabID: WorkspaceTabID) {
    guard let managedSSHRuntime else { return }
    prepare(pane, in: tabID)
    Task { await managedSSHRuntime.connect(pane.id) }
  }

  func prepareSyncedPane(_ pane: PaneContentRecord, in tabID: WorkspaceTabID) {
    guard pane.kind != .sshTerminal || managedSSHRuntime != nil else { return }
    prepare(pane, in: tabID)
  }

  func prepare(_ paneContent: PaneContentRecord, in workspaceTabID: WorkspaceTabID) {
    prepare(paneContent, in: workspaceTabID, isRestoredLaunch: false)
  }

  var didPrepareOrdinaryTerminal: ((PaneContentID) -> Void)?

  private func prepare(
    _ paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    isRestoredLaunch: Bool
  ) {
    switch paneContent.kind {
    case .terminal:
      prepareLocalTerminal(paneContent, in: workspaceTabID, isRestoredLaunch: isRestoredLaunch)
      didPrepareOrdinaryTerminal?(paneContent.id)
    case .sshTerminal where !isForwarded || managedSSHRuntime != nil:
      prepareSSHTerminal(paneContent, in: workspaceTabID, isRestoredLaunch: isRestoredLaunch)
    default:
      return
    }
  }

  private func prepareLocalTerminal(
    _ paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    isRestoredLaunch: Bool
  ) {
    let environment = isForwarded ? [:] : terminalEnvironment(for: paneContent, in: workspaceTabID)
    let workspaceID = workspaceIDProvider?(workspaceTabID)
    let requestedCWD = isForwarded || workspaceID != nil
      ? paneContent.terminalContext?.effectiveCWD ?? defaultTerminalCWD
      : terminalCWD(for: paneContent, in: workspaceTabID)
    let remoteCWD = isForwarded && requestedCWD != defaultTerminalCWD ? requestedCWD : nil
    let shouldRecordRestoredPreparation =
      isRestoredLaunch && recordedRestoredPreparationPaneIDs.insert(paneContent.id).inserted
    let result = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        paneIndex: paneContent.displayIndex,
        requestedCWD: requestedCWD,
        environment: environment,
        profileID: paneContent.terminalContext?.terminalProfileID,
        effectiveConfiguration: configResolver?(
          paneContent, environment, configurationProvider?() ?? configuration),
        remoteCWD: remoteCWD,
        workspaceID: workspaceID,
        environmentOverrides: isRestoredLaunch ? [:] : paneContent.terminalContext?.environmentOverrides ?? [:]
      )
    )
    if shouldRecordRestoredPreparation {
      recordRestoredPreparation(
        result,
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        requestedCWD: requestedCWD,
        paneKind: .terminal
      )
    }
  }

  private func prepareSSHTerminal(
    _ paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    isRestoredLaunch: Bool = false
  ) {
    guard let sshContext = paneContent.sshTerminalContext else {
      return
    }
    if let managedSSHRuntime {
      managedSSHRuntime.prepare(
        paneContent,
        configuration: configResolver?(paneContent, [:], configurationProvider?() ?? configuration))
      return
    }
    guard !isForwarded else { return }
    guard let invocation = try? SSHArgvBuilder().buildInvocation(for: sshContext.launchIdentity)
    else {
      return
    }
    let environment = terminalEnvironment(
      for: paneContent,
      in: workspaceTabID,
      processEnvironment: processEnvironmentProvider()
    )
    let result = registry.prepareSSHTerminal(
      SSHTerminalPreparationRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        paneIndex: paneContent.displayIndex,
        launchIdentity: sshContext.launchIdentity,
        argv: invocation,
        environment: environment,
        effectiveConfiguration: configResolver?(
          paneContent, environment, configurationProvider?() ?? configuration)
      )
    )
    if !isRestoredLaunch, result.failureCode != nil {
      recordSSHLaunchFailure(
        result,
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id
      )
    }
    if isRestoredLaunch {
      recordRestoredPreparation(
        result,
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        requestedCWD: nil,
        paneKind: .sshTerminal
      )
    }
  }

  func paneContentRenderer(
    renderFilePreview: @escaping (PaneContentRenderRequest) -> AnyView = { request in
      AnyView(
        FilePreviewPaneView(
          request: request,
          state: .idle,
          dispatch: { _ in
            .unavailable(
              ActionUnavailable(
                reason: "File preview state is not available.",
                diagnosticCode: "file_preview_state_unavailable"
              ))
          }
        )
      )
    },
    renderBrowser: @escaping (PaneContentRenderRequest) -> AnyView = { request in
      AnyView(
        Text("\(request.title) is unavailable.")
          .font(IbudoTheme.swiftUIFont(size: 12))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      )
    },
    renderChanges: @escaping (PaneContentRenderRequest) -> AnyView = { request in
      AnyView(
        Text("\(request.title) is unavailable.")
          .font(IbudoTheme.swiftUIFont(size: 12))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      )
    },
    onRenderTerminal: (@MainActor (PaneContentRenderRequest) -> Void)? = nil,
    onObservedFocus: (@MainActor (PaneContentID) -> Void)? = nil
  ) -> PaneContentRenderer {
    if let onObservedFocus {
      registry.bindObservedFocusHandler(onObservedFocus)
    }
    return PaneContentRenderer(
      render: { [registry, hostRepairCoordinator, weak self] request in
        onRenderTerminal?(request)
        return AnyView(
          terminalHostView(
            registry: registry,
            repairCoordinator: hostRepairCoordinator,
            paneContentID: request.paneContentID,
            isFocused: request.isKeyboardFocused,
            isVisible: request.isVisible,
            sshContext: request.paneContent.sshTerminalContext,
            allowsSSHReplacement: self?.isForwarded == false || self?.managedSSHRuntime != nil,
            reconnectSSHPane: { [weak self] paneContentID in
              await self?.reconnectSSHPane(paneContentID) ?? false
            }
          ))
      },
      renderFilePreview: renderFilePreview,
      renderBrowser: renderBrowser,
      renderChanges: renderChanges,
      repairVisibleContent: { [hostRepairCoordinator] requests in
        hostRepairCoordinator.schedulePostLayoutRepair(for: requests)
      }
    )
  }

  static func registry(
    configuration: ConfigurationBootstrapResult?,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: any ActivityEventSink,
    adapterFactory: TerminalRuntimeAdapterFactory,
    sshRemoteCapabilityRuntime: (any SSHRemoteCapabilityRuntimeManaging)?
  ) -> TerminalRuntimeRegistry {
    let adapter = adapterFactory(configuration, runtimeTraceRecorder, activityEventStore)
    return TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: sshRemoteCapabilityRuntime
    ) { event in
      recordTraceEvent(
        event,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
    }
  }

  private func terminalCWD(
    for paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID
  ) -> String {
    let requestedCWD =
      paneContent.terminalContext?.effectiveCWD
      ?? paneContent.terminalContext?.requestedCWD
      ?? defaultTerminalCWD
    return cwdResolver.resolve(
      requestedCWD: requestedCWD,
      workspaceTabID: workspaceTabID,
      paneContentID: paneContent.id
    )
  }

  private func terminalEnvironment(
    for paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    processEnvironment: [String: String] = [:]
  ) -> [String: String] {
    Self.terminalEnvironment(
      for: paneContent,
      in: workspaceTabID,
      localControl: localControlEnvironmentProvider?(workspaceTabID, paneContent),
      processEnvironment: processEnvironment
    )
  }

  static func terminalEnvironment(
    for paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    localControl: TerminalLocalControlEnvironmentContext? = nil,
    processEnvironment: [String: String] = [:]
  ) -> [String: String] {
    var environment = processEnvironment
    environment.merge(paneContent.terminalContext?.environmentOverrides ?? [:]) {
      _, override in override
    }
    if let localControl {
      environment["IBUDO_SOCKET_PATH"] = localControl.socketPath
      environment["IBUDO_APP_BOOT_ID"] = localControl.appBootID
      environment["IBUDO_WORKSPACE_ID"] = localControl.workspaceID.rawValue
    }
    environment["IBUDO_WORKSPACE_TAB_ID"] = workspaceTabID.rawValue
    environment["IBUDO_PANE_ID"] = paneContent.id.rawValue
    environment["IBUDO_PANE_INDEX"] = "\(paneContent.displayIndex)"
    return environment
  }

  private func recordRestoredPreparation(
    _ result: TerminalPrepareResult,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    requestedCWD: String?,
    paneKind: PaneKind
  ) {
    guard let runtimeTraceRecorder else {
      return
    }
    let name: String
    switch (paneKind, result.failureCode) {
    case (.sshTerminal, nil):
      name = "ssh.restore.launch"
    case (.sshTerminal, _?):
      name = "ssh.restore.launch_failed"
    case (_, nil):
      name = "terminal.restore.prepare"
    case (_, _?):
      name = "terminal.restore.prepare_failed"
    }
    Self.recordTraceEvent(
      TerminalRuntimeTraceEvent(
        name: name,
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        requestedCWD: requestedCWD,
        state: result.state,
        failureCode: result.failureCode
      ),
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore
    )
  }

  private func recordSSHLaunchFailure(
    _ result: TerminalPrepareResult,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID
  ) {
    guard let runtimeTraceRecorder else {
      return
    }
    Self.recordTraceEvent(
      TerminalRuntimeTraceEvent(
        name: "ssh.launch_failed",
        workspaceTabID: workspaceTabID,
        paneContentID: paneContentID,
        state: result.state,
        failureCode: result.failureCode
      ),
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore
    )
  }
}
