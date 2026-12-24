import AppKit
import SwiftUI

/// Drop zone positions for creating splits
public enum DropZone: Equatable {
  case center
  case left
  case right
  case top
  case bottom

  var orientation: SplitOrientation? {
    switch self {
    case .left, .right: return .horizontal
    case .top, .bottom: return .vertical
    case .center: return nil
    }
  }

  var insertsFirst: Bool {
    switch self {
    case .left, .top: return true
    default: return false
    }
  }
}

// MARK: - Environment key for portal-hosted views

/// Environment key so portal-hosted content (e.g. terminal surfaces rendered
/// above SwiftUI via an AppKit portal) can read the active drop zone and show
/// their own overlay, since the SwiftUI placeholder is hidden behind the portal.
private struct ActiveDropZoneKey: EnvironmentKey {
  static let defaultValue: DropZone? = nil
}

extension EnvironmentValues {
  public var paneDropZone: DropZone? {
    get { self[ActiveDropZoneKey.self] }
    set { self[ActiveDropZoneKey.self] = newValue }
  }
}

/// Drop lifecycle state to prevent dropUpdated from re-setting state after performDrop
enum PaneDropLifecycle {
  case idle
  case hovering
}

private struct PaneDropPlaceholderOverlay: View {
  let zone: DropZone?
  let size: CGSize
  let appearance: BonsplitConfiguration.Appearance

  private var placeholderColor: Color { TabBarColors.dropIndicator(for: appearance).opacity(0.25) }
  private var borderColor: Color { TabBarColors.dropIndicator(for: appearance) }
  private let padding: CGFloat = 4

  var body: some View {
    let frame = overlayFrame(for: zone, in: size)

    RoundedRectangle(cornerRadius: 8)
      .fill(placeholderColor)
      .overlay(
        RoundedRectangle(cornerRadius: 8)
          .stroke(borderColor, lineWidth: 2)
      )
      .frame(width: frame.width, height: frame.height)
      .offset(x: frame.minX, y: frame.minY)
      .opacity(zone != nil ? 1 : 0)
      .animation(.spring(duration: 0.25, bounce: 0.15), value: zone)
  }

  private func overlayFrame(for zone: DropZone?, in size: CGSize) -> CGRect {
    switch zone {
    case .center, .none:
      return CGRect(
        x: padding,
        y: padding,
        width: size.width - padding * 2,
        height: size.height - padding * 2
      )
    case .left:
      return CGRect(
        x: padding,
        y: padding,
        width: size.width / 2 - padding,
        height: size.height - padding * 2
      )
    case .right:
      return CGRect(
        x: size.width / 2,
        y: padding,
        width: size.width / 2 - padding,
        height: size.height - padding * 2
      )
    case .top:
      return CGRect(
        x: padding,
        y: padding,
        width: size.width - padding * 2,
        height: size.height / 2 - padding
      )
    case .bottom:
      return CGRect(
        x: padding,
        y: size.height / 2,
        width: size.width - padding * 2,
        height: size.height / 2 - padding
      )
    }
  }
}

struct PaneDropInteractionContainer<Content: View, DropLayer: View>: View {
  let activeDropZone: DropZone?
  let appearance: BonsplitConfiguration.Appearance
  let content: Content
  let dropLayer: (CGSize) -> DropLayer

  init(
    activeDropZone: DropZone?,
    appearance: BonsplitConfiguration.Appearance = .default,
    @ViewBuilder content: () -> Content,
    @ViewBuilder dropLayer: @escaping (CGSize) -> DropLayer
  ) {
    self.activeDropZone = activeDropZone
    self.appearance = appearance
    self.content = content()
    self.dropLayer = dropLayer
  }

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size

      content
        .frame(width: size.width, height: size.height)
        .overlay {
          dropLayer(size)
        }
        .overlay(alignment: .topLeading) {
          PaneDropPlaceholderOverlay(zone: activeDropZone, size: size, appearance: appearance)
            .allowsHitTesting(false)
        }
    }
    .clipped()
  }
}

