import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

/// AppKit owns drag completion and scrolling; the store changes only on an accepted drop.
struct WorkspaceTabDragStrip: NSViewRepresentable {
  let model: WorkspaceTabStripModel
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  var onDragCancelled: (WorkspaceTabDragCancellation) -> Void = { _ in }
  /// Capsule highlight for the floating bar instead of the docked hairline.
  var floating = false
  /// Every tab in order when `model` shows only some of them; moves and drops resolve against it.
  var allTabIDs: [WorkspaceTabID]?

  func makeNSView(context: Context) -> WorkspaceTabDragScrollView {
    WorkspaceTabDragScrollView()
  }

  func updateNSView(_ view: WorkspaceTabDragScrollView, context: Context) {
    view.update(
      model: model, dispatch: dispatchAction, onDragCancelled: onDragCancelled, floating: floating,
      allTabIDs: allTabIDs)
  }

  static func dismantleNSView(_ view: WorkspaceTabDragScrollView, coordinator: ()) {
    view.cancelDrag(reason: .viewRemoved)
  }
}

@MainActor
final class WorkspaceTabDragScrollView: NSScrollView, NSDraggingSource, ThemeRefreshing {
  static let pasteboardType = NSPasteboard.PasteboardType("com.ibudo.workspace-tab-reorder")
  private var model = WorkspaceTabStripModel.placeholder
  private var dispatch: (ActionRequest) -> ActionDispatchResult = { _ in
    .unavailable(
      ActionUnavailable(
        reason: "Tab strip is not attached.", diagnosticCode: "tab_strip_unavailable"))
  }
  private var host: NSHostingView<WorkspaceTabDragContent>?
  /// What `host` currently shows. The hosted content calls `dispatch` through `forwardDispatch`, so
  /// a new closure alone never needs a new root view.
  private var appliedContent: (model: WorkspaceTabStripModel, floating: Bool, allTabIDs: [WorkspaceTabID]?)?
  private lazy var forwardDispatch: (ActionRequest) -> ActionDispatchResult = { [weak self] request in
    self?.dispatch(request)
      ?? .unavailable(
        ActionUnavailable(
          reason: "Tab strip is not attached.", diagnosticCode: "tab_strip_unavailable"))
  }
  private var draggedTabID: WorkspaceTabID?
  private var dragToken: String?
  private var insertionIndex: Int?
  private let indicator = CALayer()
  private var onDragCancelled: (WorkspaceTabDragCancellation) -> Void = { _ in }
  private var dragCancellation: ((WorkspaceTabDragCancellation) -> Void)?
  private var dragOriginPosition: Int?
  private var proposedDestination: (beforeID: WorkspaceTabID?, position: Int)?
  private var allTabIDs: [WorkspaceTabID]?

