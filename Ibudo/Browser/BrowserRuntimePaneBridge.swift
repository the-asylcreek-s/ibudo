import AppKit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCore
import SwiftUI

protocol BrowserAddressTextInputResponder: AnyObject {}

@MainActor
struct BrowserRuntimePaneBridge: View {
  let request: PaneContentRenderRequest
  let runtimeHandle: BrowserRuntimeHandle?
  let searchEngine: BrowserSearchEngine
  let navigate: (BrowserPaneNavigationRequest) -> Void
  let claimPaneFocus: () -> Void
  let attemptPendingFocus: () -> BrowserWebViewFocusOutcome?
  @State private var viewModel: BrowserPaneViewModel
  @State private var isAddressFocused = false
  @State private var addressFocusRequest = 0

  init(
    request: PaneContentRenderRequest,
    runtimeHandle: BrowserRuntimeHandle?,
    searchEngine: BrowserSearchEngine = .default,
    navigate: @escaping (BrowserPaneNavigationRequest) -> Void,
    claimPaneFocus: @escaping () -> Void = {},
    attemptPendingFocus: @escaping () -> BrowserWebViewFocusOutcome? = { nil }
  ) {
    self.request = request
    self.runtimeHandle = runtimeHandle
    self.searchEngine = searchEngine
    self.navigate = navigate
    self.claimPaneFocus = claimPaneFocus
    self.attemptPendingFocus = attemptPendingFocus
    _viewModel = State(
      initialValue: BrowserPaneViewModel(request: request, searchEngine: searchEngine))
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
      requestAddressFocusIfNeeded(previousRequest: nil)
    }
    .onChange(of: request) { _, newRequest in
      let previousRequest = viewModel.request
      viewModel.update(request: newRequest)
      requestAddressFocusIfNeeded(previousRequest: previousRequest)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .bottomLeading) {
        HStack(spacing: 8) {
          Text("⌕")
            .font(BrowserPaneChrome.font(size: 12, weight: .medium))
            .foregroundStyle(BrowserPaneChrome.accent)

          BrowserAddressField(
            text: $viewModel.addressText,
            placeholder: "Search or enter URL",
            isFocused: $isAddressFocused,
            focusRequest: addressFocusRequest,
            claimPaneFocus: claimPaneFocus,
            onSubmit: {
              viewModel.submitAddress(navigate: navigate)
            }
          )
          .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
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
      BrowserNativeViewHost(
        hostView: runtimeHandle.webView.hostView,
        allowsImplicitFocus: request.isKeyboardFocused,
        setAllowsImplicitFocus: runtimeHandle.webView.setAllowsImplicitFocus,
        claimPaneFocus: claimPaneFocus,
        attemptPendingFocus: attemptPendingFocus
      )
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

  private func requestAddressFocusIfNeeded(previousRequest: PaneContentRenderRequest?) {
    guard viewModel.shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus else {
      return
    }
    if previousRequest?.paneContentID == request.paneContentID,
      previousRequest?.isKeyboardFocused == true,
      previousRequest?.paneContent.browserContext?.currentURL == nil
    {
      return
    }
    addressFocusRequest += 1
  }
}

struct BrowserAddressField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  @Binding var isFocused: Bool
  let focusRequest: Int
  let claimPaneFocus: () -> Void
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      text: $text,
      placeholder: placeholder,
      isFocused: $isFocused,
      claimPaneFocus: claimPaneFocus,
      onSubmit: onSubmit
    )
  }

  func makeNSView(context: Context) -> BrowserAddressTextField {
    let textField = BrowserAddressTextField()
    textField.delegate = context.coordinator
    textField.target = context.coordinator
    textField.action = #selector(Coordinator.submit(_:))
    textField.isBordered = false
    textField.isBezeled = false
    textField.drawsBackground = false
    textField.focusRingType = .none
    textField.isEditable = true
    textField.isSelectable = true
    textField.usesSingleLineMode = true
    textField.lineBreakMode = .byTruncatingMiddle
    textField.font = BrowserPaneChrome.nsFont(size: 12)
    textField.textColor = BrowserPaneChrome.nsPrimaryText
    textField.onWindowAttached = { [weak coordinator = context.coordinator, weak textField] in
      guard let coordinator, let textField else {
        return
      }
      coordinator.requestPendingFocus(from: textField)
    }
    context.coordinator.configure(textField)
    return textField
  }

  func updateNSView(_ textField: BrowserAddressTextField, context: Context) {
    context.coordinator.text = $text
    context.coordinator.placeholder = placeholder
    context.coordinator.isFocused = $isFocused
    context.coordinator.claimPaneFocus = claimPaneFocus
    context.coordinator.onSubmit = onSubmit
    textField.onWindowAttached = { [weak coordinator = context.coordinator, weak textField] in
      guard let coordinator, let textField else {
        return
      }
      coordinator.requestPendingFocus(from: textField)
    }
    context.coordinator.configure(textField)
    if textField.currentEditor() == nil, textField.stringValue != text {
      textField.stringValue = text
    }
    context.coordinator.applyFocusRequest(focusRequest, to: textField)
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate, BrowserOwnedTextInputResponder,
    BrowserAddressTextInputResponder
  {
    var text: Binding<String>
    var placeholder: String
    var isFocused: Binding<Bool>
    var claimPaneFocus: () -> Void
    var onSubmit: () -> Void
    private var lastAppliedFocusRequest = 0
    private var pendingFocusRequest: Int?

    init(
      text: Binding<String>,
      placeholder: String,
      isFocused: Binding<Bool>,
      claimPaneFocus: @escaping () -> Void,
      onSubmit: @escaping () -> Void
    ) {
      self.text = text
      self.placeholder = placeholder
      self.isFocused = isFocused
      self.claimPaneFocus = claimPaneFocus
      self.onSubmit = onSubmit
    }

    func configure(_ textField: BrowserAddressTextField) {
      textField.placeholderAttributedString = NSAttributedString(
        string: placeholder,
        attributes: [
          .font: BrowserPaneChrome.nsFont(size: 12),
          .foregroundColor: BrowserPaneChrome.nsTertiaryText,
        ]
      )
    }

    func applyFocusRequest(_ request: Int, to textField: BrowserAddressTextField) {
      guard request > lastAppliedFocusRequest else {
        return
      }
      lastAppliedFocusRequest = request
      pendingFocusRequest = request
      requestPendingFocus(from: textField)
    }

    func requestPendingFocus(from textField: BrowserAddressTextField) {
      guard pendingFocusRequest != nil, let window = textField.window else {
        return
      }
      claimPaneFocus()
      let didFocus = window.firstResponder === textField || window.makeFirstResponder(textField)
      guard didFocus else {
        return
      }
      pendingFocusRequest = nil
      isFocused.wrappedValue = true
    }

    @objc func submit(_ sender: NSTextField) {
      text.wrappedValue = sender.stringValue
      onSubmit()
      sender.stringValue = text.wrappedValue
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
      guard let textField = notification.object as? NSTextField else {
        return
      }
      text.wrappedValue = textField.stringValue
      claimPaneFocus()
      isFocused.wrappedValue = true
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let textField = notification.object as? NSTextField else {
        return
      }
      text.wrappedValue = textField.stringValue
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      guard let textField = notification.object as? NSTextField else {
        return
      }
      text.wrappedValue = textField.stringValue
      isFocused.wrappedValue = false
    }
  }
}

