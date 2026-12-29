import AppKit
import IbudoCore
import IbudoPaneRuntime
import Observation
import SwiftUI

/// A pane's place in its tab, which offers the pane back while it is in the popup.
public struct PanePopupSlot<Content: View>: View {
  private let isInPopup: () -> Bool
  private let putBack: () -> Void
  private let content: () -> Content

  public init(
    isInPopup: @escaping () -> Bool, putBack: @escaping () -> Void,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.isInPopup = isInPopup
    self.putBack = putBack
    self.content = content
  }

  public var body: some View {
    if isInPopup() {
      LocalServerPaneStatusView(
        message: "Open in a popup", actionTitle: "Put back", action: putBack)
    } else {
      content()
    }
  }
}

/// The popup window's header over the pane's terminal.
public struct PanePopupContent: View {
  private let pane: () -> PaneContentRecord?
  private let folder: (PaneContentRecord) -> String?
  private let terminal: (PaneContentRecord) -> AnyView
  private let minimise: () -> Void
  private let putBack: () -> Void
  private let putBackAndGo: () -> Void

  public init(
    pane: @escaping () -> PaneContentRecord?, folder: @escaping (PaneContentRecord) -> String?,
    terminal: @escaping (PaneContentRecord) -> AnyView, minimise: @escaping () -> Void,
    putBack: @escaping () -> Void, putBackAndGo: @escaping () -> Void
  ) {
    self.pane = pane
    self.folder = folder
    self.terminal = terminal
    self.minimise = minimise
    self.putBack = putBack
    self.putBackAndGo = putBackAndGo
  }

  public var body: some View {
    if let pane = pane() {
      VStack(spacing: 0) {
        header(pane)
        terminal(pane)
          .padding([.horizontal, .bottom], 7)
      }
      .background(IbudoTheme.background)
      .ignoresSafeArea()
    }
  }

  private func header(_ pane: PaneContentRecord) -> some View {
    PaneWindowHeader(pane: pane, folder: folder(pane)) {
      PaneWindowButton(title: "Minimise", systemImage: "minus", action: minimise)
      PaneWindowButton(
        title: "Put back and go to it", systemImage: "arrow.up.forward.square",
        action: putBackAndGo)
      PaneWindowButton(title: "Put back", systemImage: "xmark", action: putBack)
    }
    .contentShape(Rectangle())
    .gesture(WindowDragGesture())
    .allowsWindowActivationEvents(true)
  }
}

/// The header of a pane in its own window: its icon, title and folder, then the window's buttons.
struct PaneWindowHeader<Buttons: View>: View {
  let pane: PaneContentRecord
  let folder: String?
  @ViewBuilder let buttons: Buttons

  var body: some View {
    let title = pane.effectiveTitle
    HStack(spacing: 7) {
      Image(systemName: pane.kind.symbolName)
      Text(title)
        .lineLimit(1)
      if let host = BonsplitWorkspaceTabSurface.tabBadge(for: pane) {
        Text(host)
          .foregroundStyle(IbudoTheme.accent)
          .lineLimit(1)
      }
      Text(folder == title ? "" : folder ?? "")
        .foregroundStyle(IbudoTheme.secondaryText)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      buttons
    }
    .font(IbudoTheme.swiftUIFont(size: 11))
    .foregroundStyle(IbudoTheme.primaryText)
    .padding(.leading, 11)
    .padding(.trailing, 6)
    .frame(height: 27)
  }
}

struct PaneWindowButton: View {
  let title: String
  let systemImage: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .foregroundStyle(IbudoTheme.secondaryText)
        .frame(width: 21, height: 21)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(title)
  }
}

/// The popup pane's screen as last read for the minimised row.
@MainActor
@Observable
public final class PanePopupScreen {
  public var latest: TerminalScreen?

  public init() {}
}

/// The minimised popup: the pane's name and status on one row.
public struct PanePopupRowContent: View {
  private static let shape = RoundedRectangle(cornerRadius: 12)