/// Container for a single pane with its tab bar and content area
struct PaneContainerView<Content: View, EmptyContent: View>: View {
  @Bindable var pane: PaneState
  let bonsplitController: BonsplitController
  private var controller: SplitViewController { bonsplitController.internalController }
  let contentBuilder: (TabItem, PaneID) -> Content
  let emptyPaneBuilder: (PaneID) -> EmptyContent
  var showSplitButtons: Bool = true
  var contentViewLifecycle: ContentViewLifecycle = .recreateOnSwitch

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var activeDropZone: DropZone?
  @State private var dropLifecycle: PaneDropLifecycle = .idle

  private var isFocused: Bool {
    controller.keyboardFocusedPaneId == pane.id
  }

  /// A tab drag lifts the dimming to keep drop targets clear.
  private var isDimmed: Bool {
    controller.isUnfocusedSplit(pane.id) && !isTabDragActive
  }

  private var isTabDragActive: Bool {
    controller.draggingTab != nil || controller.activeDragTab != nil
  }

  private var shouldClaimInteractionFocusAnchor: Bool {
    guard let kind = (pane.selectedTab ?? pane.tabs.first)?.kind else {
      return true
    }
    return kind != "terminal" && kind != "sshTerminal"
  }

  var body: some View {
    VStack(spacing: 0) {
      // Tab bar
      TabBarView(
        controller: bonsplitController,
        pane: pane,
        isFocused: isFocused,
        showSplitButtons: showSplitButtons
      )

      // Content area with drop zones
      contentAreaWithDropZones
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .opacity(isDimmed ? 1 - bonsplitController.configuration.appearance.unfocusedPaneDimming : 1)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isDimmed)
    // Clear drop state when drag ends elsewhere (cancelled, dropped in another pane, etc.)
    .onChange(of: controller.draggingTab) { _, newValue in
      #if DEBUG
        dlog(
          "pane.dragState pane=\(pane.id.id.uuidString.prefix(5)) "
            + "draggingTab=\(newValue != nil ? 1 : 0) "
            + "activeDragTab=\(controller.activeDragTab != nil ? 1 : 0) "
            + "dropHit=\(isTabDragActive ? 1 : 0)"
        )
      #endif
      if newValue == nil {
        activeDropZone = nil
        dropLifecycle = .idle
      }
    }
    .onChange(of: activeDropZone) { oldValue, newValue in
      #if DEBUG
        let oldZone = oldValue.map { String(describing: $0) } ?? "none"
        let newZone = newValue.map { String(describing: $0) } ?? "none"
        let selected = pane.selectedTab ?? pane.tabs.first
        let icon = selected?.icon ?? "nil"
        dlog(
          "pane.overlayZone pane=\(pane.id.id.uuidString.prefix(5)) "
            + "old=\(oldZone) new=\(newZone) selectedIcon=\(icon)"
        )
      #endif
    }
  }

  // MARK: - Content Area with Drop Zones

