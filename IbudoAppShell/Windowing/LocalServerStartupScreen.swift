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

/// Compact non-blocking toast anchored to the bottom-right corner above the status bar.
/// Hosted in a borderless non-activating child panel so WindowServer occludes hover, tooltips,
/// and cursor changes on any controls sitting underneath it in the z-axis.
public struct LocalServerOutdatedToastOverlay: View {
  private let notice: LocalServerOutdatedNotice?
  private let restart: () -> Void
  private let dismiss: () -> Void

  public init(
    notice: LocalServerOutdatedNotice?,
    restart: @escaping () -> Void,
    dismiss: @escaping () -> Void
  ) {
    self.notice = notice
    self.restart = restart
    self.dismiss = dismiss
  }

  public var body: some View {
    // Sit above the docked status bar (28pt) or floating bottom-right cluster (40pt FAB + 12pt inset).
    let bottomClearance =
      BottomBarPreferences.shared.isFloating
      ? IbudoTheme.scaled(52)
      : AppChromeStyle.statusBarHeight
    LocalServerOutdatedToastWindowHost(
      notice: notice, bottomClearance: bottomClearance, restart: restart, dismiss: dismiss
    )
    .frame(width: 0, height: 0)
    .allowsHitTesting(false)
  }
}

@MainActor
@Observable
private final class LocalServerOutdatedToastModel {
  var notice: LocalServerOutdatedNotice?
  var restart: () -> Void = {}
  var dismiss: () -> Void = {}
}

