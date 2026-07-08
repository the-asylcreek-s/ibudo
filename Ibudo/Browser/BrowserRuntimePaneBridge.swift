import AppKit
import IbudoAppShell
import IbudoBrowserRuntime
import SwiftUI

@MainActor
struct BrowserRuntimePaneBridge: View {
  let request: PaneContentRenderRequest
  let runtimeHandle: BrowserRuntimeHandle?
  let navigate: (BrowserPaneNavigationRequest) -> Void
  @State private var viewModel: BrowserPaneViewModel
  @FocusState private var isAddressFocused: Bool

  init(
    request: PaneContentRenderRequest,
    runtimeHandle: BrowserRuntimeHandle?,
    navigate: @escaping (BrowserPaneNavigationRequest) -> Void
  ) {
    self.request = request
    self.runtimeHandle = runtimeHandle
    self.navigate = navigate
    _viewModel = State(initialValue: BrowserPaneViewModel(request: request))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Rectangle()
        .fill(BrowserPaneChrome.border)
        .frame(height: 1)
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.clear)
    .onAppear {
      focusAddressFieldIfNeeded()
    }
    .onChange(of: request) { _, newRequest in
      viewModel.update(request: newRequest)
      focusAddressFieldIfNeeded()
    }
    .onChange(of: request.isKeyboardFocused) { _, _ in
      focusAddressFieldIfNeeded()
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .bottomLeading) {
        HStack(spacing: 8) {
          Text("⌕")
            .font(BrowserPaneChrome.font(size: 12, weight: .medium))
            .foregroundStyle(BrowserPaneChrome.accent)

          TextField(
            "",
            text: $viewModel.addressText,
            prompt: Text("Enter URL").foregroundStyle(BrowserPaneChrome.tertiaryText)
          )
          .textFieldStyle(.plain)
          .font(BrowserPaneChrome.font(size: 12))
          .foregroundStyle(BrowserPaneChrome.primaryText)
          .focused($isAddressFocused)
          .onSubmit {
            viewModel.submitAddress(navigate: navigate)
          }
        }
        .frame(height: 26)
        .padding(.horizontal, 9)
        .overlay(
          RoundedRectangle(cornerRadius: 6)
            .stroke(addressBorderColor, lineWidth: isAddressFocused ? 1.2 : 1)
        )
        .background(Color.clear)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)

        if viewModel.context.isLoading {
          BrowserLoadingProgressView(progress: viewModel.context.estimatedProgress)
        }
      }
      .frame(height: 42)

      if let statusMessage = viewModel.statusMessage {
        Text(statusMessage)
          .font(BrowserPaneChrome.font(size: 11))
          .foregroundStyle(
            viewModel.validationMessage == nil
              ? BrowserPaneChrome.secondaryText
              : BrowserPaneChrome.error
          )
          .lineLimit(1)
          .padding(.horizontal, 10)
          .padding(.bottom, 7)
      }
    }
    .background(BrowserPaneChrome.headerFill)
  }

  @ViewBuilder
  private var content: some View {
    if viewModel.context.currentURL == nil {
      BrowserEmptyStateView()
    } else if let runtimeHandle {
      BrowserNativeViewHost(hostView: runtimeHandle.webView.hostView)
    } else {
      VStack(alignment: .leading, spacing: 6) {
        Text("Browser unavailable")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.primary)
        Text("The browser runtime is not available for this pane.")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
  }

  private var addressBorderColor: Color {
    isAddressFocused ? BrowserPaneChrome.selectedText : BrowserPaneChrome.border
  }

  private func focusAddressFieldIfNeeded() {
    if request.isKeyboardFocused {
      isAddressFocused = true
    }
  }
}

