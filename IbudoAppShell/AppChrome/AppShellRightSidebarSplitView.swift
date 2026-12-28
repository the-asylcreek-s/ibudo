import AppKit
import SwiftUI

@MainActor
final class AppShellRightSidebarSplitController {
  fileprivate weak var container: (any AppShellRightSidebarCollapsing)?

  var leadingContentOwnsKeyboardFocus: Bool {
    container?.leadingContentOwnsKeyboardFocus == true
  }

  var sidebarContentOwnsKeyboardFocus: Bool {
    container?.sidebarContentOwnsKeyboardFocus == true
  }

  @discardableResult
  func collapseSidebar() -> Bool {
    guard let container else { return false }
    return container.collapseSidebar()
  }

  @discardableResult
  func restoreSidebar() -> Bool {
    guard let container else { return false }
    return container.restoreSidebar()
  }
}

@MainActor
private protocol AppShellRightSidebarCollapsing: AnyObject {
  var leadingContentOwnsKeyboardFocus: Bool { get }
  var sidebarContentOwnsKeyboardFocus: Bool { get }
  func collapseSidebar() -> Bool
  func restoreSidebar() -> Bool
}

struct AppShellRightSidebarSplitView<Leading: View, Sidebar: View>: NSViewRepresentable {
  private let leading: Leading
  private let sidebar: Sidebar
  private let minimumSidebarWidth: CGFloat
  private let idealSidebarWidth: CGFloat
  private let maximumSidebarWidth: CGFloat
  private let controller: AppShellRightSidebarSplitController
  private let isSidebarPresented: Bool
  private let presentationScope: AnyHashable?

  /// Presentation changes animate only while `presentationScope` stays the same, so
  /// switching workspace tabs (which hides and re-shows the sidebar) stays instant.
  init(
    minimumSidebarWidth: CGFloat,
    idealSidebarWidth: CGFloat,
    maximumSidebarWidth: CGFloat,
    controller: AppShellRightSidebarSplitController,
    isSidebarPresented: Bool = true,
    presentationScope: AnyHashable? = nil,
    @ViewBuilder leading: () -> Leading,
    @ViewBuilder sidebar: () -> Sidebar
  ) {
    self.leading = leading()
    self.sidebar = sidebar()
    self.minimumSidebarWidth = minimumSidebarWidth
    self.idealSidebarWidth = idealSidebarWidth
    self.maximumSidebarWidth = maximumSidebarWidth
    self.controller = controller
    self.isSidebarPresented = isSidebarPresented
    self.presentationScope = presentationScope
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(controller: controller)
  }

  func makeNSView(context: Context) -> SplitContainerView {
    let view = SplitContainerView(leading: leading, sidebar: sidebar)
    context.coordinator.container = view
    view.splitView.delegate = context.coordinator
    view.configure(
      leading: leading,
      sidebar: sidebar,
      minimumSidebarWidth: minimumSidebarWidth,
      idealSidebarWidth: idealSidebarWidth,
      maximumSidebarWidth: maximumSidebarWidth,
      isSidebarPresented: isSidebarPresented,
      presentationScope: presentationScope
    )
    controller.container = view
    return view
  }

  func updateNSView(_ nsView: SplitContainerView, context: Context) {
    context.coordinator.container = nsView
    nsView.splitView.delegate = context.coordinator
    nsView.configure(
      leading: leading,
      sidebar: sidebar,
      minimumSidebarWidth: minimumSidebarWidth,
      idealSidebarWidth: idealSidebarWidth,
      maximumSidebarWidth: maximumSidebarWidth,
      isSidebarPresented: isSidebarPresented,
      presentationScope: presentationScope
    )
    controller.container = nsView
  }

  static func dismantleNSView(_ nsView: SplitContainerView, coordinator: Coordinator) {
    if coordinator.controller.container === nsView {
      coordinator.controller.container = nil
    }
  }

  final class Coordinator: NSObject, NSSplitViewDelegate {
    weak var container: SplitContainerView?
    let controller: AppShellRightSidebarSplitController

