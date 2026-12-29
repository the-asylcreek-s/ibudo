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
  var pasteboard: NSPasteboard = .general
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
struct TerminalRuntimeMetadataAssembly {
  let coordinator: TerminalMetadataCoordinator
}

@MainActor
struct TerminalRuntimeMetadataInputs {
  let workspaceTabStore: WorkspaceTabStore
  let registry: TerminalRuntimeRegistry
  let traceRecorder: @MainActor @Sendable (TerminalRuntimeTraceEvent) -> Void
  let activityEventStore: any ActivityEventSink
  let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  let onSessionMetadataChanged: () -> Void
  let onProjectionInvalidated: () -> Void
  let onTerminalWorkingDirectoryReported: (PaneContentID, String) -> Void
  let onCommandFinished: (PaneContentID) -> Void
  let syncVisiblePaneContent: (WorkspaceTabID, PaneContentRecord) -> Void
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
    isForwarded: Bool = false
  ) {
    self.registry = registry
    self.isForwarded = isForwarded
    self.defaultTerminalCWD = defaultTerminalCWD
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
    self.configuration = configuration
    self.configResolver = configResolver
    self.localControlEnvironmentProvider = localControlEnvironmentProvider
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
      pasteboard: inputs.pasteboard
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

  static func bindMetadata(
    inputs: TerminalRuntimeMetadataInputs
  ) -> TerminalRuntimeMetadataAssembly {
    let terminalMetadataCoordinator = TerminalMetadataCoordinator(
      workspaceTabStore: inputs.workspaceTabStore,
      terminalRuntimeRegistry: inputs.registry,
      traceRecorder: inputs.traceRecorder,
      activityEventStore: inputs.activityEventStore,
      paneOwnerProvider: inputs.paneOwnerProvider,
      selectedWorkspaceTabStoreProvider: inputs.selectedWorkspaceTabStoreProvider,
      onSessionMetadataChanged: inputs.onSessionMetadataChanged,
      onProjectionInvalidated: inputs.onProjectionInvalidated,
      onTerminalWorkingDirectoryReported: inputs.onTerminalWorkingDirectoryReported,
      onCommandFinished: inputs.onCommandFinished,
      syncVisiblePaneContent: inputs.syncVisiblePaneContent
    )
    inputs.registry.bindMetadataHandler {
      [weak terminalMetadataCoordinator] paneContentID, signal in
      terminalMetadataCoordinator?.handle(signal, for: paneContentID)
    }
    return TerminalRuntimeMetadataAssembly(coordinator: terminalMetadataCoordinator)
  }

  /// The server applies the exit policy and sends the changed rows. An exit only marks the
  /// process as exited.
  static func bindProcessExit(registry: TerminalRuntimeRegistry, bootstrap: TerminalRuntimeBootstrap) {
    registry.bindProcessExitHandler { [weak registry, weak bootstrap] paneContentID, report in
      guard let registry, let bootstrap, bootstrap.managedSSHPaneIDs(in: [paneContentID]).isEmpty,
        registry.managedSSHResource(for: paneContentID) == nil
      else { return }
      registry.processExited(paneContentID, report: report, retainingSurface: true)
    }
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

  func prepareSyncedPane(_ pane: PaneContentRecord, in tabID: WorkspaceTabID) {
    guard pane.kind != .sshTerminal || managedSSHRuntime != nil else { return }
    prepare(pane, in: tabID)
  }

  func prepare(_ paneContent: PaneContentRecord, in workspaceTabID: WorkspaceTabID) {
    prepare(paneContent, in: workspaceTabID, isRestoredLaunch: false)
  }

  private func prepare(
    _ paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    isRestoredLaunch: Bool
  ) {
    switch paneContent.kind {
    case .terminal:
      prepareLocalTerminal(paneContent, in: workspaceTabID, isRestoredLaunch: isRestoredLaunch)
    case .sshTerminal where !isForwarded || managedSSHRuntime != nil:
      prepareManagedSSHPane(paneContent)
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
        effectiveConfiguration: configResolver?(configurationProvider?() ?? configuration),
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
        requestedCWD: requestedCWD
      )
    }
  }

  private func prepareManagedSSHPane(_ paneContent: PaneContentRecord) {
    guard paneContent.sshTerminalContext != nil else { return }
    managedSSHRuntime?.prepare(paneContent)
  }

  func managedSSHConfiguration() -> EffectiveTerminalConfiguration? {
    configResolver?(configurationProvider?() ?? configuration)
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
    renderDiff: @escaping (PaneContentRenderRequest) -> AnyView = { request in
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
      render: { [self, registry] request in
        onRenderTerminal?(request)
        return AnyView(
          PanePopupSlot(
            isInPopup: { registry.popup.paneIDs.contains(request.paneContentID) },
            putBack: { registry.popup.putBack?(request.paneContentID) }
          ) {
            self.terminalView(
              for: request.paneContent, isFocused: request.isKeyboardFocused,
              isVisible: request.isVisible, onObservedFocus: onObservedFocus)
          })
      },
      renderFilePreview: renderFilePreview,
      renderBrowser: renderBrowser,
      renderDiff: renderDiff,
      repairVisibleContent: { [hostRepairCoordinator] requests in
        hostRepairCoordinator.schedulePostLayoutRepair(for: requests)
      }
    )
  }

  /// The pane's terminal as a popup or the floating pane shows it. It reports no observed focus,
  /// so the main window's selection stays.
  func ownWindowTerminalView(for pane: PaneContentRecord) -> AnyView {
    AnyView(terminalView(for: pane, isFocused: true, isVisible: true, hasOwnWindow: true))
  }

  private func terminalView(
    for pane: PaneContentRecord, isFocused: Bool, isVisible: Bool, hasOwnWindow: Bool = false,
    onObservedFocus: (@MainActor (PaneContentID) -> Void)? = nil
  ) -> some View {
    terminalHostView(
      registry: registry,
      repairCoordinator: hostRepairCoordinator,
      paneContentID: pane.id,
      isFocused: isFocused,
      isVisible: isVisible,
      sshContext: pane.sshTerminalContext,
      allowsSSHReplacement: !isForwarded || managedSSHRuntime != nil,
      hasOwnWindow: hasOwnWindow,
      reconnectSSHPane: { [weak self] paneContentID in
        guard let self, canReconnectSSHPane(paneContentID) else { return false }
        // Claim the clicked pane now so a later focus change wins during reconnect.
        onObservedFocus?(paneContentID)
        return await reconnectSSHPane(paneContentID)
      })
  }

  static func registry(
    configuration: ConfigurationBootstrapResult?,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: any ActivityEventSink,
    adapterFactory: TerminalRuntimeAdapterFactory,
    pasteboard: NSPasteboard = .general
  ) -> TerminalRuntimeRegistry {
    let adapter = adapterFactory(configuration, runtimeTraceRecorder, activityEventStore)
    return TerminalRuntimeRegistry(
      adapter: adapter,
      pasteboard: pasteboard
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
    in workspaceTabID: WorkspaceTabID
  ) -> [String: String] {
    Self.terminalEnvironment(
      for: paneContent,
      in: workspaceTabID,
      localControl: localControlEnvironmentProvider?(workspaceTabID, paneContent)
    )
  }

  static func terminalEnvironment(
    for paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID,
    localControl: TerminalLocalControlEnvironmentContext? = nil
  ) -> [String: String] {
    var environment: [String: String] = [:]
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
    requestedCWD: String?
  ) {
    guard let runtimeTraceRecorder else {
      return
    }
    let name =
      result.failureCode == nil ? "terminal.restore.prepare" : "terminal.restore.prepare_failed"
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
}

/// Reconnect SSH Pane, for this Mac's panes and for a forwarded workspace's.
extension TerminalRuntimeBootstrap {
  private nonisolated static let sshPaneIsUp = ActionUnavailable(
    reason: "Select an SSH pane whose connection has dropped.",
    diagnosticCode: "ssh_reconnect_unavailable")

  var reconnectSSHPaneAvailability: ActionAvailabilityEvaluator {
    { [weak self] _, context in
      guard Thread.isMainThread else { return .unavailable(Self.sshPaneIsUp) }
      return MainActor.assumeIsolated {
        self?.droppedSSHPane(context) == nil ? .unavailable(Self.sshPaneIsUp) : .available
      }
    }
  }

  var reconnectSSHPaneAction: AsyncActionHandler {
    { [weak self] request, context, _, _ in
      guard let self, let paneID = droppedSSHPane(context) else {
        return .unavailable(Self.sshPaneIsUp)
      }
      if await reconnectSSHPane(paneID) {
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
      let message = SSHReconnectFailure.message
      return .failed(
        ActionDispatchFailure(
          message: message,
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id, domain: .ssh, severity: .error, recovery: .retryable,
            message: message, diagnosticCode: "ssh_reconnect_failed")))
    }
  }

  private func droppedSSHPane(_ context: ActionContextSnapshot) -> PaneContentID? {
    guard let pane = context.selectedPane, pane.kind == .sshTerminal, canReconnectSSHPane(pane.id)
    else { return nil }
    return pane.id
  }
}
