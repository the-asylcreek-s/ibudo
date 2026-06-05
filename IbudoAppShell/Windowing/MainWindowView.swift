import AppKit
import SwiftUI

public struct MainWindowView: View {
  private let commandPaletteController: CommandPaletteController?
  private let onWindowResolved: (NSWindow) -> Void

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.onWindowResolved = onWindowResolved
  }

  public var body: some View {
    ZStack {
      WindowMaterialBackground()
        .ignoresSafeArea()

      IbudoTheme.background
        .opacity(IbudoTheme.backgroundOpacity)
        .ignoresSafeArea()

      AppShellView(commandPaletteController: commandPaletteController)
    }
    .frame(minWidth: AppChromeStyle.windowMinWidth, minHeight: AppChromeStyle.windowMinHeight)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .containerBackground(.clear, for: .window)
    .background(WindowAccessor(onResolve: onWindowResolved))
  }
}

struct WindowMaterialBackground: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .hudWindow
    view.blendingMode = .behindWindow
    view.state = .active
    return view
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
    nsView.material = .hudWindow
    nsView.blendingMode = .behindWindow
    nsView.state = .active
  }
}
