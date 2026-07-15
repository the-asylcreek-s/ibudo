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
    ActivityEventStore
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
  let resolvedCWD: String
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
  let activityEventStore: ActivityEventStore
  let adapterFactory: TerminalRuntimeAdapterFactory
}

@MainActor
struct TerminalRuntimeLaunchInputs {
  let registryAssembly: TerminalRuntimeRegistryAssembly
  let defaultCWD: String
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let activityEventStore: ActivityEventStore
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
  let activityEventStore: ActivityEventStore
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
  let activityEventStore: ActivityEventStore
  let scheduler: TerminalMetadataScheduling
  let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  let onSessionMetadataChanged: () -> Void
  let onProjectionInvalidated: () -> Void
  let onTerminalContextMetadataChanged: () -> Void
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
  let activityEventStore: ActivityEventStore
  let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  let focusPane: @MainActor @Sendable (PaneContentID, WorkspaceTabID) -> Void
}

private struct TerminalCWDResolution {
  let resolvedCWD: String
  let warning: TerminalCWDResolutionWarning?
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
        diagnosticCode: "invalid_inherited_cwd",
        resolvedCWD: defaultTerminalCWD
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
  private let defaultTerminalCWD: String
  private let cwdResolver: TerminalLaunchCWDResolver
  private let configuration: ConfigurationBootstrapResult?
  private let configResolver: TerminalRuntimeConfigResolver?
  private let runtimeTraceRecorder: RuntimeTraceRecorder?
  private let activityEventStore: ActivityEventStore?
  private let localControlEnvironmentProvider: TerminalLocalControlEnvironmentProvider?
  private let hostRepairCoordinator = TerminalHostRepairCoordinator()
  private var recordedRestoredLaunchPaneIDs = Set<PaneContentID>()

  init(
    registry: TerminalRuntimeRegistry,
    defaultTerminalCWD: String,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    cwdResolver: TerminalLaunchCWDResolver? = nil,
    configuration: ConfigurationBootstrapResult? = nil,
    configResolver: TerminalRuntimeConfigResolver? = nil,
    localControlEnvironmentProvider: TerminalLocalControlEnvironmentProvider? = nil
  ) {
    self.registry = registry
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
      adapterFactory: inputs.adapterFactory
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
      onTerminalContextMetadataChanged: inputs.onTerminalContextMetadataChanged,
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
    inputs.registry.bindProcessExitHandler { [weak terminalExitRouter] paneContentID, report in
      terminalExitRouter?.handleExit(paneContentID: paneContentID, report: report)
    }
    return TerminalRuntimeExitAssembly(router: terminalExitRouter)
  }

