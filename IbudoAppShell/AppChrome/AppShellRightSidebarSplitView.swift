import AppKit
import SwiftUI

struct AppShellRightSidebarSplitView<Leading: View, Sidebar: View>: NSViewRepresentable {
  private let leading: Leading
  private let sidebar: Sidebar
  private let minimumSidebarWidth: CGFloat
  private let idealSidebarWidth: CGFloat
  private let maximumSidebarWidth: CGFloat

  init(
    minimumSidebarWidth: CGFloat,
    idealSidebarWidth: CGFloat,
    maximumSidebarWidth: CGFloat,
    @ViewBuilder leading: () -> Leading,
    @ViewBuilder sidebar: () -> Sidebar
  ) {
    self.leading = leading()
    self.sidebar = sidebar()
    self.minimumSidebarWidth = minimumSidebarWidth
    self.idealSidebarWidth = idealSidebarWidth
    self.maximumSidebarWidth = maximumSidebarWidth
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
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
      maximumSidebarWidth: maximumSidebarWidth
    )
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
      maximumSidebarWidth: maximumSidebarWidth
    )
  }

  final class Coordinator: NSObject, NSSplitViewDelegate {
    weak var container: SplitContainerView?

    func splitView(
      _ splitView: NSSplitView,
      constrainMinCoordinate proposedMinimumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
      guard dividerIndex == 0, let container else {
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
      guard dividerIndex == 0, let container else {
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

  final class SplitContainerView: NSView {
    let splitView = NSSplitView()
    private let leadingHost: NSHostingView<Leading>
    private let sidebarHost: NSHostingView<Sidebar>
    private var didApplyInitialDivider = false
    var minimumSidebarWidth: CGFloat = 0
    var idealSidebarWidth: CGFloat = 0
    var maximumSidebarWidth: CGFloat = 0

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
      maximumSidebarWidth: CGFloat
    ) {
      leadingHost.rootView = leading
      sidebarHost.rootView = sidebar
      self.minimumSidebarWidth = minimumSidebarWidth
      self.idealSidebarWidth = idealSidebarWidth
      self.maximumSidebarWidth = maximumSidebarWidth
      needsLayout = true
      applyInitialDividerIfPossible()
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
      guard !didApplyInitialDivider, bounds.width > 0 else {
        return
      }

      let availableWidth = max(0, bounds.width - splitView.dividerThickness)
      let desiredWidth = min(availableWidth, clampedInitialSidebarWidth)
      let dividerPosition = max(0, bounds.width - desiredWidth - splitView.dividerThickness)
      splitView.setPosition(dividerPosition, ofDividerAt: 0)
      didApplyInitialDivider = true
    }

    private var clampedInitialSidebarWidth: CGFloat {
      min(maximumSidebarWidth, max(minimumSidebarWidth, idealSidebarWidth))
    }
  }
}