private struct LocalServerOutdatedToastWindowContent: View {
  let model: LocalServerOutdatedToastModel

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
    ZStack(alignment: .bottomTrailing) {
      if let notice = model.notice {
        LocalServerOutdatedToastCard(
          notice: notice, restart: model.restart, dismiss: model.dismiss
        )
        .transition(cardTransition)
      }
    }
    .padding(.trailing, cornerInset)
    .padding(.bottom, cornerInset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    .chromeAnimation(.spring(duration: 0.30, bounce: 0.06), value: model.notice)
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

private struct LocalServerOutdatedToastWindowHost: NSViewRepresentable {
  let notice: LocalServerOutdatedNotice?
  let bottomClearance: CGFloat
  let restart: () -> Void
  let dismiss: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> AnchorView {
    let view = AnchorView(frame: .zero)
    view.onWindowChange = { [weak coordinator = context.coordinator] window in
      coordinator?.attach(to: window)
    }
    context.coordinator.update(
      notice: notice, bottomClearance: bottomClearance, restart: restart, dismiss: dismiss)
    return view
  }

  func updateNSView(_ nsView: AnchorView, context: Context) {
    context.coordinator.attach(to: nsView.window)
    context.coordinator.update(
      notice: notice, bottomClearance: bottomClearance, restart: restart, dismiss: dismiss)
  }

  static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
    nsView.onWindowChange = nil
    coordinator.teardown()
  }

  final class AnchorView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      onWindowChange?(window)
    }
  }

  @MainActor
  final class Coordinator {
    private let model = LocalServerOutdatedToastModel()
    private weak var parentWindow: NSWindow?
    private var panel: NonActivatingToastPanel?
    private var observers: [NSObjectProtocol] = []
    private var detachTask: Task<Void, Never>?
    private var desiredNotice: LocalServerOutdatedNotice?
    private var bottomClearance: CGFloat = 0

    func attach(to window: NSWindow?) {
      guard parentWindow !== window else {
        if window != nil, desiredNotice != nil { ensurePanelVisible() }
        return
      }
      detachPanelImmediately()
      parentWindow = window
      if window != nil, desiredNotice != nil {
        ensurePanelVisible()
      }
    }

    func update(
      notice: LocalServerOutdatedNotice?,
      bottomClearance: CGFloat,
      restart: @escaping () -> Void,
      dismiss: @escaping () -> Void
    ) {
      model.restart = restart
      model.dismiss = dismiss
      desiredNotice = notice
      self.bottomClearance = bottomClearance

      if let notice {
        detachTask?.cancel()
        detachTask = nil
        if parentWindow != nil {
          ensurePanelVisible()
        }
        if model.notice != notice {
          model.notice = notice
        }
      } else {
        if model.notice != nil {
          model.notice = nil
        }
        scheduleDetach()
      }
    }

    func teardown() {
      detachTask?.cancel()
      detachTask = nil
      desiredNotice = nil
      model.notice = nil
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
          rootView: LocalServerOutdatedToastWindowContent(model: model))
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = hostingView
        self.panel = created
        panel = created
      }

      syncPanelFrame(panel: panel, parentWindow: parentWindow)
      if panel.parent !== parentWindow {
        parentWindow.addChildWindow(panel, ordered: .above)
        installObservers(for: parentWindow)
      }
    }

    private func syncPanelFrame(panel: NonActivatingToastPanel, parentWindow: NSWindow) {
      let parentFrame = parentWindow.frame
      let width = min(IbudoTheme.scaled(440), parentFrame.width)
      let height = min(IbudoTheme.scaled(220), parentFrame.height)
      let clearance = min(bottomClearance, max(0, parentFrame.height - height))
      let frame = NSRect(
        x: parentFrame.maxX - width,
        y: parentFrame.minY + clearance,
        width: width,
        height: height
      )
      if panel.frame != frame {
        panel.setFrame(frame, display: true)
      }
    }

    private func installObservers(for parentWindow: NSWindow) {
      clearObservers()
      let resizeObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didResizeNotification, object: parentWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let panel = self.panel, let parent = self.parentWindow else { return }
          self.syncPanelFrame(panel: panel, parentWindow: parent)
        }
      }
      let closeObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: parentWindow, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.detachPanelImmediately()
        }
      }
      observers = [resizeObserver, closeObserver]
    }

    private func clearObservers() {
      observers.forEach(NotificationCenter.default.removeObserver)
      observers.removeAll()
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
        guard !Task.isCancelled, let self, self.desiredNotice == nil else { return }
        self.detachPanelImmediately()
      }
    }

    private func detachPanelImmediately() {
      clearObservers()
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

private struct LocalServerOutdatedToastCard: View {
  let notice: LocalServerOutdatedNotice
  let restart: () -> Void
  let dismiss: () -> Void

  @State private var isCloseHovered = false
  @State private var isSecondaryHovered = false
  @State private var isPrimaryHovered = false

  private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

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
    .padding(.horizontal, 13)
    .padding(.top, 11)
    .padding(.bottom, 10)
    .fixedSize(horizontal: true, vertical: true)
    .background(IbudoTheme.foreground.opacity(0.06), in: cardShape)
    .background(IbudoTheme.background.opacity(0.84), in: cardShape)
    .background(ToastBackdropBlurView().clipShape(cardShape))
    .overlay(cardShape.strokeBorder(borderColor, lineWidth: 1))
    .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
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
      .frame(idealWidth: IbudoTheme.scaled(336), maxWidth: IbudoTheme.scaled(336), alignment: .leading)
      .padding(.top, 4)
      .padding(.bottom, 10)
      footer(
        note: "Safe to ignore until later",
        secondaryTitle: "Later",
        primaryTitle: "Restart"
      )
    }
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
        .frame(idealWidth: IbudoTheme.scaled(336), maxWidth: IbudoTheme.scaled(336), alignment: .leading)
        .padding(.top, 4)
        .padding(.bottom, 10)
      footer(
        note: nil,
        secondaryTitle: "Dismiss",
        primaryTitle: "Retry"
      )
    }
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
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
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

        Button(action: restart) {
          Text(primaryTitle)
            .font(IbudoTheme.swiftUIFont(size: 11.5, weight: .semibold))
            .foregroundStyle(IbudoTheme.accent)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: IbudoTheme.scaled(24))
            .background(
              RoundedRectangle(cornerRadius: 5)
                .fill(IbudoTheme.accent.opacity(isPrimaryHovered ? 0.28 : 0.18))
            )
            .overlay(
              RoundedRectangle(cornerRadius: 5)
                .strokeBorder(IbudoTheme.accent.opacity(0.38), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isPrimaryHovered = $0 }
        .pointingHandCursor()
        .accessibilityIdentifier("ibudo-local-server-outdated-restart")
      }
      .fixedSize()
    }
  }
}