    init(controller: AppShellRightSidebarSplitController) {
      self.controller = controller
    }

    func splitView(
      _ splitView: NSSplitView,
      constrainMinCoordinate proposedMinimumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
      guard dividerIndex == 0, let container, !container.isImmediatelyCollapsed,
        !container.isAnimatingDivider
      else {
        return proposedMinimumPosition
      }

      let minimumPosition =
        splitView.bounds.width - container.maximumSidebarWidth - splitView.dividerThickness
      return max(0, max(proposedMinimumPosition, minimumPosition))
    }

    func splitView(
      _ splitView: NSSplitView,
      constrainMaxCoordinate proposedMaximumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
      guard dividerIndex == 0, let container, !container.isImmediatelyCollapsed,
        !container.isAnimatingDivider
      else {
        return proposedMaximumPosition
      }

      let maximumPosition =
        splitView.bounds.width - container.minimumSidebarWidth - splitView.dividerThickness
      return max(0, min(proposedMaximumPosition, maximumPosition))
    }

    /// Called for divider moves, never for window resizes.
    func splitView(
      _ splitView: NSSplitView,
      constrainSplitPosition proposedPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
      container?.dividerMoved(to: proposedPosition)
      return proposedPosition
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
      view == splitView.arrangedSubviews.first
    }
  }

  final class SplitContainerView: NSView, AppShellRightSidebarCollapsing {
    let splitView = NSSplitView()
    private let leadingHost: NSHostingView<Leading>
    let sidebarHost: NSHostingView<Sidebar>
    /// The split view's sidebar subview. It clips the host so the panel keeps its width while the
    /// divider slides, instead of squeezing its content.
    private let sidebarClip = SidebarClipView()
    private let dividerAnimator = SidebarDividerAnimator()
    private var didApplyInitialDivider = false
    /// The width the user dragged to. A narrow window may show less of it.
    private var draggedSidebarWidth: CGFloat?
    private var isPlacingDivider = false
    private(set) var isImmediatelyCollapsed = false
    private var presentationScope: AnyHashable?
    /// While sliding out, the panel keeps its last visible content; the hidden-state content
    /// waits here so the closing panel never flashes its empty placeholders.
    private var isSlidingOut = false
    private var deferredSidebar: Sidebar?
    var minimumSidebarWidth: CGFloat = 0
    var idealSidebarWidth: CGFloat = 0
    var maximumSidebarWidth: CGFloat = 0

    var isAnimatingDivider: Bool { dividerAnimator.isRunning }

    var leadingContentOwnsKeyboardFocus: Bool { ownsKeyboardFocus(leadingHost) }
    var sidebarContentOwnsKeyboardFocus: Bool { ownsKeyboardFocus(sidebarHost) }

    private func ownsKeyboardFocus(_ host: NSView) -> Bool {
      guard let responder = window?.firstResponder else { return false }
      if let editor = responder as? NSTextView, editor.isFieldEditor,
        let control = editor.delegate as? NSView
      {
        return control.isDescendant(of: host)
      }
      return (responder as? NSView)?.isDescendant(of: host) == true
    }

    init(leading: Leading, sidebar: Sidebar) {
      self.leadingHost = NSHostingView(rootView: leading)
      self.sidebarHost = PanelHostingView(rootView: sidebar)
      super.init(frame: .zero)

      sidebarClip.content = sidebarHost
      splitView.isVertical = true
      splitView.dividerStyle = .thin
      splitView.translatesAutoresizingMaskIntoConstraints = false
      splitView.addArrangedSubview(leadingHost)
      splitView.addArrangedSubview(sidebarClip)
      splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
      splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 1)

