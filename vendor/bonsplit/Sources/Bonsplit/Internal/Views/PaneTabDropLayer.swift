import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PaneTabDropLayer: NSViewRepresentable {
  let delegate: UnifiedPaneDropDelegate

  func makeNSView(context: Context) -> PaneTabDropView {
    PaneTabDropView(delegate: delegate)
  }

  func updateNSView(_ view: PaneTabDropView, context: Context) {
    view.delegate = delegate
  }
}

final class PaneTabDropView: NSView {
  static let transferType = NSPasteboard.PasteboardType(UTType.tabTransfer.identifier)
  var delegate: UnifiedPaneDropDelegate

  init(delegate: UnifiedPaneDropDelegate) {
    self.delegate = delegate
    super.init(frame: .zero)
    registerForDraggedTypes([Self.transferType])
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }

  // Normal mouse events belong to the content beneath this drag destination.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard delegate.validateDrop(pasteboard: sender.draggingPasteboard) else { return [] }
    delegate.dropEntered(at: convert(sender.draggingLocation, from: nil))
    return .move
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard delegate.controller.isInteractive,
      sender.draggingPasteboard.types?.contains(Self.transferType) == true
    else {
      return []
    }
    if delegate.dropLifecycle == .hovering {
      delegate.dropUpdated(at: convert(sender.draggingLocation, from: nil))
    }
    return .move
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    delegate.dropExited()
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    delegate.performDrop(
      at: convert(sender.draggingLocation, from: nil), pasteboard: sender.draggingPasteboard
    )
  }
}
