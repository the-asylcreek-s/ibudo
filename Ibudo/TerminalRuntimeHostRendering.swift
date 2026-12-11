import AppKit
import Bonsplit
import IbudoAppShell
import IbudoCore
import IbudoTerminalRuntime
import OSLog
import SwiftUI

@MainActor
func terminalHostView(
  registry: TerminalRuntimeRegistry,
  repairCoordinator: TerminalHostRepairCoordinator,
  paneContentID: PaneContentID,
  isFocused: Bool,
  isVisible: Bool = true,
  sshContext: SSHTerminalPaneContext? = nil,
  allowsSSHReplacement: Bool = true,
  reconnectSSHPane: @escaping @MainActor (PaneContentID) async -> Bool = { _ in false }
) -> some View {
  VStack(spacing: 0) {
    if let sshContext, case .profile = sshContext.launchIdentity,
      sshContext.serverResource == nil
        || (sshContext.processState == .launchFailed
          && sshContext.startupProgress?.isManaged != true
          && registry.sshProcessSnapshot(for: paneContentID) == nil)
    {
      // Owner lookup can fail before a viewer exists, leaving no adapter host to show recovery.
      LocalServerPaneStatusView(
        message: allowsSSHReplacement
          ? "This SSH connection is unavailable. Reconnect to \(sshContext.resolvedDisplayLabel)."
          : "This SSH connection is unavailable on the workspace server.",
        actionTitle: allowsSSHReplacement ? "Reconnect" : nil,
        action: {
          Task { @MainActor in _ = await reconnectSSHPane(paneContentID) }
        })
    } else {
      TerminalHostView(
        registry: registry,
        repairCoordinator: repairCoordinator,
        paneContentID: paneContentID,
        isFocused: isFocused,
        isVisible: isVisible
      )
      .modifier(
        SSHPaneConnectionStatusModifier(
          paneContentID: paneContentID, progress: sshContext?.startupProgress,
          profileLabel: profileSSHLabel(sshContext),
          actions: SSHPaneConnectionActions(
            reconnect: { await reconnectSSHPane(paneContentID) },
            retryHelper: helperRetry(registry, paneContentID))))
    }
  }
}

/// Only profile panes with a live server resource report their connection.
/// Nil while a restart can't help, such as a server-owned pane whose helper is only degraded.
@MainActor
private func helperRetry(
  _ registry: TerminalRuntimeRegistry, _ paneContentID: PaneContentID
) -> (@MainActor () -> Bool)? {
  guard registry.canRetrySSHRemoteCapability(for: paneContentID) else { return nil }
  return { registry.retrySSHRemoteCapability(for: paneContentID) }
}

