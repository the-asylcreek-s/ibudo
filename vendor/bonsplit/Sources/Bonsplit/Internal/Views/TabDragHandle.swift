import AppKit
import SwiftUI

/// Coordinate space a tab shares with its `TabDragHandle` overlay.
enum TabDragHandleSpace {
  static let name = "bonsplit.tabDragHandle"
}

/// Frames (in `TabDragHandleSpace`) of tab controls the drag handle must let clicks through to.
struct TabDragHandlePassthroughKey: PreferenceKey {
  static let defaultValue: [CGRect] = []

  static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
    value += nextValue()
  }
}

extension View {
  /// Marks this view as a control (close, zoom) that stays clickable under the tab's drag handle.
  func tabDragHandlePassthrough(_ isActive: Bool = true) -> some View {
    background(
      GeometryReader { geometry in
        Color.clear.preference(
          key: TabDragHandlePassthroughKey.self,
          value: isActive ? [geometry.frame(in: .named(TabDragHandleSpace.name))] : []
        )
      }
    )
  }
}

/// AppKit layer over a pane tab that owns click-to-select and tab dragging.
///
/// Pane tab bars can sit in the window's titlebar row, where a press-drag on a plain SwiftUI tab
/// moves the window. This view holds the window still while the pointer is over the tab and
/// starts the tab drag itself with an `NSDraggingSession` carrying the same `tabTransfer` payload
/// the drop targets read.
struct TabDragHandle: NSViewRepresentable {
  let tab: TabItem
  let transfer: TabTransferData
  let appearance: BonsplitConfiguration.Appearance
  let passthroughRects: [CGRect]
  let onSelect: () -> Void
  let onDragBegan: () -> Void
  let onDragEnded: () -> Void
  var onPressChanged: (Bool) -> Void = { _ in }

  func makeNSView(context: Context) -> HandleView {
    let view = HandleView()
    configure(view)
    return view
  }

  func updateNSView(_ view: HandleView, context: Context) {
    configure(view)
  }

  private func configure(_ view: HandleView) {
    view.tab = tab
    view.transfer = transfer
    view.tabAppearance = appearance
    view.passthroughRects = passthroughRects
    view.onSelect = onSelect
    view.onDragBegan = onDragBegan
    view.onDragEnded = onDragEnded
    view.onPressChanged = onPressChanged
  }

  /// The pasteboard item a tab drag carries; drop targets decode `TabTransferData` from it.
  static func pasteboardItem(for transfer: TabTransferData) -> NSPasteboardItem? {
    guard let data = try? JSONEncoder().encode(transfer) else { return nil }
    let item = NSPasteboardItem()
    item.setData(data, forType: PaneTabDropView.transferType)
    return item
  }

  @MainActor
  static func dragImage(
    for tab: TabItem, appearance: BonsplitConfiguration.Appearance, scale: CGFloat
  ) -> NSImage {
    let renderer = ImageRenderer(content: TabDragPreview(tab: tab, appearance: appearance))
    renderer.scale = scale
    return renderer.nsImage ?? NSImage(size: NSSize(width: 1, height: 1))
  }

  final class HandleView: NSView, NSDraggingSource {
    static let dragThreshold: CGFloat = 5

    var tab: TabItem?
    var transfer: TabTransferData?
    var tabAppearance: BonsplitConfiguration.Appearance = .default
    var passthroughRects: [CGRect] = []
    var onSelect: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onPressChanged: ((Bool) -> Void)?
    private var downEvent: NSEvent?
    private var sessionRetain: HandleView?
    private var trackingArea: NSTrackingArea?
    private weak var pinnedWindow: NSWindow?

    /// Handles currently holding each window still, and whether it was movable before the first.
    private static var windowPins: [ObjectIdentifier: (count: Int, wasMovable: Bool)] = [:]

    // Top-left origin so `passthroughRects` (SwiftUI coordinates) apply unchanged.
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
      if NSApp.currentEvent?.type == .rightMouseDown { return nil }
      let local = convert(point, from: superview)
      if passthroughRects.contains(where: { $0.contains(local) }) { return nil }
      return super.hitTest(point)
    }

    // MARK: Window movability

    // In the titlebar row the window server moves the window on press before AppKit routes the
    // event. It only spares areas AppKit reports as opaque, and SwiftUI's hosting views don't
    // report AppKit views nested in them, so `mouseDownCanMoveWindow` can't stop it from here.
    // Holding the window still while the pointer is over a tab does.

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingArea { removeTrackingArea(trackingArea) }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
      pinWindow()
    }

    override func mouseExited(with event: NSEvent) {
      if downEvent == nil && sessionRetain == nil { unpinWindow() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow !== window { unpinWindow() }
      super.viewWillMove(toWindow: newWindow)
    }

    private var isPointerInside: Bool {
      guard let window else { return false }
      return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func pinWindow() {
      guard pinnedWindow == nil, let window else { return }
      let key = ObjectIdentifier(window)
      let pin = Self.windowPins[key] ?? (count: 0, wasMovable: window.isMovable)
      Self.windowPins[key] = (count: pin.count + 1, wasMovable: pin.wasMovable)
      window.isMovable = false
      pinnedWindow = window
    }

    private func unpinWindow() {
      guard let window = pinnedWindow else { return }
      pinnedWindow = nil
      let key = ObjectIdentifier(window)
      guard let pin = Self.windowPins[key] else { return }
      if pin.count > 1 {
        Self.windowPins[key] = (count: pin.count - 1, wasMovable: pin.wasMovable)
      } else {
        Self.windowPins[key] = nil
        window.isMovable = pin.wasMovable
      }
    }

    // MARK: Click and drag

    override func mouseDown(with event: NSEvent) {
      downEvent = event
      onPressChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let downEvent,
        hypot(
          event.locationInWindow.x - downEvent.locationInWindow.x,
          event.locationInWindow.y - downEvent.locationInWindow.y) >= Self.dragThreshold
      else { return }
      self.downEvent = nil
      onPressChanged?(false)
      beginDrag(with: downEvent)
    }

    override func mouseUp(with event: NSEvent) {
      onPressChanged?(false)
      guard downEvent != nil else { return }
      downEvent = nil
      if bounds.contains(convert(event.locationInWindow, from: nil)) {
        onSelect?()
      } else {
        unpinWindow()
      }
    }

    private func beginDrag(with event: NSEvent) {
      guard let tab, let transfer, let pasteboardItem = TabDragHandle.pasteboardItem(for: transfer)
      else { return }
      let image = TabDragHandle.dragImage(
        for: tab, appearance: tabAppearance, scale: window?.backingScaleFactor ?? 2)
      let origin = convert(event.locationInWindow, from: nil)
      let frame = NSRect(
        x: origin.x - image.size.width / 2, y: origin.y - image.size.height / 2,
        width: image.size.width, height: image.size.height)
      let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
      item.setDraggingFrame(frame, contents: image)
      onDragBegan?()
      // A cross-pane move can remove this tab's view mid-drag; stay alive to report the end.
      sessionRetain = self
      beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      context == .withinApplication ? .move : []
    }

    func draggingSession(
      _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
      onDragEnded?()
      sessionRetain = nil
      if !isPointerInside { unpinWindow() }
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
  }
}
