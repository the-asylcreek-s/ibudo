import AppKit
import IbudoCommands
import IbudoCore
import Observation
import SwiftUI

/// Live copy of the `appearance.bottom_bar*` settings for the shell.
@MainActor
@Observable
public final class BottomBarPreferences {
  public static let shared = BottomBarPreferences()

  public private(set) var isFloating = false
  /// Sidebar button that stays beside the collapsed floating button; nil pins none.
  public private(set) var pinnedSidebar: PanelModeID? = .git
  /// Opacity of the side groups while the pointer is away from them.
  public private(set) var fadedOpacity = 0.2

  private init() {}

  public func apply(floating: Bool, pinnedSidebar: PanelModeID?, fadedOpacity: Double) {
    if isFloating != floating { isFloating = floating }
    if self.pinnedSidebar != pinnedSidebar { self.pinnedSidebar = pinnedSidebar }
    if self.fadedOpacity != fadedOpacity { self.fadedOpacity = fadedOpacity }
  }
}

@MainActor
private enum FloatingMetrics {
  static var item: CGFloat { IbudoTheme.scaled(32) }
  static var fab: CGFloat { IbudoTheme.scaled(40) }
  static var gap: CGFloat { IbudoTheme.scaled(6) }
  static var inset: CGFloat { IbudoTheme.scaled(12) }
  static let spring = Animation.spring(response: 0.42, dampingFraction: 0.72)
}

/// Glass controls floating over the panes, replacing `StatusBarView` when the bottom bar is floating.
struct FloatingBottomBar: View {
  let content: BottomBarContent

  @State private var switcherWidth: CGFloat = 160

  var body: some View {
    GeometryReader { proxy in
      HStack(alignment: .bottom, spacing: FloatingMetrics.gap) {
        if let workspaceNavigation = content.workspaceNavigation {
          FloatingWorkspaceCluster(
            navigation: workspaceNavigation,
            tabsWidth: tabsWidth(total: proxy.size.width),
            switcherWidth: $switcherWidth
          )
          .modifier(ProximityFade())
        }
        Spacer(minLength: 0)
        FloatingActionCluster(content: content, barWidth: proxy.size.width)
      }
      .padding(FloatingMetrics.inset)
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
    }
  }

  /// What is left for the tab pill once the switcher, `+` and the right-hand cluster are placed.
  private func tabsWidth(total: CGFloat) -> CGFloat {
    let fixed =
      FloatingMetrics.inset * 2 + switcherWidth + FloatingMetrics.item
      + FloatingMetrics.fab + FloatingMetrics.gap * 4
    return max(0, total - fixed)
  }
}

/// Fades a group of floating controls until the pointer comes near that group.
private struct ProximityFade: ViewModifier {
  @State private var isNear = true

  func body(content: Content) -> some View {
    content
      .faded(!isNear)
      .background(PointerProximityProbe { isNear = $0 })
  }
}

extension View {
  fileprivate func faded(_ isFaded: Bool) -> some View {
    opacity(isFaded ? BottomBarPreferences.shared.fadedOpacity : 1)
      .chromeAnimation(.easeInOut(duration: 0.25), value: isFaded)
  }
}

/// One local monitor serves every probe, so each pointer move is intercepted once however many
/// floating groups exist. Probes are held weakly; the monitor goes away with the last one.
@MainActor
private final class PointerProximityMonitor {
  static let shared = PointerProximityMonitor()

  private let probes = NSHashTable<PointerProximityProbe.ProbeView>.weakObjects()
  private var monitor: Any?

  func register(_ probe: PointerProximityProbe.ProbeView) {
    probes.add(probe)
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) {
      [weak self] event in
      self?.probes.allObjects.forEach { $0.handle(event) }
      return event
    }
  }

  func unregister(_ probe: PointerProximityProbe.ProbeView) {
    probes.remove(probe)
    guard probes.count == 0, let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
  }
}

/// Reports whether the pointer is within `reach` of this view's frame, without taking clicks.
/// Moves over other windows (popovers opened from the bar) keep the last answer.
private struct PointerProximityProbe: NSViewRepresentable {
  let onChange: (Bool) -> Void

  func makeNSView(context: Context) -> ProbeView { ProbeView() }

  func updateNSView(_ view: ProbeView, context: Context) {
    view.reach = IbudoTheme.scaled(56)
    view.onChange = onChange
  }

