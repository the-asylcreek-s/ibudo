import AppKit
import SwiftUI

struct GitPanelButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
      .modifier(GitPanelActionCursor())
  }
}

struct GitPanelActionCursor: ViewModifier {
  @Environment(\.isEnabled) private var isEnabled

  func body(content: Content) -> some View {
    let cursor = isEnabled ? NSCursor.pointingHand : NSCursor.operationNotAllowed
    content.pointerStyle(.image(
      Image(nsImage: cursor.image),
      hotSpot: UnitPoint(
        x: cursor.hotSpot.x / max(cursor.image.size.width, 1),
        y: cursor.hotSpot.y / max(cursor.image.size.height, 1))))
  }
}

class GitPanelActionButton: NSButton {
  override var isEnabled: Bool {
    didSet {
      if oldValue != isEnabled { window?.invalidateCursorRects(for: self) }
    }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: isEnabled ? .pointingHand : .operationNotAllowed)
  }
}