private struct BrowserEmptyStateView: View {
  var body: some View {
    VStack(spacing: 10) {
      RoundedRectangle(cornerRadius: 7)
        .stroke(BrowserPaneChrome.border, lineWidth: 1)
        .frame(width: 72, height: 48)
        .overlay(alignment: .topLeading) {
          VStack(alignment: .leading, spacing: 6) {
            Capsule()
              .fill(BrowserPaneChrome.tertiaryText)
              .frame(width: 48, height: 2)
            Capsule()
              .fill(BrowserPaneChrome.tertiaryText.opacity(0.72))
              .frame(width: 42, height: 2)
            Capsule()
              .fill(BrowserPaneChrome.tertiaryText.opacity(0.48))
              .frame(width: 34, height: 2)
          }
          .padding(.top, 11)
          .padding(.leading, 11)
        }

      Text("Enter a url to begin")
        .font(BrowserPaneChrome.font(size: 13, weight: .medium))
        .foregroundStyle(BrowserPaneChrome.primaryText)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    .background(Color.clear)
  }
}

private struct BrowserLoadingProgressView: View {
  let progress: Double

  var body: some View {
    GeometryReader { proxy in
      Rectangle()
        .fill(BrowserPaneChrome.accent)
        .frame(width: proxy.size.width * boundedProgress, height: 2)
    }
    .frame(height: 2)
  }

  private var boundedProgress: Double {
    guard progress.isFinite, progress > 0 else {
      return 0.08
    }
    return min(max(progress, 0), 1)
  }
}

private enum BrowserPaneChrome {
  static let background = Color(red: 0.114, green: 0.125, blue: 0.129)
  static let foreground = Color(red: 0.922, green: 0.859, blue: 0.698)
  static let accent = Color(red: 0.271, green: 0.522, blue: 0.533)
  static let selectedText = Color(red: 0.980, green: 0.741, blue: 0.184)
  static let error = Color(red: 0.984, green: 0.286, blue: 0.204)

  static let headerFill = background.opacity(0.48)
  static let border = foreground.opacity(0.34)
  static let primaryText = foreground.opacity(0.90)
  static let secondaryText = foreground.opacity(0.62)
  static let tertiaryText = foreground.opacity(0.40)

  static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    if NSFont(name: "Maple Mono", size: size) != nil {
      return .custom("Maple Mono", size: size).weight(weight)
    }
    return .system(size: size, weight: weight, design: .monospaced)
  }
}

private struct BrowserNativeViewHost: NSViewRepresentable {
  let hostView: NSView

  func makeNSView(context _: Context) -> BrowserNativeContainerView {
    BrowserNativeContainerView(hostView: hostView)
  }

  func updateNSView(_ nsView: BrowserNativeContainerView, context _: Context) {
    nsView.host(hostView)
  }

  static func dismantleNSView(_ nsView: BrowserNativeContainerView, coordinator _: ()) {
    nsView.host(nil)
  }
}

private final class BrowserNativeContainerView: NSView {
  private var hostedView: NSView?
  private var hostedConstraints: [NSLayoutConstraint] = []

  init(hostView: NSView) {
    super.init(frame: .zero)
    host(hostView)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    nil
  }

  func host(_ view: NSView?) {
    guard hostedView !== view || view?.superview !== self else {
      return
    }

    if hostedView?.superview === self {
      NSLayoutConstraint.deactivate(hostedConstraints)
      hostedView?.removeFromSuperview()
    }
    hostedConstraints = []
    hostedView = view

    guard let view else {
      return
    }

    if let currentParent = view.superview, currentParent !== self {
      view.removeFromSuperview()
    }

    view.translatesAutoresizingMaskIntoConstraints = false
    if view.superview !== self {
      addSubview(view)
    }
    hostedConstraints = [
      view.leadingAnchor.constraint(equalTo: leadingAnchor),
      view.trailingAnchor.constraint(equalTo: trailingAnchor),
      view.topAnchor.constraint(equalTo: topAnchor),
      view.bottomAnchor.constraint(equalTo: bottomAnchor),
    ]
    NSLayoutConstraint.activate(hostedConstraints)
  }
}