  override var mouseDownCanMoveWindow: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    drawsBackground = false
    hasHorizontalScroller = false
    hasVerticalScroller = false
    horizontalScrollElasticity = .none
    verticalScrollElasticity = .none
    contentView.drawsBackground = false
    wantsLayer = true
    indicator.backgroundColor = IbudoTheme.nsForeground.cgColor
    indicator.isHidden = true
    layer?.addSublayer(indicator)
    registerForDraggedTypes([Self.pasteboardType])
  }

  required init?(coder: NSCoder) { nil }

  func refreshTheme() {
    indicator.backgroundColor = IbudoTheme.nsForeground.cgColor
    // The strip's height and tab widths follow the interface font size.
    needsLayout = true
  }

  func update(
    model: WorkspaceTabStripModel,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    onDragCancelled: @escaping (WorkspaceTabDragCancellation) -> Void = { _ in },
    floating: Bool = false,
    allTabIDs: [WorkspaceTabID]? = nil
  ) {
    // A close, creation, selection or workspace switch invalidates the captured drag.
    if self.model.tabs.map(\.id) != model.tabs.map(\.id)
      || self.model.selectedTabID != model.selectedTabID
    {
      cancelDrag(reason: .modelChanged)
    }
    self.model = model
    self.dispatch = dispatch
    self.onDragCancelled = onDragCancelled
    self.allTabIDs = allTabIDs
    if let appliedContent, host != nil, appliedContent.model == model,
      appliedContent.floating == floating, appliedContent.allTabIDs == allTabIDs
    {
      return
    }
    appliedContent = (model, floating, allTabIDs)
    let root = WorkspaceTabDragContent(
      model: model, owner: self, dispatch: forwardDispatch, floating: floating,
      allTabIDs: allTabIDs)
    if let host {
      host.rootView = root
    } else {
      let host = NSHostingView(rootView: root)
      self.host = host
      documentView = host
    }
    resizeDocument()
  }

  override func layout() {
    super.layout()
    resizeDocument()
  }

  private var tabWidths: [CGFloat] {
    model.tabs.map { AppChromeStyle.workspaceTabButtonWidth(index: $0.index, title: $0.title) }
  }

  private func resizeDocument() {
    host?.frame = NSRect(
      x: 0, y: 0, width: max(tabWidths.reduce(0, +), contentSize.width),
      height: AppChromeStyle.tabStripHeight)
  }

  func beginDrag(tab: WorkspaceTabStripItem, from source: NSView, event: NSEvent) {
    guard model.tabs.count > 1, model.tabs.contains(where: { $0.id == tab.id }) else { return }
    captureDrag(tabID: tab.id)
    let token = UUID().uuidString
    dragToken = token
    let writer = NSPasteboardItem()
    writer.setString(token, forType: Self.pasteboardType)
    let item = NSDraggingItem(pasteboardWriter: writer)
    let frame = convert(source.bounds, from: source)
    let image = NSImage(size: frame.size, flipped: false) { rect in
      IbudoTheme.nsBackgroundSurface.setFill()
      NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
      (tab.title as NSString).draw(
        in: rect.insetBy(dx: 12, dy: 7),
        withAttributes: [
          .font: IbudoTheme.uiFont(size: AppChromeStyle.workspaceTabTitleFontSize, weight: .medium),
          .foregroundColor: IbudoTheme.nsForeground,
        ])
      return true
    }
    item.setDraggingFrame(frame, contents: image)
    let session = beginDraggingSession(with: [item], event: event, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = true
  }

  func draggingSession(
    _ session: NSDraggingSession,
    sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .withinApplication ? .move : []
  }

  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    cancelDrag()
  }

  func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

  // Capture the origin and reporter before a workspace switch can replace the hosted model.
  func captureDrag(tabID: WorkspaceTabID) {
    draggedTabID = tabID
    dragOriginPosition = model.tabs.firstIndex(where: { $0.id == tabID }).map { $0 + 1 }
    dragCancellation = onDragCancelled
    proposedDestination = nil
  }

  func cancelDrag(reason: WorkspaceTabDragCancellation.Reason = .notDropped) {
    let report = dragCancellation
    let cancellation = draggedTabID.flatMap { id in
      dragOriginPosition.map { position in
        WorkspaceTabDragCancellation(
          tabID: id, beforeTabID: proposedDestination?.beforeID,
          hadDestination: proposedDestination != nil, oldPosition: position,
          proposedPosition: proposedDestination?.position, reason: reason)
      }
    }
    clearDrag()
    if let cancellation { report?(cancellation) }
  }

  private func clearDrag() {
    draggedTabID = nil
    dragToken = nil
    dragOriginPosition = nil
    dragCancellation = nil
    proposedDestination = nil
    clearIndicator()
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    return updateDestination(sender)
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    updateDestination(sender)
  }

  override func wantsPeriodicDraggingUpdates() -> Bool { true }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    clearIndicator()
  }

  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    isLocalDrag(sender)
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard isLocalDrag(sender) else { return false }
    _ = updateDestination(sender, scroll: false)
    guard let insertionIndex else { return false }
    return commitDrop(before: destinationID(at: insertionIndex))
  }

  func commitDrop(before destinationID: WorkspaceTabID?) -> Bool {
    guard let draggedTabID else { return false }
    let requestModel = model
    clearDrag()
    if case .succeeded = requestModel.reorderTab(
      draggedTabID, before: destinationID, dispatch: dispatch)
    {
      return true
    }
    return false
  }

  private func isLocalDrag(_ sender: NSDraggingInfo) -> Bool {
    guard let source = sender.draggingSource as? WorkspaceTabDragScrollView, source === self,
      let dragToken, draggedTabID != nil, window != nil, !isHiddenOrHasHiddenAncestor
    else { return false }
    return sender.draggingPasteboard.string(forType: Self.pasteboardType) == dragToken
  }

  private func updateDestination(_ sender: NSDraggingInfo, scroll: Bool = true) -> NSDragOperation {
    guard isLocalDrag(sender) else {
      clearIndicator()
      return []
    }
    let point = convert(sender.draggingLocation, from: nil)
    guard bounds.contains(point) else {
      clearIndicator()
      return []
    }
    if scroll {
      let direction: CGFloat = point.x < 24 ? -1 : (point.x > bounds.width - 24 ? 1 : 0)
      let maximum = max(0, (host?.frame.width ?? 0) - contentSize.width)
      let offset = min(maximum, max(0, contentView.bounds.minX + direction * 12))
      contentView.scroll(to: NSPoint(x: offset, y: 0))
      reflectScrolledClipView(contentView)
    }
    let widths = tabWidths
    let location = point.x + contentView.bounds.minX
    let index = Self.insertionIndex(at: location, widths: widths)
    updateInsertionIndex(index)
    let boundary = widths.prefix(index).reduce(0, +) - contentView.bounds.minX
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    indicator.frame = CGRect(
      x: min(max(0, boundary - 1), bounds.width - 2), y: 4,
      width: 2, height: max(0, bounds.height - 8))
    indicator.isHidden = false
    CATransaction.commit()
    return .move
  }

  func updateInsertionIndex(_ index: Int) {
    insertionIndex = index
    if let draggedTabID, let source = model.tabs.firstIndex(where: { $0.id == draggedTabID }) {
      proposedDestination = (
        beforeID: destinationID(at: index),
        position: index - (source < index ? 1 : 0) + 1
      )
    }
  }

  /// A drop past the last shown tab lands right after it, ahead of any tabs hidden behind it.
  private func destinationID(at index: Int) -> WorkspaceTabID? {
    if model.tabs.indices.contains(index) { return model.tabs[index].id }
    guard let last = model.tabs.last?.id, let allTabIDs,
      let position = allTabIDs.firstIndex(of: last)
    else { return nil }
    return allTabIDs.indices.contains(position + 1) ? allTabIDs[position + 1] : nil
  }

  static func insertionIndex(at position: CGFloat, widths: [CGFloat]) -> Int {
    var leading: CGFloat = 0
    for (index, width) in widths.enumerated() {
      if position < leading + width / 2 { return index }
      leading += width
    }
    return widths.count
  }

  private func clearIndicator() {
    insertionIndex = nil
    indicator.isHidden = true
  }
}

