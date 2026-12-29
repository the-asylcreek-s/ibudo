import AppKit
import SwiftUI

public enum LocalServerStartupPhase: Equatable, Sendable {
  case starting
  case failed(String)
  /// The running server cannot be used until it is restarted.
  case incompatible
  case sessionRestartRequired
  case ownedByAnotherCopy
}

/// Non-blocking prompt shown in the bottom-right corner once the background check confirms
/// the running local server is older than the bundled one.
public enum LocalServerOutdatedNotice: Equatable, Sendable {
  case available
  case restarting
  case failed(String)
}

/// Startup content uses the same native theme and glass renderer as the workspace.
public struct LocalServerStartupScreen: View {
  private let phase: LocalServerStartupPhase
  private let showsStartingIndicator: Bool
  private let retry: () -> Void
  private let restart: () -> Void

  public init(
    phase: LocalServerStartupPhase,
    showsStartingIndicator: Bool = true,
    retry: @escaping () -> Void,
    restart: @escaping () -> Void
  ) {
    self.phase = phase
    self.showsStartingIndicator = showsStartingIndicator
    self.retry = retry
    self.restart = restart
  }

  private let restartConsequence =
    "Restarting it ends the shells and programs running in your terminals. Each terminal reopens in its directory."

  private func detail(_ text: String) -> some View {
    Text(text)
      .font(IbudoTheme.swiftUIFont(size: 12))
      .foregroundStyle(IbudoTheme.foreground.opacity(0.7))
      .multilineTextAlignment(.center)
      .frame(maxWidth: 440)
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground().ignoresSafeArea()
      if phase != .starting || showsStartingIndicator {
        VStack(spacing: 16) {
          Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
            .resizable()
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
          Text("ibùdó")
            .font(IbudoTheme.swiftUIFont(size: 22, weight: .semibold))
          switch phase {
          case .starting:
            ProgressView().controlSize(.small)
            Text("Starting local server…")
              .foregroundStyle(IbudoTheme.foreground.opacity(0.7))
          case .failed(let failure):
            Text("Couldn't start the local server.")
            detail(failure)
              .textSelection(.enabled)
            Button(action: retry) { Text("Retry").font(IbudoTheme.swiftUIFont(size: 13)) }
              .keyboardShortcut(.defaultAction)
          case .sessionRestartRequired:
            Text("This version of ibùdó needs a server restart.")
            detail(restartConsequence)
            Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
          case .incompatible:
            Text("The local server is from another version of ibùdó and can't be used.")
            detail(restartConsequence)
            Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
          case .ownedByAnotherCopy:
            Text("This copy of ibùdó can't use the running local server.")
            detail("It was probably started by another copy of ibùdó.")
            detail(restartConsequence)
            Button(action: restart) { Text("Restart Server").font(IbudoTheme.swiftUIFont(size: 13)) }
          }
        }
        .font(IbudoTheme.swiftUIFont(size: 14))
        .foregroundStyle(IbudoTheme.foreground)
        .tint(IbudoTheme.accent)
        .padding(32)
        .transition(ChromeMotion.fade)
      }
    }
    .chromeAnimation(ChromeMotion.quick, value: showsStartingIndicator)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("ibudo-local-server-startup")
    .toolbar(removing: .title)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .containerBackground(.clear, for: .window)
    .background {
      WindowAccessor(
        onAttach: { window in
          WindowAppearanceController.prepareAppManagedTitlebar(for: window)
        },
        onResolve: { _ in }
      )
    }
  }
}

/// Compact non-blocking toasts in the bottom-right corner of the view they overlay, covering any
/// controls there. Hosted in a borderless non-activating child panel so WindowServer occludes
/// hover, tooltips, and cursor changes on the controls underneath it.
public struct ServerToastOverlay: View {
  private let notice: LocalServerOutdatedNotice?
  private let restart: () -> Void
  private let dismiss: () -> Void
  private let offline: RemoteServerOfflineNotice?
  private let reconnect: () -> Void

  public init(
    notice: LocalServerOutdatedNotice?,
    restart: @escaping () -> Void,
    dismiss: @escaping () -> Void,
    offline: RemoteServerOfflineNotice? = nil,
    reconnect: @escaping () -> Void = {}
  ) {
    self.notice = notice
    self.restart = restart
    self.dismiss = dismiss
    self.offline = offline
    self.reconnect = reconnect
  }