  static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.stop() }

  final class ProbeView: NSView {
    var reach: CGFloat = 120
    var onChange: (Bool) -> Void = { _ in }
    private var isNear = true

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard let window else { return }
      window.acceptsMouseMovedEvents = true
      PointerProximityMonitor.shared.register(self)
    }

    func stop() {
      PointerProximityMonitor.shared.unregister(self)
    }

    fileprivate func handle(_ event: NSEvent) {
      guard event.window === window else { return }
      let point = convert(event.locationInWindow, from: nil)
      let dx = max(bounds.minX - point.x, 0, point.x - bounds.maxX)
      let dy = max(bounds.minY - point.y, 0, point.y - bounds.maxY)
      let near = hypot(dx, dy) <= reach
      guard near != isNear else { return }
      isNear = near
      onChange(near)
    }
  }
}

// MARK: - Workspace switcher, tabs and new tab

private struct FloatingWorkspaceCluster: View {
  let navigation: StatusBarWorkspaceNavigationView
  let tabsWidth: CGFloat
  @Binding var switcherWidth: CGFloat
  @Namespace private var glass

  private var model: WorkspaceTabStripModel { navigation.workspaceTabStripModel }

  var body: some View {
    GlassEffectContainer(spacing: IbudoTheme.scaled(8)) {
      HStack(spacing: FloatingMetrics.gap) {
        WorkspaceSwitcherView(
          model: navigation.workspaceSwitcherModel,
          dispatchRemoteAction: navigation.dispatchRemoteWorkspaceAction,
          renameIntent: navigation.renameIntent,
          onMenuClosed: navigation.onSwitcherClosed,
          isCommandPaletteOpen: navigation.isCommandPaletteOpen,
          dispatchAction: navigation.dispatchWorkspaceAction
        )
        .frame(height: FloatingMetrics.item)
        .padding(.horizontal, IbudoTheme.scaled(2))
        .clipShape(Capsule())
        .glassEffect(.regular.interactive(), in: Capsule())
        .glassEffectID("switcher", in: glass)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { switcherWidth = $0 }

        FloatingTabPill(navigation: navigation, maxWidth: tabsWidth)
          .glassEffectID("tabs", in: glass)

        Button {
          _ = model.createTab(dispatch: navigation.dispatchWorkspaceTabAction)
        } label: {
          Image(systemName: "plus")
            .font(IbudoTheme.iconFont(size: 12, weight: .semibold))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .frame(width: FloatingMetrics.item, height: FloatingMetrics.item)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .glassEffectID("plus", in: glass)
        .help("New tab")
        .pointingHandCursor()
      }
    }
    .chromeAnimation(FloatingMetrics.spring, value: model)
  }
}

/// The docked tab strip (drag to reorder, right-click menu) in a glass capsule. Tabs that do not
/// fit collapse into a `+N` list; the selected tab always stays visible.
struct FloatingTabPill: View {
  let navigation: StatusBarWorkspaceNavigationView
  let maxWidth: CGFloat
  @State private var isOverflowPresented = false

  private var model: WorkspaceTabStripModel { navigation.workspaceTabStripModel }
  private static var overflowWidth: CGFloat { IbudoTheme.scaled(36) }
  private static var padding: CGFloat { (FloatingMetrics.item - AppChromeStyle.tabStripHeight) / 2 }

  private func width(_ tab: WorkspaceTabStripItem) -> CGFloat {
    AppChromeStyle.workspaceTabButtonWidth(index: tab.index, title: tab.title)
  }

  /// Leading tabs that fit `budget`, leaving room for the `+N` button while any tab is left out.
  /// The selected tab always shows, taking the last slot when it would not fit.
  static func visibleTabs(
    _ tabs: [WorkspaceTabStripItem], budget: CGFloat, overflowWidth: CGFloat,
    width: (WorkspaceTabStripItem) -> CGFloat
  ) -> [WorkspaceTabStripItem] {
    var visible: [WorkspaceTabStripItem] = []
    var used: CGFloat = 0
    for (offset, tab) in tabs.enumerated() {
      let reserve = offset < tabs.count - 1 ? overflowWidth : 0
      if used + width(tab) + reserve > budget { break }
      visible.append(tab)
      used += width(tab)
    }
    guard let selected = tabs.first(where: \.isSelected) else { return visible }
    if visible.isEmpty { return [selected] }
    if !visible.contains(where: \.isSelected) { visible[visible.count - 1] = selected }
    return visible
  }