      addSubview(splitView)
      NSLayoutConstraint.activate([
        splitView.leadingAnchor.constraint(equalTo: leadingAnchor),
        splitView.trailingAnchor.constraint(equalTo: trailingAnchor),
        splitView.topAnchor.constraint(equalTo: topAnchor),
        splitView.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    func configure(
      leading: Leading,
      sidebar: Sidebar,
      minimumSidebarWidth: CGFloat,
      idealSidebarWidth: CGFloat,
      maximumSidebarWidth: CGFloat,
      isSidebarPresented: Bool = true,
      presentationScope: AnyHashable? = nil
    ) {
      leadingHost.rootView = leading
      // Only a change of the sizes or presentation needs a layout pass; content updates reach the
      // hosting views through their root views above and below.
      let sizesChanged =
        self.minimumSidebarWidth != minimumSidebarWidth
        || self.idealSidebarWidth != idealSidebarWidth
        || self.maximumSidebarWidth != maximumSidebarWidth
      let layoutInputsChanged = sizesChanged || isImmediatelyCollapsed == isSidebarPresented
      // A changed setting replaces any width the user dragged to.
      if self.idealSidebarWidth != idealSidebarWidth { draggedSidebarWidth = nil }
      if sizesChanged {
        didApplyInitialDivider = false
        if dividerAnimator.isRunning, !isSlidingOut {
          dividerAnimator.stop()
          sidebarClip.contentWidth = nil
        }
      }
      self.minimumSidebarWidth = minimumSidebarWidth
      self.idealSidebarWidth = idealSidebarWidth
      self.maximumSidebarWidth = maximumSidebarWidth
      let animated = presentationScope == self.presentationScope
      self.presentationScope = presentationScope
      setSidebarPresented(isSidebarPresented, animated: animated)
      if isSlidingOut {
        deferredSidebar = sidebar
      } else {
        sidebarHost.rootView = sidebar
      }
      // The new maximum can arrive before the new frame, so the divider waits for layout.
      if layoutInputsChanged { needsLayout = true }
    }

    func collapseSidebar() -> Bool {
      guard !isImmediatelyCollapsed, bounds.width > 0 else { return false }
      setSidebarPresented(false, animated: true)
      splitView.layoutSubtreeIfNeeded()
      splitView.needsDisplay = true
      splitView.displayIfNeeded()
      return true
    }

    func restoreSidebar() -> Bool {
      guard isImmediatelyCollapsed, bounds.width > 0 else { return false }
      setSidebarPresented(true, animated: true)
      applyInitialDividerIfPossible()
      splitView.layoutSubtreeIfNeeded()
      splitView.needsDisplay = true
      splitView.displayIfNeeded()
      return true
    }

    private func setSidebarPresented(_ isPresented: Bool, animated: Bool) {
      guard isImmediatelyCollapsed == isPresented else { return }
      isImmediatelyCollapsed = !isPresented
      let animates =
        animated && window?.isVisible == true && bounds.width > 0 && !ChromeMotion.reducesMotion
      // A presentation change mid-slide replaces that slide; its completion never runs.
      let wasSliding = dividerAnimator.isRunning
      dividerAnimator.stop()
      finishSlideOut()
      if isPresented {
        if sidebarClip.superview == nil {
          splitView.addArrangedSubview(sidebarClip)
          splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        }
        guard animates else {
          sidebarClip.contentWidth = nil
          didApplyInitialDivider = false
          splitView.adjustSubviews()
          needsLayout = true
          return
        }
        slideSidebarIn(fromCurrentPosition: wasSliding)
      } else {
        guard animates, sidebarClip.frame.width > 0 else {
          detachSidebar()
          return
        }
        slideSidebarOut()
      }
    }

    private var collapsedDividerPosition: CGFloat {
      bounds.width - splitView.dividerThickness
    }

    private var targetSidebarWidth: CGFloat {
      min(
        max(0, bounds.width - splitView.dividerThickness),
        clampedSidebarWidth(draggedSidebarWidth ?? idealSidebarWidth))
    }

    private func slideSidebarIn(fromCurrentPosition: Bool) {
      let width = targetSidebarWidth
      sidebarClip.contentWidth = width
      let start = fromCurrentPosition ? leadingHost.frame.width : collapsedDividerPosition
      if !fromCurrentPosition {
        splitView.adjustSubviews()
        placeDivider(at: start)
      }
      didApplyInitialDivider = true
      animateDivider(from: start, to: collapsedDividerPosition - width) { [weak self] in
        self?.sidebarClip.contentWidth = nil
      }
    }

    private func slideSidebarOut() {
      isSlidingOut = true
      sidebarClip.contentWidth = targetSidebarWidth
      animateDivider(from: leadingHost.frame.width, to: collapsedDividerPosition) {
        [weak self] in
        self?.detachSidebar()
      }
    }

    private func animateDivider(
      from start: CGFloat, to end: CGFloat, completion: @escaping () -> Void
    ) {
      dividerAnimator.start(in: self, duration: ChromeMotion.sidebarDuration) {
        [weak self] progress in
        guard let self else { return }
        let eased = 1 - pow(1 - progress, 3)
        self.placeDivider(at: start + (end - start) * eased)
        if progress >= 1 { completion() }
      }
    }

    /// A hidden arranged subview still leaves NSSplitView's divider attached, so remove it.
    private func finishSlideOut() {
      isSlidingOut = false
      if let deferredSidebar {
        sidebarHost.rootView = deferredSidebar
        self.deferredSidebar = nil
      }
    }

    private func detachSidebar() {
      finishSlideOut()
      sidebarClip.contentWidth = nil
      sidebarClip.removeFromSuperview()
      splitView.adjustSubviews()
      needsLayout = true
    }

    override func layout() {
      super.layout()
      applyInitialDividerIfPossible()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // An off-screen display link stops firing, so a slide cut short by leaving the window
      // would never finish; end it now.
      if window == nil, dividerAnimator.isRunning {
        dividerAnimator.stop()
        if isSlidingOut { detachSidebar() } else { sidebarClip.contentWidth = nil }
      }
      DispatchQueue.main.async { [weak self] in
        self?.applyInitialDividerIfPossible()
      }
    }

    private func applyInitialDividerIfPossible() {
      guard !didApplyInitialDivider, !isImmediatelyCollapsed, bounds.width > 0 else {
        return
      }

      placeDivider(at: collapsedDividerPosition - targetSidebarWidth)
      didApplyInitialDivider = true
    }

    private func placeDivider(at position: CGFloat) {
      isPlacingDivider = true
      splitView.setPosition(position, ofDividerAt: 0)
      isPlacingDivider = false
    }

    fileprivate func dividerMoved(to position: CGFloat) {
      guard !isPlacingDivider else { return }
      draggedSidebarWidth = clampedSidebarWidth(collapsedDividerPosition - position)
    }

    private func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
      min(maximumSidebarWidth, max(minimumSidebarWidth, width))
    }
  }
}

/// Holds the sidebar host at a fixed width, pinned to its leading edge, while the divider slides.
private final class SidebarClipView: NSView {
  var content: NSView? {
    didSet {
      oldValue?.removeFromSuperview()
      if let content { addSubview(content) }
      needsLayout = true
    }
  }
  /// Width the content keeps during a slide; nil makes it fill the clip.
  var contentWidth: CGFloat? {
    didSet { needsLayout = true }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    clipsToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    content?.frame = NSRect(
      x: 0, y: 0, width: max(bounds.width, contentWidth ?? 0), height: bounds.height)
  }
}

/// Drives a divider slide from the display link of the view it runs in.
@MainActor
private final class SidebarDividerAnimator: NSObject {
  private var link: CADisplayLink?
  private var startTime: CFTimeInterval = 0
  private var duration: CFTimeInterval = 0
  private var step: ((CGFloat) -> Void)?

  var isRunning: Bool { link != nil }

  func start(in view: NSView, duration: CFTimeInterval, step: @escaping (CGFloat) -> Void) {
    stop()
    self.duration = duration
    self.step = step
    startTime = CACurrentMediaTime()
    let link = view.displayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    self.link = link
    step(0)
  }

  func stop() {
    link?.invalidate()
    link = nil
    step = nil
  }

  @objc private func tick() {
    guard let step else { return stop() }
    let progress = CGFloat(min(1, (CACurrentMediaTime() - startTime) / duration))
    if progress >= 1 { stop() }
    step(progress)
  }
}

private final class PanelHostingView<Content: View>: NSHostingView<Content>, PanelKeyboardHost {}