  public var body: some View {
    ServerToastWindowHost(
      notice: notice, restart: restart, dismiss: dismiss, offline: offline, reconnect: reconnect
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
  }
}

@MainActor
@Observable
private final class ServerToastModel {
  var notice: LocalServerOutdatedNotice?
  var restart: () -> Void = {}
  var dismiss: () -> Void = {}
  var offline: RemoteServerOfflineNotice?
  var reconnect: () -> Void = {}
}

private struct ServerToastWindowContent: View {
  let model: ServerToastModel

  private var cornerInset: CGFloat {
    IbudoTheme.scaled(12)
  }

  private var cardTransition: AnyTransition {
    ChromeMotion.reducesMotion
      ? .identity
      : .asymmetric(
        insertion: .opacity
          .combined(with: .scale(scale: 0.96, anchor: .bottomTrailing))
          .combined(with: .offset(y: 6)),
        removal: .opacity
          .combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
  }

  var body: some View {
    VStack(alignment: .trailing, spacing: IbudoTheme.scaled(8)) {
      if let notice = model.notice {
        LocalServerOutdatedToastCard(
          notice: notice, restart: model.restart, dismiss: model.dismiss
        )
        .transition(cardTransition)
      }
      if let offline = model.offline {
        RemoteServerOfflineToastCard(notice: offline, reconnect: model.reconnect)
          .transition(cardTransition)
      }
    }
    .padding(.horizontal, cornerInset)
    .padding(.bottom, cornerInset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    .chromeAnimation(.spring(duration: 0.30, bounce: 0.06), value: model.notice)
    .chromeAnimation(.spring(duration: 0.30, bounce: 0.06), value: model.offline)
  }
}

private final class NonActivatingToastPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init() {
    super.init(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isExcludedFromWindowsMenu = true
    hidesOnDeactivate = false
    isMovable = false
    isReleasedWhenClosed = false
    collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
  }
}

private final class FirstMouseToastHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct ServerToastWindowHost: NSViewRepresentable {
  let notice: LocalServerOutdatedNotice?
  let restart: () -> Void
  let dismiss: () -> Void
  let offline: RemoteServerOfflineNotice?
  let reconnect: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView(frame: .zero)
    context.coordinator.anchor = view
    view.onWindowChange = { [weak coordinator = context.coordinator] window in
      coordinator?.attach(to: window)
    }
    view.onLayout = { [weak coordinator = context.coordinator] in
      coordinator?.syncPanelFrame()
    }
    context.coordinator.update(
      notice: notice, restart: restart, dismiss: dismiss, offline: offline, reconnect: reconnect)
    return view
  }

  func updateNSView(_ nsView: AnchorView, context: Context) {
    context.coordinator.attach(to: nsView.window)
    context.coordinator.update(
      notice: notice, restart: restart, dismiss: dismiss, offline: offline, reconnect: reconnect)
  }

  static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
    nsView.onWindowChange = nil
    nsView.onLayout = nil
    coordinator.teardown()
  }