  var body: some View {
    let visible = Self.visibleTabs(
      model.tabs, budget: maxWidth - Self.padding * 2, overflowWidth: Self.overflowWidth,
      width: width)
    let hiddenCount = model.tabs.count - visible.count
    HStack(spacing: 0) {
      WorkspaceTabDragStrip(
        model: WorkspaceTabStripModel(tabs: visible, selectedTabID: model.selectedTabID),
        dispatchAction: navigation.dispatchWorkspaceTabAction,
        onDragCancelled: {
          navigation.onDragCancelled(navigation.workspaceSwitcherModel.selectedWorkspaceID, $0)
        },
        floating: true,
        allTabIDs: model.tabs.map(\.id)
      )
      .id(navigation.workspaceGraphID)
      .frame(width: visible.reduce(0) { $0 + width($1) }, height: AppChromeStyle.tabStripHeight)
      .clipShape(Capsule())

      if hiddenCount > 0 {
        Button {
          isOverflowPresented.toggle()
        } label: {
          Text("+\(hiddenCount)")
            .font(AppChromeStyle.labelFont(size: 11))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .frame(width: Self.overflowWidth, height: AppChromeStyle.tabStripHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("\(hiddenCount) more tabs")
        .pointingHandCursor()
        .popover(isPresented: $isOverflowPresented, arrowEdge: .top) {
          FloatingTabList(model: model) { id in
            isOverflowPresented = false
            _ = model.selectTab(id, dispatch: navigation.dispatchWorkspaceTabAction)
          }
        }
      }
    }
    .padding(Self.padding)
    .glassEffect(.regular, in: Capsule())
  }
}

private struct FloatingTabList: View {
  let model: WorkspaceTabStripModel
  let select: (WorkspaceTabID) -> Void
  @State private var hovered: WorkspaceTabID?

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(model.tabs) { tab in
        Button {
          select(tab.id)
        } label: {
          HStack(spacing: 8) {
            Text("\(tab.index)").foregroundStyle(AppChromeStyle.tertiaryText)
            Text(tab.title)
            Spacer(minLength: 0)
          }
          .font(AppChromeStyle.labelFont(size: 12))
          .padding(.horizontal, 8)
          .frame(height: 24)
          .background(
            tab.isSelected || hovered == tab.id ? AppChromeStyle.selectedTabFill : .clear,
            in: RoundedRectangle(cornerRadius: 6)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? tab.id : (hovered == tab.id ? nil : hovered) }
        .pointingHandCursor()
      }
    }
    .padding(6)
    .frame(width: 220)
  }
}

// MARK: - Expanding action button

enum FloatingActionItem: Hashable {
  case sidebar(PanelModeID)
  case composer
  case bell

  /// Top to bottom; the last item sits next to the button. Collapsed, at most three break out:
  /// the bell while panes need attention or it has words to show, the composer while comments wait
  /// and it is closed, and the open sidebar (or the pinned one when none is open). Expanded, every
  /// control shows and the collapsed ones keep their order, with the other sidebars opening between
  /// them and the button.
  static func items(
    isExpanded: Bool, sidebars: [PanelModeID], pinnedSidebar: PanelModeID?,
    attentionCount: Int?, hasBellWords: Bool = false, hasComposer: Bool, commentCount: Int,
    isComposerVisible: Bool
  ) -> [FloatingActionItem] {
    let pinned = pinnedSidebar.flatMap { sidebars.contains($0) ? $0 : nil }
    var items: [FloatingActionItem] = []
    if let attentionCount, isExpanded || attentionCount > 0 || hasBellWords { items.append(.bell) }
    if hasComposer, isExpanded || (commentCount > 0 && !isComposerVisible) {
      items.append(.composer)
    }
    if isExpanded { items += sidebars.reversed().filter { $0 != pinned }.map(Self.sidebar) }
    if let pinned { items.append(.sidebar(pinned)) }
    return items
  }

  var glassID: String {
    switch self {
    case .sidebar(let id): "sidebar-\(id.rawValue)"
    case .composer: "composer"
    case .bell: "bell"
    }
  }
}

private struct FloatingActionCluster: View {
  let content: BottomBarContent
  let barWidth: CGFloat

  @Namespace private var glass
  @State private var isPinned = false
  @State private var isHovered = false
  @State private var hoverExit: Task<Void, Never>?
  @State private var isNear = true

  private var isExpanded: Bool { isPinned || isHovered }

