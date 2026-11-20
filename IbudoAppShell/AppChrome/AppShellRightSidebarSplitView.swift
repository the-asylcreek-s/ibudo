import AppKit
import SwiftUI

@MainActor
final class AppShellRightSidebarSplitController {
  fileprivate weak var container: (any AppShellRightSidebarCollapsing)?

  var leadingContentOwnsKeyboardFocus: Bool {
    container?.leadingContentOwnsKeyboardFocus == true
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

  init(
    minimumSidebarWidth: CGFloat,
    idealSidebarWidth: CGFloat,
    maximumSidebarWidth: CGFloat,
    controller: AppShellRightSidebarSplitController,
    isSidebarPresented: Bool = true,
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
      isSidebarPresented: isSidebarPresented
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
      isSidebarPresented: isSidebarPresented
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
      guard dividerIndex == 0, let container, !container.isImmediatelyCollapsed else {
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
      guard dividerIndex == 0, let container, !container.isImmediatelyCollapsed else {
        return proposedMaximumPosition
      }

      let maximumPosition =
        splitView.bounds.width - container.minimumSidebarWidth - splitView.dividerThickness
      return max(0, min(proposedMaximumPosition, maximumPosition))
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
      view == splitView.arrangedSubviews.first
    }
  }

  final class SplitContainerView: NSView, AppShellRightSidebarCollapsing {
    let splitView = NSSplitView()
    private let leadingHost: NSHostingView<Leading>
    private let sidebarHost: NSHostingView<Sidebar>
    private var didApplyInitialDivider = false
    private var lastSidebarWidth: CGFloat?
    private(set) var isImmediatelyCollapsed = false
    var minimumSidebarWidth: CGFloat = 0
    var idealSidebarWidth: CGFloat = 0
    var maximumSidebarWidth: CGFloat = 0

    var leadingContentOwnsKeyboardFocus: Bool {
      guard let responder = window?.firstResponder else { return false }
      if let editor = responder as? NSTextView, editor.isFieldEditor,
        let control = editor.delegate as? NSView
      {
        return control.isDescendant(of: leadingHost)
      }
      return (responder as? NSView)?.isDescendant(of: leadingHost) == true
    }

    init(leading: Leading, sidebar: Sidebar) {
      self.leadingHost = NSHostingView(rootView: leading)
      self.sidebarHost = NSHostingView(rootView: sidebar)
      super.init(frame: .zero)

      splitView.isVertical = true
      splitView.dividerStyle = .thin
      splitView.translatesAutoresizingMaskIntoConstraints = false
      splitView.addArrangedSubview(leadingHost)
      splitView.addArrangedSubview(sidebarHost)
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
      isSidebarPresented: Bool = true
    ) {
      leadingHost.rootView = leading
      sidebarHost.rootView = sidebar
      self.minimumSidebarWidth = minimumSidebarWidth
      self.idealSidebarWidth = idealSidebarWidth
      self.maximumSidebarWidth = maximumSidebarWidth
      setSidebarPresented(isSidebarPresented)
      needsLayout = true
      applyInitialDividerIfPossible()
    }

    func collapseSidebar() -> Bool {
      guard !isImmediatelyCollapsed, bounds.width > 0 else { return false }
      setSidebarPresented(false)
      splitView.layoutSubtreeIfNeeded()
      splitView.needsDisplay = true
      splitView.displayIfNeeded()
      return true
    }

    func restoreSidebar() -> Bool {
      guard isImmediatelyCollapsed, bounds.width > 0 else { return false }
      setSidebarPresented(true)
      applyInitialDividerIfPossible()
      splitView.layoutSubtreeIfNeeded()
      splitView.needsDisplay = true
      splitView.displayIfNeeded()
      return true
    }

    private func setSidebarPresented(_ isPresented: Bool) {
      guard isImmediatelyCollapsed == isPresented else { return }
      isImmediatelyCollapsed = !isPresented
      if isPresented {
        splitView.addArrangedSubview(sidebarHost)
        splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        didApplyInitialDivider = false
      } else {
        // Tab switches hide and re-show the sidebar; keep the user's width for the re-show.
        if sidebarHost.frame.width > 0 {
          lastSidebarWidth = sidebarHost.frame.width
        }
        // A hidden arranged subview still leaves NSSplitView's divider attached.
        sidebarHost.removeFromSuperview()
      }
      splitView.adjustSubviews()
      needsLayout = true
    }

    override func layout() {
      super.layout()
      applyInitialDividerIfPossible()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      DispatchQueue.main.async { [weak self] in
        self?.applyInitialDividerIfPossible()
      }
    }

    private func applyInitialDividerIfPossible() {
      guard !didApplyInitialDivider, !isImmediatelyCollapsed, bounds.width > 0 else {
        return
      }

      let availableWidth = max(0, bounds.width - splitView.dividerThickness)
      let desiredWidth = min(availableWidth, clampedInitialSidebarWidth)
      let dividerPosition = max(0, bounds.width - desiredWidth - splitView.dividerThickness)
      splitView.setPosition(dividerPosition, ofDividerAt: 0)
      didApplyInitialDivider = true
    }

    private var clampedInitialSidebarWidth: CGFloat {
      min(maximumSidebarWidth, max(minimumSidebarWidth, lastSidebarWidth ?? idealSidebarWidth))
    }
  }
}