final class BrowserAddressTextField: NSTextField, BrowserOwnedTextInputResponder,
  BrowserAddressTextInputResponder
{
  var onWindowAttached: () -> Void = {}

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      return
    }
    onWindowAttached()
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

  static let nsPrimaryText = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 0.90)
  static let nsTertiaryText = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 0.40)

  static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    if NSFont(name: "Maple Mono", size: size) != nil {
      return .custom("Maple Mono", size: size).weight(weight)
    }
    return .system(size: size, weight: weight, design: .monospaced)
  }

  static func nsFont(size: CGFloat) -> NSFont {
    NSFont(name: "Maple Mono", size: size)
      ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
  }
}

private struct BrowserNativeViewHost: NSViewRepresentable {
  let hostView: NSView
  let allowsImplicitFocus: Bool
  let setAllowsImplicitFocus: (Bool) -> Void
  let claimPaneFocus: () -> Void
  let attemptPendingFocus: () -> BrowserWebViewFocusOutcome?

  func makeNSView(context _: Context) -> BrowserNativeContainerView {
    setAllowsImplicitFocus(allowsImplicitFocus)
    return BrowserNativeContainerView(
      hostView: hostView,
      claimPaneFocus: claimPaneFocus,
      attemptPendingFocus: attemptPendingFocus
    )
  }

  func updateNSView(_ nsView: BrowserNativeContainerView, context _: Context) {
    setAllowsImplicitFocus(allowsImplicitFocus)
    nsView.claimPaneFocus = claimPaneFocus
    nsView.attemptPendingFocus = attemptPendingFocus
    nsView.host(hostView)
  }

  static func dismantleNSView(_ nsView: BrowserNativeContainerView, coordinator _: ()) {
    nsView.host(nil)
  }
}

private final class BrowserNativeContainerView: NSView, BrowserOwnedTextInputResponder {
  var claimPaneFocus: () -> Void
  var attemptPendingFocus: () -> BrowserWebViewFocusOutcome?
  private var hostedView: NSView?
  private var hostedConstraints: [NSLayoutConstraint] = []
  private var lastClaimedMouseDownEventNumber: Int?

  init(
    hostView: NSView,
    claimPaneFocus: @escaping () -> Void,
    attemptPendingFocus: @escaping () -> BrowserWebViewFocusOutcome?
  ) {
    self.claimPaneFocus = claimPaneFocus
    self.attemptPendingFocus = attemptPendingFocus
    super.init(frame: .zero)
    host(hostView)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    nil
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hitView = super.hitTest(point)
    if hitView != nil {
      claimPaneFocusForCurrentMouseDown()
    }
    return hitView
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      return
    }
    _ = attemptPendingFocus()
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
    _ = attemptPendingFocus()
  }

  private func claimPaneFocusForCurrentMouseDown() {
    guard
      let event = NSApp.currentEvent,
      event.window === window,
      isMouseDownEvent(event)
    else {
      return
    }
    guard lastClaimedMouseDownEventNumber != event.eventNumber else {
      return
    }
    lastClaimedMouseDownEventNumber = event.eventNumber
    claimPaneFocus()
  }

  private func isMouseDownEvent(_ event: NSEvent) -> Bool {
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      return true
    default:
      return false
    }
  }
}