  var body: some View {
    let inbox = content.paneAttention?.inbox()
    let words = inbox == nil ? nil : BellStore.shared.words
    let shown = FloatingActionItem.items(
      isExpanded: isExpanded, sidebars: content.modes.map(\.id),
      pinnedSidebar: content.activeMode?.id ?? BottomBarPreferences.shared.pinnedSidebar,
      attentionCount: inbox?.count, hasBellWords: words != nil,
      hasComposer: content.toggleComposer != nil,
      commentCount: content.sourceCommentCount, isComposerVisible: content.isComposerVisible)
    let isFaded = !isNear && words == nil
    // A failure or a question keeps the bell bright until it has been seen.
    let keepsBellBright = inbox?.keepsBellBright == true
    GlassEffectContainer(spacing: IbudoTheme.scaled(10)) {
      VStack(spacing: IbudoTheme.scaled(8)) {
        ForEach(shown, id: \.self) { item in
          view(for: item, inbox: inbox)
            .glassEffectID(item.glassID, in: glass)
            .anchorPreference(key: FloatingBadgeAnchors.self, value: .bounds) {
              [item.glassID: FloatingBadgeAnchor(badge: badge(for: item, inbox: inbox), bounds: $0)]
            }
        }
        Button {
          ChromeMotion.animate(FloatingMetrics.spring) { isPinned.toggle() }
        } label: {
          Image(systemName: isExpanded ? "chevron.down" : "circle.grid.2x2")
            .font(IbudoTheme.iconFont(size: 14, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(AppChromeStyle.selectedText)
            .frame(width: FloatingMetrics.fab, height: FloatingMetrics.fab)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .glassEffectID("fab", in: glass)
        .help(isExpanded ? "Collapse" : "Sidebars and inbox")
        .pointingHandCursor()
        // Only the button opens the stack; the items already out stay plain buttons.
        .onHover { inside in
          guard inside else { return }
          hoverExit?.cancel()
          if !isHovered { ChromeMotion.animate(FloatingMetrics.spring) { isHovered = true } }
        }
      }
    }
    .mask { FloatingFadeMask(isFaded: isFaded, keepsBellBright: keepsBellBright) }
    // Badges draw above the whole container: inside a button's glass they are clipped while it
    // animates, and beside it the container's glass covers them.
    .overlayPreferenceValue(FloatingBadgeAnchors.self) { anchors in
      GeometryReader { proxy in
        ForEach(anchors.keys.sorted(), id: \.self) { key in
          if let anchor = anchors[key] {
            let rect = proxy[anchor.bounds]
            Color.clear
              .frame(width: rect.width, height: rect.height)
              .overlay(alignment: .topTrailing) {
                FloatingBadge(count: anchor.badge.count, color: anchor.badge.color)
                  .faded(isFaded && !(key == FloatingActionItem.bell.glassID && keepsBellBright))
              }
              .position(x: rect.midX, y: rect.midY)
              // Leaves with its button; a fade here would outlive the glass morph.
              .transition(.identity)
          }
        }
        if let words, let bell = anchors[FloatingActionItem.bell.glassID] {
          FloatingBellWords(words: words, bell: proxy[bell.bounds], barWidth: barWidth)
            .transition(ChromeMotion.fade)
        }
      }
      .chromeAnimation(value: words)
    }
    .onHover(perform: clusterHover)
    .chromeAnimation(FloatingMetrics.spring, value: shown)
    .background(PointerProximityProbe { isNear = $0 })
  }

  private func badge(for item: FloatingActionItem, inbox: PaneAttentionInbox?) -> FloatingBadgeValue
  {
    switch item {
    case .bell: FloatingBadgeValue(count: inbox?.count ?? 0, color: IbudoTheme.error)
    case .composer: FloatingBadgeValue(count: content.sourceCommentCount, color: IbudoTheme.accent)
    case .sidebar: FloatingBadgeValue(count: 0, color: .clear)
    }
  }

  /// Once open, the stack stays open while the pointer is anywhere over it.
  private func clusterHover(_ inside: Bool) {
    hoverExit?.cancel()
    guard !inside, isHovered else { return }
    hoverExit = Task {
      try? await Task.sleep(for: .milliseconds(320))
      guard !Task.isCancelled else { return }
      ChromeMotion.animate(FloatingMetrics.spring) { isHovered = false }
    }
  }

  @ViewBuilder
  private func view(for item: FloatingActionItem, inbox: PaneAttentionInbox?) -> some View {
    switch item {
    case .bell:
      if let inbox, let paneAttention = content.paneAttention {
        PaneAttentionBellButton(
          inbox: inbox, reveal: paneAttention.reveal, floatingDiameter: FloatingMetrics.item)
      }
    case .composer:
      FloatingIconButton(
        symbol: "pencil.and.scribble", help: composerHelp, isOn: content.isComposerVisible
      ) { content.toggleComposer?() }
    case .sidebar(let id):
      if let mode = content.modes.first(where: { $0.id == id }) {
        FloatingIconButton(
          symbol: mode.symbolName, help: mode.label, isOn: content.activeMode?.id == id
        ) { content.selectMode(mode) }
        .accessibilityIdentifier("status-sidebar-\(id.rawValue)")
      }
    }
  }

  private var composerHelp: String {
    let action = content.isComposerVisible ? "Hide composer" : "Show composer"
    let count = content.sourceCommentCount
    return count == 0 ? action : "\(action) · \(count) comments"
  }
}

/// Fades the action buttons, except the bell when it has a failure or a question to show. A mask,
/// because glass in a container ignores the opacity of a single button. The bell is always the top
/// one.
private struct FloatingFadeMask: View {
  let isFaded: Bool
  let keepsBellBright: Bool
  /// Room for shadows and for glass on its way in or out.
  private static let bleed: CGFloat = 40

  var body: some View {
    VStack(spacing: 0) {
      Color.black
        .faded(isFaded && !keepsBellBright)
        .frame(height: FloatingMetrics.item + IbudoTheme.scaled(4) + Self.bleed)
      Color.black.faded(isFaded)
    }
    .padding(-Self.bleed)
  }
}

/// The ring around the bell and the words to its left. It sits above the glass like the badges, and
/// takes no space, so the buttons never move for it.
private struct FloatingBellWords: View {
  let words: BellStore.Words
  let bell: CGRect
  let barWidth: CGFloat
  @State private var hasBellArrived = false

  var body: some View {
    Color.clear
      .frame(width: bell.width, height: bell.height)
      .overlay {
        if words.level == .working {
          BellRing().padding(-2).opacity(hasBellArrived ? 1 : 0)
        }
      }
      .overlay(alignment: .trailing) {
        // A set width: the overlay would otherwise offer the words only the bell's.
        BellWordsBubble(words: words)
          .frame(
            width: min(BellWordsView.maxWidth, barWidth - IbudoTheme.scaled(72)),
            alignment: .trailing
          )
          .offset(x: -(bell.width + IbudoTheme.scaled(9)))
      }
      .position(x: bell.midX, y: bell.midY)
      .allowsHitTesting(false)
      .onAppear {
        // Like the badge, the ring waits for the bell's glass to arrive.
        ChromeMotion.animate(ChromeMotion.quick.delay(0.25)) { hasBellArrived = true }
      }
  }
}

private struct FloatingIconButton: View {
  let symbol: String
  let help: String
  var isOn = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
        .foregroundStyle(isOn ? Color.white : AppChromeStyle.selectedText)
        .frame(width: FloatingMetrics.item, height: FloatingMetrics.item)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .glassEffect(
      isOn ? .regular.tint(IbudoTheme.accent.opacity(0.75)).interactive() : .regular.interactive(),
      in: Circle()
    )
    .chromeAnimation(value: isOn)
    .help(help)
    .accessibilityLabel(help)
    .pointingHandCursor()
  }
}

private struct FloatingBadgeValue: Equatable {
  let count: Int
  let color: Color
}

private struct FloatingBadgeAnchor {
  let badge: FloatingBadgeValue
  let bounds: Anchor<CGRect>
}

private struct FloatingBadgeAnchors: PreferenceKey {
  static let defaultValue: [String: FloatingBadgeAnchor] = [:]

  static func reduce(
    value: inout [String: FloatingBadgeAnchor], nextValue: () -> [String: FloatingBadgeAnchor]
  ) {
    value.merge(nextValue()) { $1 }
  }
}

struct FloatingBadge: View {
  let count: Int
  var color: Color = IbudoTheme.error

  var body: some View {
    if count > 0 {
      Text("\(count)")
        .font(.system(size: 10, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 4)
        .frame(minWidth: 15, minHeight: 15)
        .background(color, in: Capsule())
        .contentTransition(.numericText())
        .chromeAnimation(value: count)
        .offset(x: 5, y: -4)
        .allowsHitTesting(false)
        .transition(Self.transition)
    }
  }

  /// The badge sits outside the glass, so its entrance waits for the button's glass to arrive.
  private static var transition: AnyTransition {
    guard !ChromeMotion.reducesMotion else { return .identity }
    let pop = AnyTransition.scale(scale: 0.5).combined(with: .opacity)
    return .asymmetric(
      insertion: pop.animation(ChromeMotion.quick.delay(0.3)),
      removal: pop.animation(ChromeMotion.quick))
  }
}
