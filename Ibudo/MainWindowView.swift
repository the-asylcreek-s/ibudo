import AppKit
import SwiftUI

struct MainWindowView: View {
    let onWindowResolved: (NSWindow) -> Void

    var body: some View {
        ZStack {
            WindowMaterialBackground()
                .ignoresSafeArea()

            IbudoTheme.background
                .opacity(IbudoTheme.backgroundOpacity)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(IbudoTheme.accent)
                        .frame(width: 8, height: 34)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ibudo")
                            .font(IbudoTheme.swiftUIFont(size: 30, weight: .semibold))
                        Text("Buildable macOS app skeleton")
                            .font(IbudoTheme.swiftUIFont(size: 16))
                            .opacity(0.72)
                    }
                }
            }
            .foregroundStyle(IbudoTheme.foreground)
            .padding(28)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(IbudoTheme.foreground.opacity(0.12), lineWidth: 1)
            )
        }
        .frame(minWidth: 900, minHeight: 600)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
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
