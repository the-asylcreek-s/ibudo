import AppKit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import SwiftUI

protocol BrowserAddressTextInputResponder: AnyObject {}

@MainActor
struct BrowserRuntimePaneBridge: View {
  let request: PaneContentRenderRequest
  let runtimeHandle: BrowserRuntimeHandle?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let canDispatch: (ActionRequest) -> Bool
  let navigationSnapshot: () -> BrowserRuntimeNavigationSnapshot?
  let attemptPendingFocus: () -> BrowserWebViewFocusOutcome?
  let addressFocusRegistry: BrowserAddressFieldFocusRegistry
  @State private var viewModel: BrowserPaneViewModel
  @State private var isAddressFocused = false
  @State private var addressFocusRequest = 0
  @State private var rendererWindowRevision = 0

  init(
    request: PaneContentRenderRequest,
    runtimeHandle: BrowserRuntimeHandle?,
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult,
    canDispatch: @escaping (ActionRequest) -> Bool,
    navigationSnapshot: (() -> BrowserRuntimeNavigationSnapshot?)? = nil,
    attemptPendingFocus: @escaping () -> BrowserWebViewFocusOutcome? = { nil },
    addressFocusRegistry: BrowserAddressFieldFocusRegistry = BrowserAddressFieldFocusRegistry()
  ) {
    self.request = request
    self.runtimeHandle = runtimeHandle
    self.dispatch = dispatch
    self.canDispatch = canDispatch
    self.navigationSnapshot = navigationSnapshot ?? { runtimeHandle?.navigationSnapshot }
    self.attemptPendingFocus = attemptPendingFocus
    self.addressFocusRegistry = addressFocusRegistry
    _viewModel = State(
      initialValue: BrowserPaneViewModel(request: request))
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
      viewModel.update(
        request: newRequest,
        runtimeSnapshot: navigationSnapshot(),
        isAddressEditing: isAddressFocused)
      requestAddressFocusIfNeeded(previousRequest: previousRequest)
    }
    .onChange(of: isAddressFocused) { wasFocused, isFocused in
      guard wasFocused, !isFocused else {
        return
      }
      reconcileAddressAfterEditing()
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .bottomLeading) {
        HStack(spacing: 8) {
          BrowserPaneChromeControls(
            request: request,
            availabilityRevision: rendererWindowRevision,
            dispatch: dispatch,
            canDispatch: canDispatch
          )

          BrowserAddressField(
            paneID: request.paneContentID,
            registry: addressFocusRegistry,
            text: $viewModel.addressText,
            placeholder: "Search or enter URL",
            isFocused: $isAddressFocused,
            focusRequest: addressFocusRequest,
            canonicalAddressRevision: viewModel.canonicalAddressRevision,
            onWindowChanged: rendererWindowDidChange,
            claimPaneFocus: claimPaneFocus,
            onSubmit: {
              submitAddress()
            }
          )
          .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)

          BrowserPaneTrailingMenu(
            request: request,
            availabilityRevision: rendererWindowRevision,
            dispatch: dispatch,
            canDispatch: canDispatch
          )
        }
        .frame(height: IbudoTheme.scaled(26))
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
      .frame(height: IbudoTheme.scaled(42))