  final class AnchorView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?
    var onLayout: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
      super.layout()
      onLayout?()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      onWindowChange?(window)
    }
  }

  @MainActor
  final class Coordinator {
    private let model = ServerToastModel()
    weak var anchor: NSView?
    private weak var parentWindow: NSWindow?
    private var panel: NonActivatingToastPanel?
    private var closeObserver: NSObjectProtocol?
    private var detachTask: Task<Void, Never>?
    private var showsCards = false

    func attach(to window: NSWindow?) {
      guard parentWindow !== window else {
        if window != nil, showsCards { ensurePanelVisible() }
        return
      }
      detachPanelImmediately()
      parentWindow = window
      if window != nil, showsCards {
        ensurePanelVisible()
      }
    }

    func update(
      notice: LocalServerOutdatedNotice?,
      restart: @escaping () -> Void,
      dismiss: @escaping () -> Void,
      offline: RemoteServerOfflineNotice?,
      reconnect: @escaping () -> Void
    ) {
      model.restart = restart
      model.dismiss = dismiss
      model.reconnect = reconnect
      showsCards = notice != nil || offline != nil

      if showsCards {
        detachTask?.cancel()
        detachTask = nil
        if parentWindow != nil {
          ensurePanelVisible()
        }
      } else {
        scheduleDetach()
      }
      if model.notice != notice { model.notice = notice }
      if model.offline != offline { model.offline = offline }
    }

    func teardown() {
      detachTask?.cancel()
      detachTask = nil
      showsCards = false
      model.notice = nil
      model.offline = nil
      detachPanelImmediately()
      parentWindow = nil
    }

    private func ensurePanelVisible() {
      guard let parentWindow else { return }
      let panel: NonActivatingToastPanel
      if let existing = self.panel {
        panel = existing
      } else {
        let created = NonActivatingToastPanel()
        let hostingView = FirstMouseToastHostingView(
          rootView: ServerToastWindowContent(model: model))
        // `syncPanelFrame` owns the size; the card's own minimum is measured at its narrowest.
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = hostingView
        self.panel = created
        panel = created
      }

      syncPanelFrame()
      if panel.parent !== parentWindow {
        parentWindow.addChildWindow(panel, ordered: .above)
        observeClose(of: parentWindow)
      }
    }

    func syncPanelFrame() {
      guard let panel, let anchor, let window = anchor.window else { return }
      let region = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
      let size = NSSize(
        width: min(IbudoTheme.scaled(440), region.width), height: IbudoTheme.scaled(340))
      let frame = NSRect(
        origin: NSPoint(x: region.maxX - size.width, y: region.minY), size: size)
      if panel.frame != frame {
        panel.setFrame(frame, display: true)
      }
    }

    private func observeClose(of parentWindow: NSWindow) {
      clearCloseObserver()
      closeObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: parentWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.detachPanelImmediately()
        }
      }
    }

    private func clearCloseObserver() {
      if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
      closeObserver = nil
    }

    private func scheduleDetach() {
      guard panel != nil else { return }
      detachTask?.cancel()
      if ChromeMotion.reducesMotion {
        detachPanelImmediately()
        return
      }
      detachTask = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, let self, !self.showsCards else { return }
        self.detachPanelImmediately()
      }
    }

    private func detachPanelImmediately() {
      clearCloseObserver()
      guard let panel else { return }
      if let parent = panel.parent {
        parent.removeChildWindow(panel)
      }
      panel.orderOut(nil)
      self.panel = nil
    }
  }
}

private struct ToastBackdropBlurView: NSViewRepresentable {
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

extension View {
  func toastCard(borderColor: Color) -> some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    return padding(.horizontal, 13)
      .padding(.top, 11)
      .padding(.bottom, 10)
      .fixedSize(horizontal: false, vertical: true)
      .background(IbudoTheme.foreground.opacity(0.06), in: shape)
      .background(IbudoTheme.background.opacity(0.84), in: shape)
      .background(ToastBackdropBlurView().clipShape(shape))
      .overlay(shape.strokeBorder(borderColor, lineWidth: 1))
      .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
  }
}

struct ToastPrimaryButton: View {
  let title: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(IbudoTheme.swiftUIFont(size: 11.5, weight: .semibold))
        .foregroundStyle(IbudoTheme.accent)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: IbudoTheme.scaled(24))
        .background(
          RoundedRectangle(cornerRadius: 5)
            .fill(IbudoTheme.accent.opacity(isHovered ? 0.28 : 0.18))
        )
        .overlay(
          RoundedRectangle(cornerRadius: 5)
            .strokeBorder(IbudoTheme.accent.opacity(0.38), lineWidth: 1)
        )
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .pointingHandCursor()
  }
}

private struct LocalServerOutdatedToastCard: View {
  let notice: LocalServerOutdatedNotice
  let restart: () -> Void
  let dismiss: () -> Void

  @State private var isCloseHovered = false
  @State private var isSecondaryHovered = false

  private var stateIdentity: Int {
    switch notice {
    case .available: 0
    case .restarting: 1
    case .failed: 2
    }
  }

