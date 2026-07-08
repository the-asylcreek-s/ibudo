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
      Divider()
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.clear)
    .onChange(of: request) { _, newRequest in
      viewModel.update(request: newRequest)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(viewModel.title)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Spacer(minLength: 0)

        if viewModel.context.isLoading {
          ProgressView()
            .controlSize(.small)
            .frame(width: 16, height: 16)
        }
      }

      TextField("Enter URL", text: $viewModel.addressText)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 12))
        .onSubmit {
          viewModel.submitAddress(navigate: navigate)
        }

      Text(viewModel.statusMessage ?? " ")
        .font(.system(size: 11))
        .foregroundStyle(viewModel.validationMessage == nil ? Color.secondary : Color.red)
        .lineLimit(1)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .frame(height: 76, alignment: .topLeading)
  }

  @ViewBuilder
  private var content: some View {
    if let runtimeHandle {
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
