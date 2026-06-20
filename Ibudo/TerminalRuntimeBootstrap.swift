import AppKit
import IbudoAppShell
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
  private let defaultTerminalCWD: String
  private let cwdResolver: TerminalLaunchCWDResolver
  private let configuration: ConfigurationBootstrapResult?
  private let configResolver: TerminalRuntimeConfigResolver?
  private let hostRepairCoordinator = TerminalHostRepairCoordinator()

  init(
    registry: TerminalRuntimeRegistry,
    defaultTerminalCWD: String,
    cwdResolver: TerminalLaunchCWDResolver? = nil,
    configuration: ConfigurationBootstrapResult? = nil,
    configResolver: TerminalRuntimeConfigResolver? = nil
  ) {
    self.registry = registry
    self.defaultTerminalCWD = defaultTerminalCWD
    self.configuration = configuration
    self.configResolver = configResolver
    self.cwdResolver =
      cwdResolver
      ?? TerminalLaunchCWDResolver(
        defaultTerminalCWD: defaultTerminalCWD
      )
  }

  func prepareExistingTerminals(
    in store: WorkspaceTabStore,
    launchMode: ExistingTerminalLaunchMode = .freshRuntime
  ) {
    guard launchMode == .freshRuntime else {
      return
    }
    for tab in store.tabs {
      for paneContent in tab.paneContents where paneContent.kind == .terminal {
        prepare(paneContent, in: tab.id)
      }
    }
  }

  func prepare(_ paneContent: PaneContentRecord, in workspaceTabID: WorkspaceTabID) {
    guard paneContent.kind == .terminal else {
      return
    }

    let environment = Self.terminalEnvironment(for: paneContent, in: workspaceTabID)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: workspaceTabID,
        paneContentID: paneContent.id,
        paneIndex: paneContent.displayIndex,
        requestedCWD: terminalCWD(for: paneContent, in: workspaceTabID),
        environment: environment,
        profileID: paneContent.terminalContext?.terminalProfileID,
        effectiveConfiguration: configResolver?(paneContent, environment, configuration)
      )
    )
  }

  func paneContentRenderer(
    onObservedFocus: (@MainActor (PaneContentID) -> Void)? = nil
  ) -> PaneContentRenderer {
    if let onObservedFocus {
      registry.bindObservedFocusHandler(onObservedFocus)
    }
    return PaneContentRenderer(
      render: { [registry, hostRepairCoordinator] request in
        AnyView(
          TerminalHostView(
            registry: registry,
            repairCoordinator: hostRepairCoordinator,
            paneContentID: request.paneContentID,
            isFocused: request.isFocused
          ))
      },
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
    activityEventStore: ActivityEventStore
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
    recordActivityEventIfNeeded(
      for: event,
      spanContext: span.context,
      activityEventStore: activityEventStore
    )
    span.finish(status: runtimeTraceStatus(for: event))
  }

  private static func runtimeTraceStatus(for event: TerminalRuntimeTraceEvent) -> RuntimeTraceStatus
  {
    event.name == "terminal.lifecycle.surface_failed" ? .failed : .succeeded
  }

  private static func recordActivityEventIfNeeded(
    for event: TerminalRuntimeTraceEvent,
    spanContext: RuntimeTraceContext,
    activityEventStore: ActivityEventStore
  ) {
    guard event.name == "terminal.lifecycle.surface_failed" else {
      return
    }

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

  static func terminalEnvironment(
    for paneContent: PaneContentRecord,
    in workspaceTabID: WorkspaceTabID
  ) -> [String: String] {
    var environment = paneContent.terminalContext?.environmentOverrides ?? [:]
    environment["IBUDO_WORKSPACE_TAB_ID"] = workspaceTabID.rawValue
    environment["IBUDO_PANE_ID"] = paneContent.id.rawValue
    environment["IBUDO_PANE_INDEX"] = "\(paneContent.displayIndex)"
    return environment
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
    for request in requests where request.kind == .terminal {
      container(for: request.paneContentID)?.repairHost(isFocused: request.isFocused)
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
    routeFocusIfNeeded()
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
    let previouslyFocusedPaneContentID = focusedPaneContentID
    if paneChanged || !isFocused {
      routeBlurIfNeeded(previouslyFocusedPaneContentID)
      focusedPaneContentID = nil
    }
    self.isFocused = isFocused

    let needsHostInstall = paneChanged || !hostedViewIsAttached
    guard needsHostInstall else {
      applyHostedFrame()
      routeResizeIfNeeded()
      routeFocusIfNeeded()
      return
    }

    self.paneContentID = paneContentID
    installHost(for: paneContentID)
    routeFocusIfNeeded()
  }

  func repairHost(isFocused: Bool) {
    let previouslyFocusedPaneContentID = focusedPaneContentID
    if !isFocused {
      routeBlurIfNeeded(previouslyFocusedPaneContentID)
      focusedPaneContentID = nil
    }
    self.isFocused = isFocused
    ensureHostedViewAttached()
    applyHostedFrame()
    routeResizeIfNeeded()
    routeFocusIfNeeded()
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
      routeBlurIfNeeded(focusedPaneContentID)
      focusedPaneContentID = nil
      return
    }

    focusedPaneContentID = nil
    routeFocusIfNeeded()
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

  private func routeFocusIfNeeded() {
    guard isFocused else {
      return
    }
    guard focusedPaneContentID != paneContentID else {
      return
    }

    registry.focus(paneContentID)
    focusedPaneContentID = paneContentID
  }

  private func routeBlurIfNeeded(_ paneContentID: PaneContentID?) {
    guard let paneContentID else {
      return
    }

    registry.blur(paneContentID)
  }
}

private struct TerminalHostResize: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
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