      if let statusMessage = viewModel.statusMessage {
        Text(statusMessage)
          .font(BrowserPaneChrome.font(size: 11))
          .foregroundStyle(
            viewModel.validationMessage == nil
              ? BrowserPaneChrome.secondaryText
              : BrowserPaneChrome.error
          )
          .lineLimit(1)
          .help(statusMessage)
          .padding(.horizontal, 10)
          .padding(.bottom, 7)
      }
    }
    .background(BrowserPaneChrome.headerFill)
  }

  @ViewBuilder
  private var content: some View {
    if viewModel.context.currentURL == nil {
      BrowserEmptyStateView(title: "Enter a url to begin")
    } else if let runtimeHandle {
      // A first load that fails leaves WebKit showing a blank white page. Hide it rather than
      // removing it: browser actions, including retry, need the renderer attached to the window.
      let firstLoadFailed = viewModel.context.lastError != nil && viewModel.context.lastCommittedURL == nil
      ZStack {
        BrowserNativeViewHost(
          hostView: runtimeHandle.webView.hostView,
          allowsImplicitFocus: request.isKeyboardFocused,
          setAllowsImplicitFocus: runtimeHandle.webView.setAllowsImplicitFocus,
          onWindowChanged: rendererWindowDidChange,
          claimPaneFocus: claimPaneFocus,
          attemptPendingFocus: attemptPendingFocus
        )
        .opacity(firstLoadFailed ? 0 : 1)
        if firstLoadFailed {
          BrowserEmptyStateView(
            title: "Couldn't open this page",
            detail: viewModel.context.lastError?.code == "ssh_pane_closed"
              ? "The reason is shown above."
              : "The reason is shown above. Press Return in the address bar to try again.")
        }
      }
    } else {
      VStack(alignment: .leading, spacing: 6) {
        Text("Browser unavailable")
          .font(BrowserPaneChrome.font(size: 13, weight: .medium))
          .foregroundStyle(BrowserPaneChrome.primaryText)
        Text("The browser runtime is not available for this pane.")
          .font(BrowserPaneChrome.font(size: 12))
          .foregroundStyle(BrowserPaneChrome.secondaryText)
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

  private func claimPaneFocus() {
    _ = BrowserPaneInteractionModel.claimPaneFocus(
      renderRequest: request,
      dispatch: dispatch
    )
  }

  private func rendererWindowDidChange() {
    DispatchQueue.main.async {
      rendererWindowRevision &+= 1
    }
  }

  private func reconcileAddressAfterEditing() {
    let snapshot = navigationSnapshot()
    guard request.paneContent.browserContext?.currentURL == snapshot?.currentURL else {
      return
    }
    viewModel.update(
      request: request,
      runtimeSnapshot: snapshot,
      isAddressEditing: false)
  }

  private func submitAddress() {
    let previousSnapshot = navigationSnapshot()
    var unchangedNavigationCanonicalURL: URL?
    viewModel.submitAddress(dispatch: dispatch) {
      guard let snapshot = navigationSnapshot() else {
        return nil
      }
      guard snapshot.navigationGeneration != previousSnapshot?.navigationGeneration else {
        unchangedNavigationCanonicalURL = snapshot.currentURL
        return nil
      }
      return snapshot
    } unchangedNavigationCanonicalURL: {
      unchangedNavigationCanonicalURL
    }
  }
}

struct BrowserAddressField: NSViewRepresentable {
  let paneID: PaneContentID
  let registry: BrowserAddressFieldFocusRegistry
  @Binding var text: String
  let placeholder: String
  @Binding var isFocused: Bool
  let focusRequest: Int
  let canonicalAddressRevision: Int
  let onWindowChanged: () -> Void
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
    textField.refreshTheme()
    textField.onWindowAttached = { [weak coordinator = context.coordinator, weak textField] in
      guard let coordinator, let textField else {
        return
      }
      coordinator.requestPendingFocus(from: textField)
    }
    textField.onWindowChanged = onWindowChanged
    context.coordinator.configure(textField)
    textField.updateFocusRegistration(paneID: paneID, registry: registry)
    return textField
  }

  static func dismantleNSView(_ textField: BrowserAddressTextField, coordinator _: Coordinator) {
    guard let registry = textField.focusRegistry, let paneID = textField.registeredPaneID else {
      return
    }
    registry.unregister(paneID: paneID, generation: textField.rendererGeneration)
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
    textField.onWindowChanged = onWindowChanged
    context.coordinator.configure(textField)
    textField.updateFocusRegistration(paneID: paneID, registry: registry)
    context.coordinator.applyCanonicalAddressRevision(canonicalAddressRevision, to: textField)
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
    private var lastAppliedCanonicalAddressRevision = 0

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
      textField.setPlaceholder(placeholder)
    }

    func applyFocusRequest(_ request: Int, to textField: BrowserAddressTextField) {
      guard request > lastAppliedFocusRequest else {
        return
      }
      lastAppliedFocusRequest = request
      pendingFocusRequest = request
      requestPendingFocus(from: textField)
    }

    func applyCanonicalAddressRevision(
      _ revision: Int,
      to textField: BrowserAddressTextField
    ) {
      guard revision > lastAppliedCanonicalAddressRevision else { return }
      lastAppliedCanonicalAddressRevision = revision
      textField.stringValue = text.wrappedValue
      textField.currentEditor()?.string = text.wrappedValue
    }

    func requestPendingFocus(from textField: BrowserAddressTextField) {
      guard pendingFocusRequest != nil, let window = textField.window else {
        return
      }
      // Typing claims the pane, which asks for focus again; refocusing an editing field would
      // select what was typed so far, so the next key replaces it.
      guard textField.currentEditor() == nil else {
        pendingFocusRequest = nil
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
  BrowserAddressTextInputResponder, ThemeRefreshing
{
  var onWindowAttached: () -> Void = {}
  var onWindowChanged: () -> Void = {}
  var focusRegistry: BrowserAddressFieldFocusRegistry?
  var registeredPaneID: PaneContentID?
  var rendererGeneration = 0

  func setPlaceholder(_ placeholder: String) {
    placeholderAttributedString = NSAttributedString(
      string: placeholder,
      attributes: [
        .font: BrowserPaneChrome.nsFont(size: 12),
        .foregroundColor: BrowserPaneChrome.nsTertiaryText,
      ]
    )
  }

  func refreshTheme() {
    font = BrowserPaneChrome.nsFont(size: 12)
    textColor = BrowserPaneChrome.nsPrimaryText
    if let placeholder = placeholderAttributedString?.string { setPlaceholder(placeholder) }
  }

  func updateFocusRegistration(
    paneID: PaneContentID,
    registry: BrowserAddressFieldFocusRegistry
  ) {
    if focusRegistry === registry, registeredPaneID == paneID {
      return
    }
    if let oldRegistry = focusRegistry, let oldPaneID = registeredPaneID {
      oldRegistry.unregister(paneID: oldPaneID, generation: rendererGeneration)
    }
    focusRegistry = registry
    registeredPaneID = paneID
    rendererGeneration = registry.register(self, for: paneID)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    onWindowChanged()
    guard window != nil else {
      return
    }
    onWindowAttached()
    if let registeredPaneID {
      focusRegistry?.fieldDidAttachToWindow(paneID: registeredPaneID)
    }
  }
}

private struct BrowserEmptyStateView: View {
  let title: String
  var detail: String?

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

      Text(title)
        .font(BrowserPaneChrome.font(size: 13, weight: .medium))
        .foregroundStyle(BrowserPaneChrome.primaryText)

      if let detail {
        Text(detail)
          .font(BrowserPaneChrome.font(size: 12))
          .foregroundStyle(BrowserPaneChrome.secondaryText)
      }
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

enum BrowserPaneChrome {
  @MainActor static var background: Color { IbudoTheme.background }
  @MainActor static var foreground: Color { IbudoTheme.foreground }
  @MainActor static var accent: Color { IbudoTheme.accent }
  @MainActor static var selectedText: Color { IbudoTheme.selectedText }
  @MainActor static var error: Color { IbudoTheme.error }

  @MainActor static var headerFill: Color { background.opacity(0.48) }
  @MainActor static var border: Color { foreground.opacity(0.34) }
  @MainActor static var primaryText: Color { foreground.opacity(0.90) }
  @MainActor static var secondaryText: Color { foreground.opacity(0.62) }
  @MainActor static var tertiaryText: Color { foreground.opacity(0.40) }

  @MainActor static var nsPrimaryText: NSColor {
    IbudoTheme.nsForeground.withAlphaComponent(0.90)
  }
  @MainActor static var nsTertiaryText: NSColor {
    IbudoTheme.nsForeground.withAlphaComponent(0.40)
  }

  @MainActor static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }

  @MainActor static func nsFont(size: CGFloat) -> NSFont {
    IbudoTheme.uiFont(size: size)
  }
}

private struct BrowserNativeViewHost: NSViewRepresentable {
  let hostView: NSView
  let allowsImplicitFocus: Bool
  let setAllowsImplicitFocus: (Bool) -> Void
  let onWindowChanged: () -> Void
  let claimPaneFocus: () -> Void
  let attemptPendingFocus: () -> BrowserWebViewFocusOutcome?

  func makeNSView(context _: Context) -> BrowserNativeContainerView {
    setAllowsImplicitFocus(allowsImplicitFocus)
    return BrowserNativeContainerView(
      hostView: hostView,
      onWindowChanged: onWindowChanged,
      claimPaneFocus: claimPaneFocus,
      attemptPendingFocus: attemptPendingFocus
    )
  }

  func updateNSView(_ nsView: BrowserNativeContainerView, context _: Context) {
    setAllowsImplicitFocus(allowsImplicitFocus)
    nsView.claimPaneFocus = claimPaneFocus
    nsView.attemptPendingFocus = attemptPendingFocus
    nsView.onWindowChanged = onWindowChanged
    nsView.host(hostView)
  }

  static func dismantleNSView(_ nsView: BrowserNativeContainerView, coordinator _: ()) {
    nsView.host(nil)
  }
}

final class BrowserNativeContainerView: NSView, BrowserOwnedTextInputResponder {
  var onWindowChanged: () -> Void
  var claimPaneFocus: () -> Void
  var attemptPendingFocus: () -> BrowserWebViewFocusOutcome?
  private static let containers = NSHashTable<BrowserNativeContainerView>.weakObjects()
  /// The page this copy of the pane shows. While two copies are on screen, only one holds it.
  private var hostedView: NSView?
  private var hostedConstraints: [NSLayoutConstraint] = []
  private var lastClaimedMouseDownEventNumber: Int?

  init(
    hostView: NSView,
    onWindowChanged: @escaping () -> Void,
    claimPaneFocus: @escaping () -> Void,
    attemptPendingFocus: @escaping () -> BrowserWebViewFocusOutcome?
  ) {
    self.onWindowChanged = onWindowChanged
    self.claimPaneFocus = claimPaneFocus
    self.attemptPendingFocus = attemptPendingFocus
    super.init(frame: .zero)
    Self.containers.add(self)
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
    onWindowChanged()
    guard window != nil else {
      if let hostedView, hostedView.superview === self { giveBack(hostedView) }
      return
    }
    host(hostedView, enteringWindow: true)
    _ = attemptPendingFocus()
  }

  /// SwiftUI can update the outgoing copy of a pane after its replacement is on screen, or mount a
  /// copy for a moment. Only a copy entering the window takes the page from one already there.
  func host(_ view: NSView?, enteringWindow: Bool = false) {
    guard hostedView !== view || view?.superview !== self else {
      return
    }

    if let hostedView, hostedView !== view, hostedView.superview === self {
      NSLayoutConstraint.deactivate(hostedConstraints)
      hostedView.removeFromSuperview()
      giveBack(hostedView)
    }
    hostedConstraints = []
    hostedView = view

    guard let view else {
      return
    }

    if let owner = view.superview, owner !== self {
      if !enteringWindow, owner is BrowserNativeContainerView, owner.window != nil { return }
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

  /// Another copy of the pane may still be on screen, waiting for the page this one held.
  private func giveBack(_ view: NSView) {
    Self.containers.allObjects.first {
      $0 !== self && $0.window != nil && $0.hostedView === view
    }?.host(view, enteringWindow: true)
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