  func prepareExistingTerminals(
    in store: WorkspaceTabStore,
    launchMode: ExistingTerminalLaunchMode = .freshRuntime
  ) {
    guard launchMode == .freshRuntime else {
      return
    }
    for tab in store.tabs {
      for paneContent in tab.paneContents where paneContent.kind.isTerminalLike {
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
    case .sshTerminal:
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
    let environment = terminalEnvironment(for: paneContent, in: workspaceTabID)
    let cwdResolution = terminalCWD(for: paneContent, in: workspaceTabID)
    let shouldRecordRestoredLaunch =
      isRestoredLaunch && recordedRestoredLaunchPaneIDs.insert(paneContent.id).inserted
    if shouldRecordRestoredLaunch, let warning = cwdResolution.warning {
      recordRestoreCWDFallback(warning)
    }
    let result = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        paneIndex: paneContent.displayIndex,
        requestedCWD: cwdResolution.resolvedCWD,
        environment: environment,
        profileID: paneContent.terminalContext?.terminalProfileID,
        effectiveConfiguration: configResolver?(paneContent, environment, configuration)
      )
    )
    if shouldRecordRestoredLaunch {
      recordRestoredLaunch(
        result,
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        requestedCWD: cwdResolution.resolvedCWD,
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
    guard let invocation = try? SSHArgvBuilder().buildInvocation(for: sshContext.hostIntent) else {
      return
    }
    let environment = terminalEnvironment(for: paneContent, in: workspaceTabID)
    let result = registry.prepareSSHTerminal(
      SSHTerminalLaunchRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        paneIndex: paneContent.displayIndex,
        hostIntent: sshContext.hostIntent,
        argv: invocation,
        environment: environment,
        effectiveConfiguration: configResolver?(paneContent, environment, configuration)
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
      recordRestoredLaunch(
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
      render: { [registry, hostRepairCoordinator] request in
        onRenderTerminal?(request)
        return AnyView(
          TerminalHostView(
            registry: registry,
            repairCoordinator: hostRepairCoordinator,
            paneContentID: request.paneContentID,
            isFocused: request.isKeyboardFocused
          ))
      },
      renderFilePreview: renderFilePreview,
      renderBrowser: renderBrowser,
      repairVisibleContent: { [hostRepairCoordinator] requests in
        hostRepairCoordinator.schedulePostLayoutRepair(for: requests)
      }
    )
  }

  static func registry(
    configuration: ConfigurationBootstrapResult?,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore,
    adapterFactory: TerminalRuntimeAdapterFactory
  ) -> TerminalRuntimeRegistry {
    let adapter = adapterFactory(configuration, runtimeTraceRecorder, activityEventStore)
    return TerminalRuntimeRegistry(adapter: adapter) { event in
      recordTraceEvent(
        event,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
    }
  }

  static func recordTraceEvent(
    _ event: TerminalRuntimeTraceEvent,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore?
  ) {
    let attributes = event.attributes.reduce(
      into: [String: RuntimeTraceAttributeValue]()
    ) { result, pair in
      result[pair.key] = .string(pair.value)
    }
    let span = runtimeTraceRecorder.startSpan(
      name: event.name,
      category: .paneLifecycle,
      attributes: attributes
    )
    if let activityEventStore {
      recordActivityEventIfNeeded(
        for: event,
        spanContext: span.context,
        activityEventStore: activityEventStore
      )
    }
    span.finish(status: runtimeTraceStatus(for: event))
  }

  private static func runtimeTraceStatus(for event: TerminalRuntimeTraceEvent) -> RuntimeTraceStatus
  {
    switch event.name {
    case "terminal.lifecycle.surface_failed", "terminal.restore.launch_failed",
      "ssh.launch_failed", "ssh.restore.launch_failed":
      .failed
    default:
      .succeeded
    }
  }

  private static func recordActivityEventIfNeeded(
    for event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    switch event.name {
    case "terminal.lifecycle.surface_failed":
      recordTerminalSurfaceFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "terminal.restore.cwd_fallback":
      recordRestoreCWDFallbackActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "terminal.restore.launch_failed":
      recordRestoreLaunchFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "ssh.launch_failed":
      recordSSHLaunchFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    case "ssh.restore.launch_failed":
      recordSSHRestoreLaunchFailureActivity(
        event,
        spanContext: spanContext,
        activityEventStore: activityEventStore
      )
    default:
      return
    }
  }

  private static func recordTerminalSurfaceFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    let diagnosticCode = event.failureCode?.rawValue ?? "terminal_surface_failed"
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.surface.failed",
        severity: .error,
        status: .failed,
        summary: "Terminal surface creation failed",
        diagnosticCode: diagnosticCode,
        recovery: .needsUserAction,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .terminal,
          cwd: event.requestedCWD,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordRestoreCWDFallbackActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.restore.cwd_fallback",
        severity: .warning,
        status: .recovered,
        summary: "Restored terminal cwd fell back to default",
        diagnosticCode: event.metadataAttributes["diagnostic.code"] ?? "invalid_inherited_cwd",
        recovery: .autoRecovered,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .terminal,
          cwd: event.effectiveCWD,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordRestoreLaunchFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    let diagnosticCode = event.failureCode?.rawValue ?? "terminal_restore_launch_failed"
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.restore.launch.failed",
        severity: .error,
        status: .failed,
        summary: "Restored terminal launch failed",
        diagnosticCode: diagnosticCode,
        recovery: .retryable,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .terminal,
          cwd: event.requestedCWD,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private static func recordSSHLaunchFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    recordSSHLaunchActivity(
      event,
      eventType: "ssh.launch.failed",
      summary: "SSH launch failed",
      diagnosticCode: event.failureCode?.rawValue ?? "ssh_launch_failed",
      spanContext: spanContext,
      activityEventStore: activityEventStore
    )
  }

  private static func recordSSHRestoreLaunchFailureActivity(
    _ event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    recordSSHLaunchActivity(
      event,
      eventType: "ssh.restore.launch.failed",
      summary: "Restored SSH launch failed",
      diagnosticCode: event.failureCode?.rawValue ?? "ssh_restore_launch_failed",
      spanContext: spanContext,
      activityEventStore: activityEventStore
    )
  }

  private static func recordSSHLaunchActivity(
    _ event: TerminalRuntimeTraceEvent,
    eventType: String,
    summary: String,
    diagnosticCode: String,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .ssh,
        eventType: eventType,
        severity: .error,
        status: .failed,
        summary: summary,
        diagnosticCode: diagnosticCode,
        recovery: .retryable,
        context: ActivityEventContext(
          workspaceTabID: event.workspaceTabID,
          paneID: event.paneContentID,
          paneKind: .sshTerminal,
          scopeType: .pane,
          scopeID: event.paneContentID.rawValue
        ),
        traceID: spanContext.traceID,
        spanID: spanContext.spanID
      )
    )
  }

  private func terminalCWD(
    for paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID
  ) -> TerminalCWDResolution {
    let requestedCWD =
      paneContent.terminalContext?.effectiveCWD
      ?? paneContent.terminalContext?.requestedCWD
      ?? defaultTerminalCWD
    let resolvedCWD = cwdResolver.resolve(
      requestedCWD: requestedCWD,
      workspaceTabID: workspaceTabID,
      paneContentID: paneContent.id
    )
    let warning =
      resolvedCWD == requestedCWD
      ? nil
      : TerminalCWDResolutionWarning(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        diagnosticCode: "invalid_inherited_cwd",
        resolvedCWD: resolvedCWD
      )
    return TerminalCWDResolution(resolvedCWD: resolvedCWD, warning: warning)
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
    var environment = paneContent.terminalContext?.environmentOverrides ?? [:]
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

  private func recordRestoreCWDFallback(_ warning: TerminalCWDResolutionWarning) {
    guard let runtimeTraceRecorder else {
      return
    }
    Self.recordTraceEvent(
      TerminalRuntimeTraceEvent(
        name: "terminal.restore.cwd_fallback",
        workspaceTabID: warning.workspaceTabID,
        paneContentID: warning.paneContentID,
        effectiveCWD: warning.resolvedCWD,
        state: .recorded,
        metadataAttributes: ["diagnostic.code": warning.diagnosticCode]
      ),
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore
    )
  }

  private func recordRestoredLaunch(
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
      name = "terminal.restore.launch"
    case (_, _?):
      name = "terminal.restore.launch_failed"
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

@MainActor
final class TerminalHostRepairCoordinator {
  private var containers: [WeakTerminalHostContainer] = []

  func register(_ container: TerminalHostContainerView) {
    pruneContainers()
    guard !containers.contains(where: { $0.value === container }) else {
      return
    }
    containers.append(WeakTerminalHostContainer(container))
  }

  func unregister(_ container: TerminalHostContainerView) {
    containers.removeAll { $0.value == nil || $0.value === container }
  }

  func schedulePostLayoutRepair(for requests: [PaneContentRenderRequest]) {
    repairVisibleHosts(requests)
    Task { @MainActor [weak self] in
      self?.repairVisibleHosts(requests)
    }
  }

  func repairVisibleHosts(_ requests: [PaneContentRenderRequest]) {
    pruneContainers()
    for request in requests where request.kind.isTerminalLike {
      container(for: request.paneContentID)?.repairHost()
    }
  }

  private func container(for paneContentID: PaneContentID) -> TerminalHostContainerView? {
    let matches = containers.compactMap(\.value).filter { $0.currentPaneContentID == paneContentID }
    return matches.first(where: { $0.window != nil }) ?? matches.first
  }

  private func pruneContainers() {
    containers.removeAll { $0.value == nil }
  }
}

private final class WeakTerminalHostContainer {
  weak var value: TerminalHostContainerView?

  init(_ value: TerminalHostContainerView) {
    self.value = value
  }
}

@MainActor
final class TerminalHostContainerView: NSView {
  private let registry: TerminalRuntimeRegistry
  private let repairCoordinator: TerminalHostRepairCoordinator
  private var paneContentID: PaneContentID
  private var isFocused: Bool
  private var focusedPaneContentID: PaneContentID?
  private var focusPresentation: TerminalHostFocusPresentation?
  private var hostedView: NSView?
  private var lastResize: TerminalHostResize?

  var currentPaneContentID: PaneContentID {
    paneContentID
  }

  init(
    registry: TerminalRuntimeRegistry,
    repairCoordinator: TerminalHostRepairCoordinator = TerminalHostRepairCoordinator(),
    paneContentID: PaneContentID,
    isFocused: Bool
  ) {
    self.registry = registry
    self.repairCoordinator = repairCoordinator
    self.paneContentID = paneContentID
    self.isFocused = isFocused
    super.init(frame: .zero)
    repairCoordinator.register(self)
    installHost(for: paneContentID)
    routeFocusPresentationIfNeeded()
  }

  deinit {
    MainActor.assumeIsolated {
      repairCoordinator.unregister(self)
    }
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func update(paneContentID: PaneContentID, isFocused: Bool) {
    let paneChanged = paneContentID != self.paneContentID
    self.isFocused = isFocused

    let needsHostInstall = paneChanged || !hostedViewIsAttached
    guard needsHostInstall else {
      applyHostedFrame()
      routeResizeIfNeeded()
      routeFocusPresentationIfNeeded()
      return
    }

    self.paneContentID = paneContentID
    installHost(for: paneContentID)
    routeFocusPresentationIfNeeded()
  }

  func repairHost() {
    ensureHostedViewAttached()
    applyHostedFrame()
    routeResizeIfNeeded()
    if let window, hostedView?.window === window {
      registry.hostDidAttach(paneContentID)
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    applyHostedFrame()
    routeResizeIfNeeded()
  }

  override func layout() {
    super.layout()
    applyHostedFrame()
    routeResizeIfNeeded()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      ensureHostedViewAttached()
    }
    routeResizeIfNeeded()
    guard window != nil else {
      focusedPaneContentID = nil
      focusPresentation = nil
      return
    }

    focusedPaneContentID = nil
    focusPresentation = nil
    if !isFocused, !registry.isFocusRealized(paneContentID) {
      routeFocusPresentationIfNeeded()
    }
    if hostedView != nil {
      registry.hostDidAttach(paneContentID)
    }
    if isFocused {
      routeFocusPresentationIfNeeded()
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    routeResizeIfNeeded()
  }

  private func installHost(for paneContentID: PaneContentID) {
    hostedView?.removeFromSuperview()
    let nextHostedView = registry.hostView(for: paneContentID)
    if nextHostedView.superview !== self {
      nextHostedView.removeFromSuperview()
    }
    nextHostedView.frame = bounds
    nextHostedView.autoresizingMask = [.width, .height]
    addSubview(nextHostedView)
    hostedView = nextHostedView
    lastResize = nil
    routeResizeIfNeeded()
  }

  private var hostedViewIsAttached: Bool {
    guard let hostedView else {
      return false
    }
    return hostedView.superview === self
  }

  private func ensureHostedViewAttached() {
    guard !hostedViewIsAttached else {
      return
    }
    installHost(for: paneContentID)
  }

  private func applyHostedFrame() {
    hostedView?.frame = bounds
  }

  private func routeResizeIfNeeded() {
    let size = bounds.size
    guard size.width > 0, size.height > 0 else {
      return
    }

    let resize = TerminalHostResize(
      paneContentID: paneContentID,
      size: size,
      scale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    )
    guard resize != lastResize else {
      return
    }

    lastResize = resize
    registry.resize(paneContentID, to: resize.size, scale: resize.scale)
  }

  private func routeFocusPresentationIfNeeded() {
    let desiredPresentation = TerminalHostFocusPresentation(
      paneContentID: paneContentID,
      isFocused: isFocused
    )
    guard focusPresentation != desiredPresentation else {
      return
    }

    if case .active(let previousPaneContentID) = focusPresentation,
      case .inactive(let nextPaneContentID) = desiredPresentation,
      previousPaneContentID != nextPaneContentID
    {
      registry.blur(previousPaneContentID)
    }

    switch desiredPresentation {
    case .active(let paneContentID):
      guard window != nil else {
        return
      }
      registry.presentActive(paneContentID)
      focusedPaneContentID = paneContentID
    case .inactive(let paneContentID):
      registry.presentInactive(paneContentID)
      focusedPaneContentID = nil
    }
    focusPresentation = desiredPresentation
  }

}

private struct TerminalHostResize: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
}

private enum TerminalHostFocusPresentation: Equatable {
  case active(PaneContentID)
  case inactive(PaneContentID)

  init(paneContentID: PaneContentID, isFocused: Bool) {
    self = isFocused ? .active(paneContentID) : .inactive(paneContentID)
  }

}

private struct TerminalHostView: NSViewRepresentable {
  let registry: TerminalRuntimeRegistry
  let repairCoordinator: TerminalHostRepairCoordinator
  let paneContentID: PaneContentID
  let isFocused: Bool

  func makeNSView(context: Context) -> TerminalHostContainerView {
    return TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: paneContentID,
      isFocused: isFocused
    )
  }

  func updateNSView(_ nsView: TerminalHostContainerView, context: Context) {
    nsView.update(paneContentID: paneContentID, isFocused: isFocused)
  }
}