  private let pane: () -> PaneContentRecord?
  private let folder: (PaneContentRecord) -> String?
  private let outage: () -> String?
  private let screen: PanePopupScreen
  private let open: () -> Void
  private let putBack: () -> Void
  private let putBackAndGo: () -> Void
  @State private var isHovered = false

  public init(
    pane: @escaping () -> PaneContentRecord?, folder: @escaping (PaneContentRecord) -> String?,
    outage: @escaping () -> String?, screen: PanePopupScreen, open: @escaping () -> Void,
    putBack: @escaping () -> Void, putBackAndGo: @escaping () -> Void
  ) {
    self.pane = pane
    self.folder = folder
    self.outage = outage
    self.screen = screen
    self.open = open
    self.putBack = putBack
    self.putBackAndGo = putBackAndGo
  }

  public var body: some View {
    if let pane = pane() {
      content(pane)
    }
  }

  private func content(_ pane: PaneContentRecord) -> some View {
    let store = PaneStatusStore.shared
    let row = PanePopupRow(
      title: pane.effectiveTitle, outage: outage(), report: store.attentionItem(for: pane.id),
      screen: screen.latest, folder: folder(pane))
    return HStack(spacing: 7) {
      HStack(spacing: 7) {
        if let indicator = store.status(for: pane.id).indicator {
          PaneStatusGlyph(indicator: indicator)
        } else {
          Image(systemName: pane.kind.symbolName)
        }
        Text(row.name)
          .lineLimit(1)
        Text(row.line)
          .foregroundStyle(row.needsYou ? IbudoTheme.warning : IbudoTheme.secondaryText)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .allowsHitTesting(false)
      if isHovered {
        HStack(spacing: 0) {
          PaneWindowButton(title: "Open", systemImage: "macwindow", action: open)
          PaneWindowButton(
            title: "Put back and go to it", systemImage: "arrow.up.forward.square",
            action: putBackAndGo)
          PaneWindowButton(title: "Put back", systemImage: "xmark", action: putBack)
        }
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 11))
    .foregroundStyle(IbudoTheme.primaryText)
    .padding(.leading, 11)
    .padding(.trailing, 6)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { PanePopupRowSurface(open: open, hover: { isHovered = $0 }) }
    .background(IbudoTheme.background, in: Self.shape)
    .overlay {
      Self.shape.strokeBorder(row.needsYou ? IbudoTheme.warning : AppChromeStyle.selectedStroke)
        .allowsHitTesting(false)
    }
    .allowsWindowActivationEvents(true)
    // The buttons show under the pointer only; VoiceOver always has them.
    .accessibilityRepresentation {
      Button(row.name, action: open)
        .accessibilityValue(row.line)
      Button("Open", action: open)
      Button("Put back and go to it", action: putBackAndGo)
      Button("Put back", action: putBack)
    }
  }
}

/// Under the row: a click opens the popup, a drag moves it.
private struct PanePopupRowSurface: NSViewRepresentable {
  let open: () -> Void
  let hover: (Bool) -> Void

  func makeNSView(context _: Context) -> PanePopupRowSurfaceView {
    PanePopupRowSurfaceView()
  }

  func updateNSView(_ view: PanePopupRowSurfaceView, context _: Context) {
    view.open = open
    view.hover = hover
  }
}

private final class PanePopupRowSurfaceView: NSView {
  var open: () -> Void = {}
  var hover: (Bool) -> Void = { _ in }
  private var press: NSEvent?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(false)
    // The popup is used with the app in the background and its row is never key.
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
        owner: self))
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
  override func mouseEntered(with _: NSEvent) { hover(true) }
  override func mouseExited(with _: NSEvent) { hover(false) }
  override func mouseDown(with event: NSEvent) { press = event }

  override func mouseDragged(with event: NSEvent) {
    guard let press,
      hypot(
        event.locationInWindow.x - press.locationInWindow.x,
        event.locationInWindow.y - press.locationInWindow.y) > 3
    else { return }
    self.press = nil
    window?.performDrag(with: press)
  }

  override func mouseUp(with _: NSEvent) {
    guard press != nil else { return }
    press = nil
    open()
  }
}