private struct WorkspaceTabDragContent: View {
  let model: WorkspaceTabStripModel
  weak var owner: WorkspaceTabDragScrollView?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  var floating = false
  var allTabIDs: [WorkspaceTabID]?

  private var order: [WorkspaceTabID] { allTabIDs ?? model.tabs.map(\.id) }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(model.tabs) { tab in
        WorkspaceTabButton(
          tab: tab, selectTab: { _ = model.selectTab(tab.id, dispatch: dispatch) },
          dragOwner: owner, floating: floating
        )
        .transition(.opacity)
        .ibudoContextMenu {
          [
            .action(title: "Rename Tab...") {
              guard let title = AppShellTitleRenamePrompt.title(for: "Tab", currentTitle: tab.title)
              else { return }
              _ = dispatch(WorkspaceTabStripModel.renameTabRequest(tab.id, title: title))
            },
            .action(title: "Close Tab", isEnabled: order.count > 1) {
              _ = model.closeTab(tab.id, dispatch: dispatch)
            },
            .separator,
            .action(title: "Move Tab Left", isEnabled: order.first != tab.id) {
              move(tab.id, offset: -1)
            },
            .action(title: "Move Tab Right", isEnabled: order.last != tab.id) {
              move(tab.id, offset: 1)
            },
          ]
        }
        .accessibilityAction(named: Text("Move Tab Left")) { move(tab.id, offset: -1) }
        .accessibilityAction(named: Text("Move Tab Right")) { move(tab.id, offset: 1) }
      }
      Spacer(minLength: 0)
    }
    .frame(height: AppChromeStyle.tabStripHeight)
    // Opening, closing and reordering tabs slide the strip; new and closed tabs fade.
    .chromeAnimation(ChromeMotion.selectionSpring, value: model.tabs.map(\.id))
    .background(alignment: .leading) { selectionMarker }
  }

  /// One marker behind the strip, placed from the tab widths, so it always slides to the selected
  /// tab. A per-tab marker matched across tabs dropped the slide in this hosted strip.
  @ViewBuilder
  private var selectionMarker: some View {
    if let frame = selectedTabFrame {
      Group {
        if floating {
          Capsule().fill(AppChromeStyle.selectedText.opacity(0.14))
            .padding(.vertical, IbudoTheme.scaled(2))
        } else {
          Rectangle()
            .fill(AppChromeStyle.selectedText)
            .frame(height: AppChromeStyle.workspaceTabActiveHairlineHeight)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
      .frame(width: frame.width)
      .offset(x: frame.minX)
      .chromeAnimation(ChromeMotion.selectionSpring, value: frame)
    }
  }

  private var selectedTabFrame: CGRect? {
    var minX: CGFloat = 0
    for tab in model.tabs {
      let width = AppChromeStyle.workspaceTabButtonWidth(index: tab.index, title: tab.title)
      if tab.id == model.selectedTabID {
        return CGRect(x: minX, y: 0, width: width, height: AppChromeStyle.tabStripHeight)
      }
      minX += width
    }
    return nil
  }

  private func move(_ id: WorkspaceTabID, offset: Int) {
    let order = order
    guard let index = order.firstIndex(of: id), order.indices.contains(index + offset) else {
      return
    }
    let beforeIndex = offset < 0 ? index - 1 : index + 2
    let beforeID = order.indices.contains(beforeIndex) ? order[beforeIndex] : nil
    _ = model.reorderTab(id, before: beforeID, dispatch: dispatch)
  }
}

struct WorkspaceTabDragHandle: NSViewRepresentable {
  let tab: WorkspaceTabStripItem
  weak var owner: WorkspaceTabDragScrollView?
  let select: () -> Void

  func makeNSView(context: Context) -> HandleView { HandleView() }

  func updateNSView(_ view: HandleView, context: Context) {
    view.tab = tab
    view.owner = owner
    view.select = select
  }

  final class HandleView: NSView {
    var tab: WorkspaceTabStripItem?
    weak var owner: WorkspaceTabDragScrollView?
    var select: (() -> Void)?
    private var downEvent: NSEvent?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      if NSApp.currentEvent?.type == .rightMouseDown { return nil }
      return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
      downEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
      guard let downEvent, let tab,
        hypot(
          event.locationInWindow.x - downEvent.locationInWindow.x,
          event.locationInWindow.y - downEvent.locationInWindow.y)
          >= 5
      else { return }
      self.downEvent = nil
      owner?.beginDrag(tab: tab, from: self, event: downEvent)
    }

    override func mouseUp(with event: NSEvent) {
      guard downEvent != nil else { return }
      downEvent = nil
      if bounds.contains(convert(event.locationInWindow, from: nil)) { select?() }
    }
  }
}