  @ViewBuilder
  private var contentAreaWithDropZones: some View {
    PaneDropInteractionContainer(
      activeDropZone: activeDropZone,
      appearance: bonsplitController.configuration.appearance
    ) {
      contentArea
    } dropLayer: { size in
      dropZonesLayer(size: size)
    }
    .overlay {
      if shouldClaimInteractionFocusAnchor {
        PaneInteractionFocusBridge(
          paneID: pane.id,
          controller: bonsplitController,
          focusReverification: bonsplitController.paneInteractionFocusReverification,
          isFocused: isFocused,
          shouldClaimFirstResponder: true,
          requestFocus: requestFocusFromInteraction
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
      }
    }
  }

  private func requestFocusFromInteraction() -> Bool {
    guard !isFocused else { return false }
    if let onPaneFocusRequest = bonsplitController.onPaneFocusRequest {
      if onPaneFocusRequest(pane.id) {
        controller.focusPane(pane.id)
      }
      return true
    }
    controller.focusPane(pane.id)
    return true
  }

  // MARK: - Content Area

  @ViewBuilder
  private var contentArea: some View {
    Group {
      if pane.tabs.isEmpty {
        emptyPaneView
      } else {
        switch contentViewLifecycle {
        case .recreateOnSwitch:
          // Original behavior: only render selected tab
          //
          // `selectedTabId` can be transiently nil (or point at a tab that is being moved/closed)
          // during rapid split/tab mutations. Rendering nothing for a single SwiftUI update causes
          // a visible blank flash. If we have tabs, always render a stable fallback.
          if let selectedTab = pane.selectedTab ?? pane.tabs.first {
            contentBuilder(selectedTab, pane.id)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              // When the content is an NSViewRepresentable (e.g. WKWebView), it can
              // sit above SwiftUI overlays and swallow drop events. During tab drags,
              // disable hit testing for the content so our dropZonesLayer reliably
              // receives the drag/drop interaction.
              .allowsHitTesting(!isTabDragActive)
              // Tab selection is often driven by `withAnimation` in the tab bar;
              // don't crossfade the content when switching tabs.
              .transition(.identity)
              .transaction { tx in
                tx.animation = nil
              }
          }

        case .keepAllAlive:
          // macOS-like behavior: keep all tab views in hierarchy
          let effectiveSelectedTabId = pane.selectedTabId ?? pane.tabs.first?.id
          ZStack {
            ForEach(pane.tabs) { tab in
              contentBuilder(tab, pane.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(tab.id == effectiveSelectedTabId ? 1 : 0)
                .allowsHitTesting(!isTabDragActive && tab.id == effectiveSelectedTabId)
            }
          }
          // Prevent SwiftUI from animating Metal-backed views during tab moves.
          // This avoids blank content when GhosttyKit terminals are snapshotted.
          .transaction { tx in
            tx.disablesAnimations = true
          }
        }
      }
    }
    // Ensure a tab switch doesn't implicitly animate other animatable properties in this subtree.
    .animation(nil, value: pane.selectedTabId)
    // Expose the active drop zone to portal-hosted content so it can render
    // its own overlay above the AppKit surface.
    .environment(\.paneDropZone, activeDropZone)
  }

  // MARK: - Drop Zones Layer

  private func dropZonesLayer(size: CGSize) -> some View {
    // Keep the destination mounted while SwiftUI catches up to a tab drag.
    // Native registration lets AppKit skip it for drags destined for pane content.
    PaneTabDropLayer(delegate: UnifiedPaneDropDelegate(
      size: size,
      pane: pane,
      controller: controller,
      bonsplitController: bonsplitController,
      activeDropZone: $activeDropZone,
      dropLifecycle: $dropLifecycle
    ))
  }

  // MARK: - Empty Pane View

  @ViewBuilder
  private var emptyPaneView: some View {
    emptyPaneBuilder(pane.id)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct PaneInteractionFocusBridge: NSViewRepresentable {
  let paneID: PaneID
  let controller: BonsplitController
  let focusReverification: BonsplitController.PaneInteractionFocusReverification?
  let isFocused: Bool
  let shouldClaimFirstResponder: Bool
  let requestFocus: () -> Bool

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> PaneInteractionFocusView {
    let view = PaneInteractionFocusView(frame: .zero)
    context.coordinator.attach(to: view, controller: controller, paneID: paneID)
    context.coordinator.isFocused = isFocused
    context.coordinator.shouldClaimFirstResponder = shouldClaimFirstResponder
    view.focusClaimEnabled = shouldClaimFirstResponder
    context.coordinator.requestFocus = requestFocus
    context.coordinator.scheduleFocusReverification(focusReverification)
    return view
  }

  func updateNSView(_ nsView: PaneInteractionFocusView, context: Context) {
    context.coordinator.attach(to: nsView, controller: controller, paneID: paneID)
    context.coordinator.isFocused = isFocused
    context.coordinator.shouldClaimFirstResponder = shouldClaimFirstResponder
    nsView.focusClaimEnabled = shouldClaimFirstResponder
    context.coordinator.requestFocus = requestFocus
    context.coordinator.scheduleFocusReverification(focusReverification)
    if isFocused {
      context.coordinator.focusRequestPending = false
      context.coordinator.scheduleFocusAnchorClaim()
    }
  }

  static func dismantleNSView(_ nsView: PaneInteractionFocusView, coordinator: Coordinator) {
    coordinator.detach()
  }

  @MainActor
  final class Coordinator {
    let anchorID = UUID()
    weak var view: PaneInteractionFocusView?
    weak var controller: BonsplitController?
    var paneID: PaneID?
    var monitor: Any?
    var isFocused = false
    var shouldClaimFirstResponder = true
    var focusRequestPending = false
    var focusRequestResetScheduled = false
    var focusAnchorClaimPending = false
    var mouseFocusRequest: BonsplitController.PaneInteractionFocusReverification?
    var focusAnchorClaimScheduled = false
    var requestFocus: (() -> Bool)?
    var lastFocusReverificationRevision: UInt64?
    weak var clickedView: NSView?

    func attach(
      to view: PaneInteractionFocusView,
      controller: BonsplitController,
      paneID: PaneID
    ) {
      self.view = view
      bind(to: controller, paneID: paneID)
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(
        matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
      ) { [weak self] event in
        self?.handle(event)
        return event
      }
    }

    func detach() {
      if let controller, let paneID {
        controller.unbindPaneInteractionFocusAnchor(id: anchorID, from: paneID)
      }
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
      view?.attachmentDidChange = nil
      view = nil
      controller = nil
      paneID = nil
      requestFocus = nil
      focusRequestPending = false
      focusRequestResetScheduled = false
      focusAnchorClaimPending = false
      mouseFocusRequest = nil
      focusAnchorClaimScheduled = false
      lastFocusReverificationRevision = nil
      clickedView = nil
    }

    func scheduleFocusReverification(
      _ request: BonsplitController.PaneInteractionFocusReverification?
    ) {
      guard let request, request.paneID == paneID,
        request.revision != lastFocusReverificationRevision
      else {
        return
      }
      lastFocusReverificationRevision = request.revision
      view?.scheduleFocusRealization { [weak controller] in
        guard let controller,
          controller.paneInteractionFocusReverification == request
        else { return }
        _ = controller.realizePaneInteractionFocus(
          request.paneID,
          intendedWindowID: request.intendedWindowID
        )
      }
    }

    private func bind(to controller: BonsplitController, paneID: PaneID) {
      guard self.controller !== controller || self.paneID != paneID else {
        return
      }
      if let previousController = self.controller, let previousPaneID = self.paneID {
        previousController.unbindPaneInteractionFocusAnchor(
          id: anchorID,
          from: previousPaneID
        )
      }
      self.controller = controller
      self.paneID = paneID
      view?.attachmentDidChange = { [weak controller] in
        controller?.paneInteractionFocusAnchorDidAttach(to: paneID)
      }
      controller.bindPaneInteractionFocusAnchor(
        BonsplitController.PaneInteractionFocusAnchor(
          id: anchorID,
          realize: { [weak view] intendedWindowID in
            view?.realizeFocus(intendedWindowID: intendedWindowID)
          },
          realizedWindowID: { [weak self] intendedWindowID in
            self?.realizedWindowID(intendedWindowID: intendedWindowID)
          }
        ),
        to: paneID
      )
    }

    private func handle(_ event: NSEvent) {
      guard !isFocused, !focusRequestPending else { return }
      guard let view, let window = view.window else { return }
      guard event.window === window else { return }
      guard view.isPaneInteractionEligible else { return }
      let location = view.convert(event.locationInWindow, from: nil)
      guard view.bounds.contains(location) else { return }
      clickedView = window.contentView?.hitTest(
        window.contentView?.convert(event.locationInWindow, from: nil) ?? .zero)
      if shouldClaimFirstResponder {
        guard view.claimFirstResponder() else { return }
      }
      guard requestFocus?() == true else { return }
      focusRequestPending = true
      if shouldClaimFirstResponder {
        mouseFocusRequest = controller?.paneInteractionFocusReverification
        focusAnchorClaimPending = true
        scheduleFocusAnchorClaim()
      }
      scheduleFocusRequestReset()
    }

    func claimPendingFocusAnchor() {
      guard focusAnchorClaimPending, shouldClaimFirstResponder, let view else {
        return
      }
      if let controller {
        guard let mouseFocusRequest,
          controller.paneInteractionFocusReverification == mouseFocusRequest,
          controller.focusedPaneId == mouseFocusRequest.paneID
        else {
          focusAnchorClaimPending = false
          return
        }
      }
      if let window = view.window, view.isPaneInteractionEligible,
        let responder = window.firstResponder, clickedViewOwns(responder)
      {
        focusAnchorClaimPending = false
        if let controller, let paneID, controller.focusedPaneId == paneID {
          _ = controller.realizePaneInteractionFocus(
            paneID, intendedWindowID: String(window.windowNumber))
        }
        return
      }
      guard isFocused else { return }
      if view.claimFirstResponder() {
        focusAnchorClaimPending = false
        clickedView = nil
      }
    }

    private func realizedWindowID(intendedWindowID: String?) -> String? {
      guard let view, view.isPaneInteractionEligible, let window = view.window,
        view.matches(window, intendedWindowID: intendedWindowID)
      else { return nil }
      if let responder = window.firstResponder, clickedViewOwns(responder) {
        return String(window.windowNumber)
      }
      return view.realizedWindowID(intendedWindowID: intendedWindowID)
    }

    private func clickedViewOwns(_ responder: NSResponder) -> Bool {
      var candidate = clickedView
      while let view = candidate {
        if responder === view { return true }
        if let control = view as? NSControl, control.currentEditor() === responder { return true }
        candidate = view.superview
      }
      return false
    }

    func scheduleFocusAnchorClaim() {
      guard focusAnchorClaimPending else { return }
      guard !focusAnchorClaimScheduled else { return }
      focusAnchorClaimScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        focusAnchorClaimScheduled = false
        claimPendingFocusAnchor()
      }
    }

    private func scheduleFocusRequestReset() {
      guard !focusRequestResetScheduled else { return }
      focusRequestResetScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        focusRequestResetScheduled = false
        if !isFocused {
          focusRequestPending = false
        }
      }
    }
  }
}

final class PaneInteractionFocusView: NSView {
  var focusClaimEnabled = false
  var attachmentDidChange: (() -> Void)?
  private var pendingFocusRealization: (() -> Void)?

  var isPaneInteractionEligible: Bool {
    !isHidden && !(superview?.isHiddenOrHasHiddenAncestor ?? false)
  }

  override var acceptsFirstResponder: Bool {
    focusClaimEnabled
  }

  override var canBecomeKeyView: Bool {
    focusClaimEnabled
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    attachmentDidChange?()
  }

  override func layout() {
    super.layout()
    let focusRealization = pendingFocusRealization
    pendingFocusRealization = nil
    focusRealization?()
  }

  func scheduleFocusRealization(_ realization: @escaping () -> Void) {
    pendingFocusRealization = realization
    needsLayout = true
  }

  func claimFirstResponder() -> Bool {
    guard isPaneInteractionEligible, let window else {
      return false
    }
    guard window.firstResponder !== self else {
      return true
    }
    return window.makeFirstResponder(self) && window.firstResponder === self
  }

  func realizeFocus(intendedWindowID: String?) -> String? {
    guard let window, matches(window, intendedWindowID: intendedWindowID) else {
      return nil
    }
    focusClaimEnabled = true
    guard claimFirstResponder(), window.firstResponder === self else {
      return nil
    }
    return String(window.windowNumber)
  }

  func realizedWindowID(intendedWindowID: String?) -> String? {
    guard isPaneInteractionEligible, let window, matches(window, intendedWindowID: intendedWindowID)
    else {
      return nil
    }
    return window.firstResponder === self ? String(window.windowNumber) : nil
  }

  func matches(_ window: NSWindow, intendedWindowID: String?) -> Bool {
    guard let intendedWindowID else {
      return true
    }
    if intendedWindowID == "main-window" {
      return NSApp.mainWindow === window
    }
    return intendedWindowID == String(window.windowNumber)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }
}

extension NSView {
  fileprivate var isHiddenOrHasHiddenAncestor: Bool {
    if isHidden { return true }
    return superview?.isHiddenOrHasHiddenAncestor ?? false
  }
}

// MARK: - Unified Pane Drop Delegate

@MainActor
struct UnifiedPaneDropDelegate {
  let size: CGSize
  let pane: PaneState
  let controller: SplitViewController
  let bonsplitController: BonsplitController
  @Binding var activeDropZone: DropZone?
  @Binding var dropLifecycle: PaneDropLifecycle

  // Calculate zone based on position within the view
  private func zoneForLocation(_ location: CGPoint) -> DropZone {
    let edgeRatio: CGFloat = 0.25
    let horizontalEdge = max(80, size.width * edgeRatio)
    let verticalEdge = max(80, size.height * edgeRatio)

    // Check edges first (left/right take priority at corners)
    if location.x < horizontalEdge {
      return .left
    } else if location.x > size.width - horizontalEdge {
      return .right
    } else if location.y < verticalEdge {
      return .top
    } else if location.y > size.height - verticalEdge {
      return .bottom
    } else {
      return .center
    }
  }

  private func effectiveZone(at location: CGPoint) -> DropZone {
    let defaultZone = zoneForLocation(location)
    guard let draggedTab = controller.activeDragTab ?? controller.draggingTab,
      let sourcePaneId = controller.activeDragSourcePaneId ?? controller.dragSourcePaneId
    else {
      return defaultZone
    }
    guard
      let adjacentPaneMoveZone = adjacentPaneMoveZone(
        for: draggedTab,
        sourcePaneId: sourcePaneId,
        defaultZone: defaultZone
      )
    else {
      return defaultZone
    }
    return adjacentPaneMoveZone
  }

  private func adjacentPaneMoveZone(
    for draggedTab: TabItem,
    sourcePaneId: PaneID,
    defaultZone: DropZone
  ) -> DropZone? {
    guard draggedTab.kind == "terminal",
      sourcePaneId != pane.id
    else {
      return nil
    }
    if defaultZone == .left,
      bonsplitController.adjacentPane(to: sourcePaneId, direction: .right) == pane.id
    {
      // Preserve the outer edge as a split affordance while treating the shared edge
      // between adjacent panes as "drop into this pane".
      return .center
    }
    if defaultZone == .right,
      bonsplitController.adjacentPane(to: sourcePaneId, direction: .left) == pane.id
    {
      return .center
    }
    return nil
  }

  func performDrop(at location: CGPoint, pasteboard: NSPasteboard) -> Bool {
    guard pasteboard.types?.contains(PaneTabDropView.transferType) == true else { return false }
    let zone = effectiveZone(at: location)
    #if DEBUG
      dlog(
        "pane.drop pane=\(pane.id.id.uuidString.prefix(5)) zone=\(zone) "
          + "source=\(controller.dragSourcePaneId?.id.uuidString.prefix(5) ?? "nil") "
          + "hasDrag=\(controller.draggingTab != nil ? 1 : 0) "
          + "hasActive=\(controller.activeDragTab != nil ? 1 : 0)"
      )
    #endif

    // Read from non-observable drag state — @Observable writes from createItemProvider
    // may not have propagated yet when performDrop runs.
    guard let draggedTab = controller.activeDragTab ?? controller.draggingTab,
      let sourcePaneId = controller.activeDragSourcePaneId ?? controller.dragSourcePaneId
    else {
      guard let transfer = decodeTransfer(from: pasteboard),
        transfer.isFromCurrentProcess
      else {
        return false
      }
      return performExternalDrop(transfer: transfer, zone: zone)
    }

    return performLocalDrop(draggedTab: draggedTab, sourcePaneId: sourcePaneId, zone: zone)
  }

  func performLocalDrop(draggedTab: TabItem, sourcePaneId: PaneID, zone: DropZone) -> Bool {
    guard controller.isInteractive else {
      return rejectInactiveDrop()
    }

    guard let destination = localDestination(for: zone) else {
      return false
    }
    let request = BonsplitController.LocalTabDropRequest(
      tabId: TabID(id: draggedTab.id),
      sourcePaneId: sourcePaneId,
      destination: destination
    )
    if bonsplitController.onLocalTabDrop?(request) == true {
      clearLocalDragState()
      return true
    }

    clearLocalDragState()

    if zone == .center {
      guard bonsplitController.configuration.allowCrossPaneTabMove else { return false }
      if sourcePaneId != pane.id {
        withTransaction(Transaction(animation: nil)) {
          _ = bonsplitController.moveTab(
            TabID(id: draggedTab.id),
            toPane: pane.id,
            atIndex: nil
          )
        }
      }
    } else if let orientation = zone.orientation {
      guard bonsplitController.configuration.allowSplits,
        bonsplitController.configuration.allowCrossPaneTabMove
      else {
        return false
      }
      #if DEBUG
        dlog(
          "pane.drop.splitRequest targetPane=\(pane.id.id.uuidString.prefix(5)) "
            + "sourcePane=\(sourcePaneId.id.uuidString.prefix(5)) zone=\(zone) "
            + "orientation=\(orientation) insertFirst=\(zone.insertsFirst ? 1 : 0) "
            + "draggedTab=\(draggedTab.id.uuidString.prefix(5))"
        )
      #endif
      let newPaneId = bonsplitController.splitPane(
        pane.id,
        orientation: orientation,
        movingTab: TabID(id: draggedTab.id),
        insertFirst: zone.insertsFirst
      )
      #if DEBUG
        dlog(
          "pane.drop.splitResult targetPane=\(pane.id.id.uuidString.prefix(5)) "
            + "newPane=\(newPaneId?.id.uuidString.prefix(5) ?? "nil")"
        )
      #endif
    }

    return true
  }

  func performExternalDrop(transfer: TabTransferData, zone: DropZone) -> Bool {
    guard controller.isInteractive else {
      return rejectInactiveDrop()
    }

    let destination: BonsplitController.ExternalTabDropRequest.Destination
    if zone == .center {
      destination = .insert(targetPane: pane.id, targetIndex: nil)
    } else if let orientation = zone.orientation {
      destination = .split(
        targetPane: pane.id,
        orientation: orientation,
        insertFirst: zone.insertsFirst
      )
    } else {
      return false
    }

    let request = BonsplitController.ExternalTabDropRequest(
      tabId: TabID(id: transfer.tab.id),
      sourcePaneId: PaneID(id: transfer.sourcePaneId),
      destination: destination
    )
    let handled = bonsplitController.onExternalTabDrop?(request) ?? false
    dropLifecycle = .idle
    activeDropZone = nil
    return handled
  }

  private func localDestination(for zone: DropZone) -> BonsplitController.LocalTabDropRequest
    .Destination?
  {
    switch zone {
    case .center:
      return .insert(targetPane: pane.id, targetIndex: nil)
    case .left:
      return .split(targetPane: pane.id, edge: .left)
    case .right:
      return .split(targetPane: pane.id, edge: .right)
    case .top:
      return .split(targetPane: pane.id, edge: .up)
    case .bottom:
      return .split(targetPane: pane.id, edge: .down)
    }
  }

  private func clearLocalDragState() {
    dropLifecycle = .idle
    activeDropZone = nil
    controller.draggingTab = nil
    controller.dragSourcePaneId = nil
    controller.activeDragTab = nil
    controller.activeDragSourcePaneId = nil
  }

  func rejectInactiveDrop() -> Bool {
    clearLocalDragState()
    return false
  }

  func dropEntered(at location: CGPoint) {
    dropLifecycle = .hovering
    let zone = effectiveZone(at: location)
    activeDropZone = zone
    #if DEBUG
      dlog(
        "pane.dropEntered pane=\(pane.id.id.uuidString.prefix(5)) zone=\(zone) "
          + "hasDrag=\(controller.draggingTab != nil ? 1 : 0) "
          + "hasActive=\(controller.activeDragTab != nil ? 1 : 0)"
      )
    #endif
  }

  func dropExited() {
    dropLifecycle = .idle
    activeDropZone = nil
    #if DEBUG
      dlog("pane.dropExited pane=\(pane.id.id.uuidString.prefix(5))")
    #endif
  }

  func dropUpdated(at location: CGPoint) {
    let zone = effectiveZone(at: location)
    activeDropZone = zone
    #if DEBUG
      dlog("pane.dropUpdated pane=\(pane.id.id.uuidString.prefix(5)) zone=\(zone)")
    #endif
  }

  func validateDrop(pasteboard: NSPasteboard) -> Bool {
    // Reject drops on inactive workspaces whose views are kept alive in a ZStack.
    guard controller.isInteractive else {
      #if DEBUG
        dlog("pane.validateDrop pane=\(pane.id.id.uuidString.prefix(5)) allowed=0 reason=inactive")
      #endif
      return rejectInactiveDrop()
    }
    // The custom UTType alone is sufficient — only Bonsplit tab drags produce it.
    // Do NOT gate on draggingTab != nil: @Observable changes from createItemProvider
    // may not have propagated to the drop delegate yet, causing false rejections.
    guard pasteboard.types?.contains(PaneTabDropView.transferType) == true else { return false }

    // Local drags use in-memory state and are always same-process.
    if controller.activeDragTab != nil || controller.draggingTab != nil {
      return true
    }

    // External drags (another Bonsplit controller) must include a payload from this process.
    guard let transfer = decodeTransfer(from: pasteboard),
      transfer.isFromCurrentProcess
    else {
      return false
    }
    #if DEBUG
      let hasDrag = controller.draggingTab != nil
      let hasActive = controller.activeDragTab != nil
      dlog(
        "pane.validateDrop pane=\(pane.id.id.uuidString.prefix(5)) "
          + "allowed=1 hasDrag=\(hasDrag ? 1 : 0) hasActive=\(hasActive ? 1 : 0)"
      )
    #endif
    return true
  }

  private func decodeTransfer(from string: String) -> TabTransferData? {
    guard let data = string.data(using: .utf8),
      let transfer = try? JSONDecoder().decode(TabTransferData.self, from: data)
    else {
      return nil
    }
    return transfer
  }

  private func decodeTransfer(from pasteboard: NSPasteboard) -> TabTransferData? {
    let type = PaneTabDropView.transferType
    if let data = pasteboard.data(forType: type),
      let transfer = try? JSONDecoder().decode(TabTransferData.self, from: data)
    {
      return transfer
    }
    if let raw = pasteboard.string(forType: type) {
      return decodeTransfer(from: raw)
    }
    return nil
  }
}