private func profileSSHLabel(_ context: SSHTerminalPaneContext?) -> String? {
  guard let context, case .profile = context.launchIdentity, context.serverResource != nil
  else { return nil }
  return context.resolvedDisplayLabel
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
      repairHost(for: request.paneContentID)
    }
  }

  func repairHost(for paneContentID: PaneContentID) {
    pruneContainers()
    container(for: paneContentID)?.repairHost()
  }

  /// A copy SwiftUI mounts mid-update can take the terminal and then leave the window still
  /// holding it. Give the terminal back to a container for the same pane that's still on screen.
  func scheduleHandBack(from leaving: TerminalHostContainerView) {
    let paneContentID = leaving.currentPaneContentID
    Task { @MainActor [weak self] in
      guard let self else { return }
      pruneContainers()
      containers.compactMap(\.value)
        .first { $0 !== leaving && $0.window != nil && $0.currentPaneContentID == paneContentID }?
        .repairHost()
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

private let terminalHostLogger = Logger(subsystem: "com.ibudo.app", category: "TerminalHost")

@MainActor
final class TerminalHostContainerView: NSView, SplitDividerResizeObserver {
  private let registry: TerminalRuntimeRegistry
  private let repairCoordinator: TerminalHostRepairCoordinator
  private var paneContentID: PaneContentID
  private var isFocused: Bool
  private var isVisible: Bool
  private var focusedPaneContentID: PaneContentID?
  private var focusPresentation: TerminalHostFocusPresentation?
  private var hostedView: NSView?
  private var lastResize: TerminalHostResize?

  var currentPaneContentID: PaneContentID {
    paneContentID
  }

  // DIAG(forwarded-pane-blank): temporary host ownership trace.
  private func logHost(_ event: String, _ detail: String = "") {
    terminalHostLogger.notice(
      "\(event, privacy: .public) \(Self.describe(self), privacy: .public) \(detail, privacy: .public)"
    )
  }

  static func describe(_ view: NSView?) -> String {
    guard let view else { return "nil" }
    let id = String(UInt(bitPattern: ObjectIdentifier(view).hashValue) & 0xFFFFFF, radix: 16)
    var text =
      "\(type(of: view))#\(id) win=\(view.window != nil) hiddenTree=\(view.isHiddenOrHasHiddenAncestor)"
    text += " frame=\(Int(view.frame.width))x\(Int(view.frame.height))"
    if let container = view as? TerminalHostContainerView {
      text += " pane=\(container.paneContentID.rawValue.prefix(8)) visible=\(container.isVisible)"
      text += " attached=\(container.hostedViewIsAttached)"
    }
    return text
  }

  init(
    registry: TerminalRuntimeRegistry,
    repairCoordinator: TerminalHostRepairCoordinator = TerminalHostRepairCoordinator(),
    paneContentID: PaneContentID,
    isFocused: Bool,
    isVisible: Bool = true
  ) {
    self.registry = registry
    self.repairCoordinator = repairCoordinator
    self.paneContentID = paneContentID
    self.isFocused = isFocused
    self.isVisible = isVisible
    super.init(frame: .zero)
    clipsToBounds = true
    repairCoordinator.register(self)
    logHost("init")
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

  func update(paneContentID: PaneContentID, isFocused: Bool, isVisible: Bool = true) {
    let paneChanged = paneContentID != self.paneContentID
    self.isFocused = isFocused
    self.isVisible = isVisible

    let needsHostInstall = paneChanged || !hostedViewIsAttached || hostedViewNeedsReplacement
    if needsHostInstall || paneChanged {
      logHost(
        "update",
        "next=\(paneContentID.rawValue.prefix(8)) paneChanged=\(paneChanged) install=\(needsHostInstall)"
      )
    }
    guard needsHostInstall else {
      applyHostedFrame()
      routeResizeIfNeeded()
      routeRenderingVisibility()
      routeFocusPresentationIfNeeded()
      return
    }

    if paneChanged && hostedViewIsAttached {
      registry.setRenderingVisible(false, for: self.paneContentID)
    }
    self.paneContentID = paneContentID
    installHost(for: paneContentID, takingOwnership: paneChanged && window != nil)
    routeFocusPresentationIfNeeded()
  }

  func repairHost() {
    logHost("repair")
    let replacesPlaceholder = hostedViewNeedsReplacement
    ensureHostedViewAttached()
    applyHostedFrame()
    routeResizeIfNeeded()
    routeRenderingVisibility()
    if let window, hostedView?.window === window {
      registry.hostDidAttach(paneContentID)
    }
    if replacesPlaceholder, isFocused, window?.isKeyWindow == true {
      routeFocusPresentationIfNeeded()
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

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    logHost("superview", "superview=\(superview.map { "\(type(of: $0))" } ?? "nil")")
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    logHost("window")
    if window != nil {
      ensureHostedViewAttached(takingOwnership: true)
    } else if hostedViewIsAttached {
      repairCoordinator.scheduleHandBack(from: self)
    }
    routeResizeIfNeeded()
    routeRenderingVisibility()
    guard window != nil, hostedViewIsAttached else {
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

  private func installHost(for paneContentID: PaneContentID, takingOwnership: Bool = false) {
    let nextHostedView = registry.hostView(for: paneContentID)
    if hostedView !== nextHostedView {
      focusedPaneContentID = nil
      focusPresentation = nil
      if hostedViewIsAttached {
        hostedView?.removeFromSuperview()
      }
      hostedView = nil
    }
    // SwiftUI can update the outgoing host or construct a detached copy after the
    // replacement has mounted. Only a host entering the window or changing panes
    // can take the cached terminal from a host that's already mounted.
    if !takingOwnership, let owner = nextHostedView.superview as? TerminalHostContainerView,
      owner !== self, owner.window != nil
    {
      logHost("install.refused", "owner=\(Self.describe(owner))")
      return
    }
    logHost(
      "install.taken",
      "taking=\(takingOwnership) host=\(type(of: nextHostedView)) from=\(Self.describe(nextHostedView.superview))"
    )
    let previousOwner = nextHostedView.superview as? TerminalHostContainerView
    if nextHostedView.superview !== self {
      nextHostedView.removeFromSuperview()
    }
    nextHostedView.frame = bounds
    nextHostedView.autoresizingMask = [.width, .height]
    addSubview(nextHostedView)
    hostedView = nextHostedView
    applyHostedFrame()
    lastResize = nil
    routeResizeIfNeeded()
    routeRenderingVisibility()
    if let previousOwner, previousOwner !== self {
      reclaimDroppedFocus()
    }
  }

  // A copy of this host that SwiftUI mounts mid-update borrows the terminal, and AppKit hands
  // the keyboard to the window when it leaves. Take it back unless something else claimed it.
  private func reclaimDroppedFocus() {
    guard isFocused, let window, window.firstResponder === window else { return }
    logHost("focus.reclaim")
    registry.focus(paneContentID)
  }

  private func routeRenderingVisibility() {
    // A cached terminal can already belong to a replacement host during layout.
    guard hostedViewIsAttached else { return }
    registry.setRenderingVisible(isVisible && window != nil, for: paneContentID)
  }

  private var hostedViewIsAttached: Bool {
    guard let hostedView else {
      return false
    }
    return hostedView.superview === self
  }

  private var hostedViewNeedsReplacement: Bool {
    registry.isLive(paneContentID) && hostedView !== registry.hostView(for: paneContentID)
  }

  private func ensureHostedViewAttached(takingOwnership: Bool = false) {
    guard !hostedViewIsAttached || hostedViewNeedsReplacement else {
      return
    }
    installHost(for: paneContentID, takingOwnership: takingOwnership)
  }

  private func applyHostedFrame() {
    guard let hostedView, hostedViewIsAttached else { return }
    if let terminalView = hostedView as? any TerminalPaneHostView {
      terminalView.updatePaneFrame(bounds, flipped: isFlipped)
    } else {
      hostedView.frame = bounds
    }
  }

  func splitDividerDidResize() {
    guard hostedViewIsAttached, isVisible else { return }
    (hostedView as? any TerminalPaneHostView)?.claimSizeForDividerResize(to: bounds.size)
  }

  override func mouseDown(with event: NSEvent) {
    guard let hostedView, hostedViewIsAttached,
      let terminalView = hostedView as? any TerminalPaneHostView
    else {
      super.mouseDown(with: event)
      return
    }
    terminalView.claimSizeForUserInput()
    window?.makeFirstResponder(hostedView)
  }

  override func rightMouseDown(with event: NSEvent) {
    claimSizeFromHostedTerminal()
    super.rightMouseDown(with: event)
  }

  override func otherMouseDown(with event: NSEvent) {
    claimSizeFromHostedTerminal()
    super.otherMouseDown(with: event)
  }

  private func claimSizeFromHostedTerminal() {
    guard hostedViewIsAttached else { return }
    (hostedView as? any TerminalPaneHostView)?.claimSizeForUserInput()
  }

  private func routeResizeIfNeeded() {
    let size = bounds.size
    guard hostedViewIsAttached, size.width > 0, size.height > 0 else {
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
    guard hostedViewIsAttached else { return }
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
  let isVisible: Bool

  func makeNSView(context: Context) -> TerminalHostContainerView {
    return TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: paneContentID,
      isFocused: isFocused,
      isVisible: isVisible
    )
  }

  func updateNSView(_ nsView: TerminalHostContainerView, context: Context) {
    nsView.update(paneContentID: paneContentID, isFocused: isFocused, isVisible: isVisible)
  }
}