  private var borderColor: Color {
    if case .failed = notice {
      return IbudoTheme.error.opacity(0.36)
    }
    return IbudoTheme.foreground.opacity(0.16)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      switch notice {
      case .available:
        availableContent
          .transition(.opacity)
      case .restarting:
        restartingContent
          .transition(.opacity)
      case .failed(let message):
        failedContent(message)
          .transition(.opacity)
      }
    }
    .id(stateIdentity)
    .toastCard(borderColor: borderColor)
    .chromeAnimation(.spring(duration: 0.30, bounce: 0.06), value: notice)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ibudo-local-server-outdated-toast")
  }

  private var availableContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      header(title: "Local server outdated", titleColor: AppChromeStyle.primaryText)
      Text(
        "ibùdó was updated. Restarting ends active shells and reopens each pane in its directory."
      )
      .font(IbudoTheme.swiftUIFont(size: 11.5))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, 4)
      .padding(.bottom, 10)
      footer(
        note: "Safe to ignore until later",
        secondaryTitle: "Later",
        primaryTitle: "Restart"
      )
    }
    .frame(maxWidth: IbudoTheme.scaled(336))
  }

  private var restartingContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 7) {
        ProgressView()
          .controlSize(.mini)
        Text("Restarting server…")
          .font(IbudoTheme.swiftUIFont(size: 12.5, weight: .semibold))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)
      }
      Text("Replacing local server and reattaching panes.")
        .font(IbudoTheme.swiftUIFont(size: 11.5))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
        .padding(.top, 4)
        .padding(.bottom, 1)
    }
  }

  private func failedContent(_ message: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      header(title: "Restart failed", titleColor: IbudoTheme.error)
      Text(message)
        .font(IbudoTheme.swiftUIFont(size: 11.5))
        .foregroundStyle(IbudoTheme.error.opacity(0.85))
        .lineSpacing(2)
        .lineLimit(6)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 4)
        .padding(.bottom, 10)
      footer(
        note: nil,
        secondaryTitle: "Dismiss",
        primaryTitle: "Retry"
      )
    }
    .frame(maxWidth: IbudoTheme.scaled(336))
  }

  private func header(title: String, titleColor: Color) -> some View {
    HStack(spacing: 12) {
      Text(title)
        .font(IbudoTheme.swiftUIFont(size: 12.5, weight: .semibold))
        .foregroundStyle(titleColor)
        .lineLimit(1)
      Spacer(minLength: 8)
      Button(action: dismiss) {
        Image(systemName: "xmark")
          .font(IbudoTheme.iconFont(size: 10, weight: .medium))
          .foregroundStyle(
            isCloseHovered ? AppChromeStyle.primaryText : AppChromeStyle.tertiaryText
          )
          .frame(width: 20, height: 20)
          .background(
            RoundedRectangle(cornerRadius: 4)
              .fill(isCloseHovered ? IbudoTheme.foreground.opacity(0.08) : .clear)
          )
      }
      .buttonStyle(.plain)
      .onHover { isCloseHovered = $0 }
      .pointingHandCursor()
      .accessibilityLabel("Dismiss")
      .accessibilityIdentifier("ibudo-local-server-outdated-dismiss-close")
    }
  }

  private func footer(note: String?, secondaryTitle: String, primaryTitle: String) -> some View {
    HStack(spacing: 16) {
      if let note {
        Text(note)
          .font(IbudoTheme.swiftUIFont(size: 10.5))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(2)
      }
      Spacer(minLength: 0)
      HStack(spacing: 6) {
        Button(action: dismiss) {
          Text(secondaryTitle)
            .font(IbudoTheme.swiftUIFont(size: 11.5, weight: .medium))
            .foregroundStyle(
              isSecondaryHovered ? AppChromeStyle.primaryText : AppChromeStyle.secondaryText
            )
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: IbudoTheme.scaled(24))
            .background(
              RoundedRectangle(cornerRadius: 5)
                .fill(IbudoTheme.foreground.opacity(isSecondaryHovered ? 0.10 : 0.04))
            )
            .overlay(
              RoundedRectangle(cornerRadius: 5)
                .strokeBorder(IbudoTheme.foreground.opacity(0.13), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isSecondaryHovered = $0 }
        .pointingHandCursor()
        .accessibilityIdentifier("ibudo-local-server-outdated-later")

        ToastPrimaryButton(title: primaryTitle, action: restart)
          .accessibilityIdentifier("ibudo-local-server-outdated-restart")
      }
      .fixedSize()
    }
  }
}
