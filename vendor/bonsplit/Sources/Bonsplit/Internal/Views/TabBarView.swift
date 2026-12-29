import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct SelectedTabFramePreferenceKey: PreferenceKey {
  static let defaultValue: CGRect? = nil

  static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
    if let next = nextValue() {
      value = next
    }
  }
}

enum TabBarStyling {
  /// How far tab `index` slides while the tab at `source` is held over the gap before `target`,
  /// so the row shows the order a drop would produce.
  static func partingOffset(index: Int, source: Int, target: Int, width: CGFloat) -> CGFloat {
    if index > source && index < target { return -width }
    if index >= target && index < source { return width }
    return 0
  }

  /// Whether the pane sits above or below another one. Only those bars need a line under them; a
  /// full-height pane is already separated by the dividers beside it.
  static func isStacked(_ paneID: PaneID, in node: SplitNode) -> Bool {
    guard case .split(let split) = node else { return false }
    if split.orientation == .vertical { return true }
    return isStacked(paneID, in: split.first.findPane(paneID) != nil ? split.first : split.second)
  }

  static func separatorSegments(
    totalWidth: CGFloat,
    gap: ClosedRange<CGFloat>?
  ) -> (left: CGFloat, right: CGFloat) {
    let clampedTotal = max(0, totalWidth)
    guard let gap else {
      return (left: clampedTotal, right: 0)
    }

    let start = min(max(gap.lowerBound, 0), clampedTotal)
    let end = min(max(gap.upperBound, 0), clampedTotal)
    let normalizedStart = min(start, end)
    let normalizedEnd = max(start, end)
    let left = max(0, normalizedStart)
    let right = max(0, clampedTotal - normalizedEnd)
    return (left: left, right: right)
  }
}

struct TabContextMenuState {
  let isPinned: Bool
  let isUnread: Bool
  let isBrowser: Bool
  let isTerminal: Bool
  let hasCustomTitle: Bool
  let canCloseToLeft: Bool
  let canCloseToRight: Bool
  let canCloseOthers: Bool
  let canMoveToLeftPane: Bool
  let canMoveToRightPane: Bool
  let isZoomed: Bool
  let hasSplits: Bool
  let shortcuts: [TabContextAction: KeyboardShortcut]

  var canMarkAsUnread: Bool {
    !isUnread
  }

  var canMarkAsRead: Bool {
    isUnread
  }
}

/// Tab bar view with scrollable tabs, drag/drop support, and split buttons
struct TabBarView: View {
  let controller: BonsplitController
  private var splitViewController: SplitViewController { controller.internalController }

  @Bindable var pane: PaneState
  let isFocused: Bool
  var showSplitButtons: Bool = true

  @AppStorage("workspacePresentationMode") private var presentationMode = "standard"
  @AppStorage("debugFadeColorStyle") private var fadeColorStyle = 0
  @State private var isHoveringTabBar = false
  @State private var dropTargetIndex: Int?
  @State private var dropLifecycle: TabDropLifecycle = .idle
  @State private var scrollOffset: CGFloat = 0
  @State private var contentWidth: CGFloat = 0
  @State private var containerWidth: CGFloat = 0
  @State private var selectedTabFrameInBar: CGRect?
  /// Animated copy of the focus saturation so focus moving between panes fades the bar.
  @State private var animatedSaturation: Double?
  @Namespace private var selectionNamespace
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @StateObject private var controlKeyMonitor = TabControlShortcutKeyMonitor()

  private var isGrouped: Bool { appearance.tabStyle == .grouped }

  /// This pane's only tab: drawn without a pill.
  private var isSolo: Bool {
    isGrouped && appearance.soloPaneBlendsWithContent && pane.tabs.count == 1
  }

  private var showsBottomLine: Bool {
    splitViewController.zoomedPaneId == nil
      && TabBarStyling.isStacked(pane.id, in: splitViewController.rootNode)
  }

  private var tabRowHeight: CGFloat {
    appearance.scaled(isGrouped ? TabBarMetrics.groupedTabHeight : TabBarMetrics.tabHeight)
  }

  /// Room kept after the last classic tab. Grouped tabs fill the row and take end drops on the
  /// last tab's trailing edge instead (`groupedEndDropTarget`).
  private var endDropWidth: CGFloat {
    isGrouped ? 0 : appearance.scaled(30)
  }

  /// Grouped tabs share the row equally, down to a minimum that leaves room for a title and, when
  /// any tab has one, a badge; then the row scrolls. Classic tabs size to their titles.
  /// A solo tab keeps its title width and sits between two empty drag zones, so the bar still
  /// moves the window beside it.
  private func tabWidth(in width: CGFloat) -> CGFloat? {
    guard isGrouped, !isSolo else { return nil }
    let share = (width - endDropWidth) / CGFloat(max(1, pane.tabs.count))
    let hasBadge = pane.tabs.contains { $0.leadingBadge != nil }
    let minimum =
      TabBarMetrics.groupedTabMinWidth
      + (hasBadge ? TabBarMetrics.contentSpacing + TabBarMetrics.groupedBadgeMinWidth : 0)
    return max(appearance.scaled(minimum), floor(share))
  }

  /// Empty bar space: drags the window, opens a terminal tab on double-click and takes tab drops.
  private func emptySpaceZone(dropIndex: Int) -> some View {
    TabBarDragZoneView {
      guard splitViewController.isInteractive else { return false }
      controller.requestNewTab(kind: "terminal", inPane: pane.id)
      return true
    }
    .frame(height: tabRowHeight)
    .onDrop(
      of: [.tabTransfer],
      delegate: TabDropDelegate(
        targetIndex: dropIndex,
        pane: pane,
        bonsplitController: controller,
        controller: splitViewController,
        dropTargetIndex: $dropTargetIndex,
        dropLifecycle: $dropLifecycle
      ))
  }

  /// Where the tab being reordered within this grouped bar came from; nil for other drags.
  private var reorderSource: Int? {
    guard isGrouped, let dragged = splitViewController.draggingTab else { return nil }
    return pane.tabs.firstIndex { $0.id == dragged.id }
  }

  private func partingOffset(at index: Int, width: CGFloat?) -> CGFloat {
    guard let width, let source = reorderSource, let target = dropTargetIndex else { return 0 }
    return TabBarStyling.partingOffset(index: index, source: source, target: target, width: width)
  }

  private func isDraggedOutOfPlace(_ tab: TabItem) -> Bool {
    reorderSource != nil && dropTargetIndex != nil
      && splitViewController.draggingTab?.id == tab.id
  }

  private var canScrollLeft: Bool {
    scrollOffset > 1
  }

  private var canScrollRight: Bool {
    // contentWidth includes the drop zone after tabs.
    let tabsWidth = contentWidth - endDropWidth
    guard tabsWidth > containerWidth + 4 else { return false }
    return scrollOffset < tabsWidth - containerWidth
  }

  /// Whether this tab bar should show full saturation (focused or drag source)
  private var shouldShowFullSaturation: Bool {
    isFocused || splitViewController.dragSourcePaneId == pane.id
  }

  private var tabBarSaturation: Double {
    animatedSaturation ?? (shouldShowFullSaturation ? 1.0 : 0.0)
  }

  private var appearance: BonsplitConfiguration.Appearance {
    controller.configuration.appearance
  }

  private var showsControlShortcutHints: Bool {
    isFocused && controlKeyMonitor.isShortcutHintVisible
  }

  var body: some View {
    HStack(spacing: 0) {
      if appearance.tabBarLeadingInset > 0
        && controller.internalController.rootNode.allPaneIds.first == pane.id
      {
        TabBarDragZoneView { return false }
          .frame(width: appearance.tabBarLeadingInset)
      }
      // Scrollable tabs with fade overlays
      GeometryReader { containerGeo in
        // The grouped insets are applied inside this reader, so take them off its width.
        let rowWidth =
          containerGeo.size.width
          - (isGrouped ? 2 * appearance.scaled(TabBarMetrics.groupInset) : 0)
        let tabWidth = tabWidth(in: rowWidth)
        ScrollViewReader { proxy in
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: appearance.scaled(TabBarMetrics.tabSpacing)) {
              if isSolo { emptySpaceZone(dropIndex: 0).frame(maxWidth: .infinity) }
              ForEach(Array(pane.tabs.enumerated()), id: \.element.id) { index, tab in
                tabItem(for: tab, at: index, width: tabWidth, rowWidth: rowWidth)
                  .id(tab.id)
              }

              // Unified drop zone after the last tab.
              if isSolo {
                emptySpaceZone(dropIndex: pane.tabs.count).frame(maxWidth: .infinity)
              } else if !isGrouped {
                dropZoneAfterTabs
              }
            }
            .overlay(alignment: .trailing) {
              if isGrouped && splitViewController.draggingTab != nil {
                groupedEndDropTarget
              }
            }
            .animation(
              isGrouped ? .spring(response: 0.3, dampingFraction: 0.8) : nil, value: dropTargetIndex
            )
            .padding(.horizontal, appearance.scaled(TabBarMetrics.barPadding))
            .padding(.trailing, showSplitButtons ? appearance.scaled(114) : 0)
            .animation(nil, value: pane.tabs.map(\.id))
            // Grouped tabs, or a solo tab's drag zones, fill the row; never narrower than it, so a
            // row that fits can't be scrolled off its start, and a wider one scrolls.
            .frame(minWidth: isGrouped ? rowWidth : nil, alignment: .leading)
            .background(
              GeometryReader { contentGeo in
                Color.clear
                  .onChange(of: contentGeo.frame(in: .named("tabScroll"))) { _, newFrame in
                    scrollOffset = -newFrame.minX
                    contentWidth = newFrame.width
                  }
                  .onAppear {
                    let frame = contentGeo.frame(in: .named("tabScroll"))
                    scrollOffset = -frame.minX
                    contentWidth = frame.width
                  }
              }
            )
          }
          // When the tab strip is shorter than the visible area, allow dropping in the
          // empty trailing space without forcing tabs to stretch.
          .overlay(alignment: .trailing) {
            let trailing = max(0, rowWidth - contentWidth)
            if trailing >= 1 {
              emptySpaceZone(dropIndex: pane.tabs.count).frame(width: trailing)
            }
          }
          .coordinateSpace(name: "tabScroll")
          .onAppear {
            containerWidth = rowWidth
            if let tabId = pane.selectedTabId {
              proxy.scrollTo(tabId, anchor: .center)
            }
          }
          .onChange(of: rowWidth) { _, newWidth in
            containerWidth = newWidth
          }
          .onChange(of: pane.selectedTabId) { _, newTabId in
            if let tabId = newTabId {
              withTransaction(Transaction(animation: nil)) {
                proxy.scrollTo(tabId, anchor: .center)
              }
            }
          }
        }
        .frame(height: isGrouped ? tabRowHeight : appearance.scaled(TabBarMetrics.barHeight))
        .mask(combinedMask)
        .padding(.vertical, isGrouped ? appearance.scaled(TabBarMetrics.groupPadding) : 0)
        .padding(.horizontal, isGrouped ? appearance.scaled(TabBarMetrics.groupInset) : 0)
        // Buttons float on top. No backdrop color needed because
        // the mask hides scroll content and the tab bar's own
        // background shows through naturally.
        .overlay(alignment: .trailing) {
          if showSplitButtons {
            let shouldShow = presentationMode != "minimal" || isHoveringTabBar
            splitButtons
              .saturation(tabBarSaturation)
              .padding(.bottom, 1)
              .opacity(shouldShow ? 1 : 0)
              .allowsHitTesting(shouldShow)
              .animation(.easeInOut(duration: 0.14), value: shouldShow)
          }
        }
      }
    }
    .frame(height: appearance.scaled(TabBarMetrics.barHeight))
    // Switching between grouped (glass) and classic tabs morphs the row; the bar height is fixed.
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isGrouped)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isSolo)
    .coordinateSpace(name: "tabBar")
    .background(tabBarBackground)
    .background(
      TabBarDragAndHoverView(
        isMinimalMode: presentationMode == "minimal",
        onHoverChanged: { isHoveringTabBar = $0 }
      )
    )
    .background(
      TabBarHostWindowReader { window in
        controlKeyMonitor.setHostWindow(window)
      }
      .frame(width: 0, height: 0)
    )
    // Clear drop state when drag ends elsewhere (cancelled, dropped in another pane, etc.)
    .onChange(of: splitViewController.draggingTab) { _, newValue in
      #if DEBUG
        dlog(
          "tab.dragState pane=\(pane.id.id.uuidString.prefix(5)) "
            + "draggingTab=\(newValue != nil ? 1 : 0) "
            + "activeDragTab=\(splitViewController.activeDragTab != nil ? 1 : 0)"
        )
      #endif
      if newValue == nil {
        dropTargetIndex = nil
        dropLifecycle = .idle
      }
    }
    .onAppear {
      controlKeyMonitor.start()
    }
    .onChange(of: shouldShowFullSaturation) { _, isFull in
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
        animatedSaturation = isFull ? 1 : 0
      }
    }
    .onPreferenceChange(SelectedTabFramePreferenceKey.self) { frame in
      selectedTabFrameInBar = frame
    }
    .onDisappear {
      controlKeyMonitor.stop()
    }
  }

  // MARK: - Tab Item

  @ViewBuilder
  private func tabItem(for tab: TabItem, at index: Int, width: CGFloat?, rowWidth: CGFloat)
    -> some View
  {
    let showsZoomIndicator =
      splitViewController.zoomedPaneId == pane.id && pane.selectedTabId == tab.id
    TabItemView(
      tab: tab,
      isSelected: pane.selectedTabId == tab.id,
      showsZoomIndicator: showsZoomIndicator,
      appearance: appearance,
      saturation: tabBarSaturation,
      controlShortcutDigit: tabControlShortcutDigit(for: index, tabCount: pane.tabs.count),
      showsControlShortcutHint: showsControlShortcutHints,
      shortcutModifierSymbol: controlKeyMonitor.shortcutModifierSymbol,
      // Only a right click needs this, and it walks the pane and the split tree.
      contextMenuState: { contextMenuState(for: tab, at: index) },
      onSelect: {
        // Tab selection must be instant. Animating this transaction causes the pane
        // content (often swapped via opacity) to crossfade, which is undesirable for
        // terminal/browser surfaces.
        #if DEBUG
          dlog(
            "tab.select pane=\(pane.id.id.uuidString.prefix(5)) tab=\(tab.id.uuidString.prefix(5)) title=\"\(tab.title)\""
          )
        #endif
        guard controller.onTabSelectRequest?(TabID(id: tab.id), pane.id) ?? true else { return }
        withTransaction(Transaction(animation: nil)) {
          pane.selectTab(tab.id)
          controller.focusPane(pane.id)
        }
      },
      onClose: {
        guard !tab.isPinned else { return }
        // Close should be instant (no fade-out/removal animation).
        #if DEBUG
          dlog(
            "tab.close pane=\(pane.id.id.uuidString.prefix(5)) tab=\(tab.id.uuidString.prefix(5)) title=\"\(tab.title)\""
          )
        #endif
        guard controller.onTabCloseRequest?(TabID(id: tab.id), pane.id) ?? true else { return }
        withTransaction(Transaction(animation: nil)) {
          _ = controller.closeTab(TabID(id: tab.id), inPane: pane.id)
        }
      },
      onZoomToggle: {
        guard controller.onPaneZoomRequest?(pane.id) ?? true else { return }
        _ = splitViewController.togglePaneZoom(pane.id)
      },
      onContextAction: { action in
        controller.requestTabContextAction(action, for: TabID(id: tab.id), inPane: pane.id)
      },
      dragTransfer: TabTransferData(tab: tab, sourcePaneId: pane.id.id),
      onDragBegan: { beginTabDrag(tab) },
      onDragEnded: { endTabDrag() },
      badgePopover: { controller.leadingBadgePopover?(TabID(id: tab.id)) },
      width: width,
      isPaneFocused: isFocused,
      flushMaxWidth: isSolo ? rowWidth : nil,
      selectionNamespace: selectionNamespace
    )
    .offset(x: partingOffset(at: index, width: width))
    .opacity(isDraggedOutOfPlace(tab) ? 0 : 1)
    .background(
      GeometryReader { geometry in
        Color.clear.preference(
          key: SelectedTabFramePreferenceKey.self,
          value: pane.selectedTabId == tab.id
            ? geometry.frame(in: .named("tabBar"))
            : nil
        )
      }
    )
    .onDrop(
      of: [.tabTransfer],
      delegate: TabDropDelegate(
        targetIndex: index,
        pane: pane,
        bonsplitController: controller,
        controller: splitViewController,
        dropTargetIndex: $dropTargetIndex,
        dropLifecycle: $dropLifecycle
      )
    )
    .overlay(alignment: .leading) {
      // A reorder within a grouped bar parts the tabs instead.
      if dropTargetIndex == index && reorderSource == nil {
        dropIndicator
          .saturation(tabBarSaturation)
      }
    }
  }

  private func contextMenuState(for tab: TabItem, at index: Int) -> TabContextMenuState {
    let leftTabs = pane.tabs.prefix(index)
    let canCloseToLeft = leftTabs.contains(where: { !$0.isPinned })
    let canCloseToRight: Bool
    if (index + 1) < pane.tabs.count {
      canCloseToRight = pane.tabs.suffix(from: index + 1).contains(where: { !$0.isPinned })
    } else {
      canCloseToRight = false
    }
    let canCloseOthers = pane.tabs.enumerated().contains { itemIndex, item in
      itemIndex != index && !item.isPinned
    }
    return TabContextMenuState(
      isPinned: tab.isPinned,
      isUnread: tab.showsNotificationBadge,
      isBrowser: tab.kind == "browser",
      isTerminal: tab.kind == "terminal" || tab.kind == "sshTerminal",
      hasCustomTitle: tab.hasCustomTitle,
      canCloseToLeft: canCloseToLeft,
      canCloseToRight: canCloseToRight,
      canCloseOthers: canCloseOthers,
      canMoveToLeftPane: controller.adjacentPane(to: pane.id, direction: .left) != nil,
      canMoveToRightPane: controller.adjacentPane(to: pane.id, direction: .right) != nil,
      isZoomed: splitViewController.zoomedPaneId == pane.id,
      hasSplits: splitViewController.rootNode.allPaneIds.count > 1,
      shortcuts: controller.contextMenuShortcuts
    )
  }

  // MARK: - Tab Drag State

  /// Called by the tab's `TabDragHandle` when its `NSDraggingSession` starts.
  private func beginTabDrag(_ tab: TabItem) {
    #if DEBUG
      dlog(
        "tab.dragStart pane=\(pane.id.id.uuidString.prefix(5)) tab=\(tab.id.uuidString.prefix(5)) title=\"\(tab.title)\""
      )
    #endif
    // Clear any stale drop indicator from previous incomplete drag
    dropTargetIndex = nil
    dropLifecycle = .idle

    // Set drag source for visual feedback (observable) and drop delegates (non-observable).
    splitViewController.dragGeneration += 1
    splitViewController.draggingTab = tab
    splitViewController.dragSourcePaneId = pane.id
    splitViewController.activeDragTab = tab
    splitViewController.activeDragSourcePaneId = pane.id
  }

  /// Called when the drag session ends, whether it dropped, was cancelled, or landed nowhere.
  /// A successful drop has already cleared this state; clearing again is harmless.
  private func endTabDrag() {
    #if DEBUG
      dlog("tab.dragEnd pane=\(pane.id.id.uuidString.prefix(5))")
    #endif
    splitViewController.draggingTab = nil
    splitViewController.dragSourcePaneId = nil
    splitViewController.activeDragTab = nil
    splitViewController.activeDragSourcePaneId = nil
    dropTargetIndex = nil
    dropLifecycle = .idle
  }

  private func tabControlShortcutDigit(for index: Int, tabCount: Int) -> Int? {
    for digit in 1...9 {
      if tabIndexForControlShortcutDigit(digit, tabCount: tabCount) == index {
        return digit
      }
    }
    return nil
  }

  private func tabIndexForControlShortcutDigit(_ digit: Int, tabCount: Int) -> Int? {
    guard tabCount > 0, digit >= 1, digit <= 9 else { return nil }
    if digit == 9 {
      return tabCount - 1
    }
    let index = digit - 1
    return index < tabCount ? index : nil
  }

  // MARK: - Drop Zone at End

  @ViewBuilder
  private var dropZoneAfterTabs: some View {
    TabBarDragZoneView {
      guard splitViewController.isInteractive else { return false }
      controller.requestNewTab(kind: "terminal", inPane: pane.id)
      return true
    }
    .frame(width: endDropWidth, height: tabRowHeight)
    .onDrop(of: [.tabTransfer], delegate: endDropDelegate)
    .overlay(alignment: .leading) {
      if dropTargetIndex == pane.tabs.count {
        dropIndicator
          .saturation(tabBarSaturation)
      }
    }
  }

  /// Exists only during a drag, so the grouped row keeps its full width the rest of the time.
  private var groupedEndDropTarget: some View {
    Color.clear
      .contentShape(Rectangle())
      .frame(width: appearance.scaled(TabBarMetrics.groupEndDropWidth), height: tabRowHeight)
      .onDrop(of: [.tabTransfer], delegate: endDropDelegate)
      .overlay(alignment: .trailing) {
        // A reorder within the bar parts the tabs instead.
        if dropTargetIndex == pane.tabs.count && reorderSource == nil {
          dropIndicator
            .saturation(tabBarSaturation)
        }
      }
  }

  private var endDropDelegate: TabDropDelegate {
    TabDropDelegate(
      targetIndex: pane.tabs.count,
      pane: pane,
      bonsplitController: controller,
      controller: splitViewController,
      dropTargetIndex: $dropTargetIndex,
      dropLifecycle: $dropLifecycle
    )
  }

  // MARK: - Drop Indicator

  @ViewBuilder
  private var dropIndicator: some View {
    Capsule()
      .fill(TabBarColors.dropIndicator(for: appearance))
      .frame(
        width: TabBarMetrics.dropIndicatorWidth,
        height: appearance.scaled(TabBarMetrics.dropIndicatorHeight)
      )
      .offset(x: -1)
  }

  // MARK: - Split Buttons

  @ViewBuilder
  private var splitButtons: some View {
    let tooltips = controller.configuration.appearance.splitButtonTooltips
    HStack(spacing: 4) {
      Button {
        controller.requestNewTab(kind: "terminal", inPane: pane.id)
      } label: {
        Image(systemName: "terminal")
          .font(.system(size: 12 * appearance.iconScale))
      }
      .buttonStyle(SplitActionButtonStyle(appearance: appearance))
      .safeHelp(tooltips.newTerminal)

      Button {
        controller.requestNewTab(kind: "browser", inPane: pane.id)
      } label: {
        Image(systemName: "globe")
          .font(.system(size: 12 * appearance.iconScale))
      }
      .buttonStyle(SplitActionButtonStyle(appearance: appearance))
      .safeHelp(tooltips.newBrowser)

      Button {
        // 120fps animation handled by SplitAnimator
        controller.splitPane(pane.id, orientation: .horizontal)
      } label: {
        Image(systemName: "square.split.2x1")
          .font(.system(size: 12 * appearance.iconScale))
      }
      .buttonStyle(SplitActionButtonStyle(appearance: appearance))
      .safeHelp(tooltips.splitRight)

      Button {
        // 120fps animation handled by SplitAnimator
        controller.splitPane(pane.id, orientation: .vertical)
      } label: {
        Image(systemName: "square.split.1x2")
          .font(.system(size: 12 * appearance.iconScale))
      }
      .buttonStyle(SplitActionButtonStyle(appearance: appearance))
      .safeHelp(tooltips.splitDown)
    }
    .padding(.leading, 6)
    .padding(.trailing, 8)
  }

  // MARK: - Combined Mask (scroll fades + button area)

  @ViewBuilder
  private var combinedMask: some View {
    let fadeWidth: CGFloat = 24
    let shouldShowButtons = showSplitButtons && (presentationMode != "minimal" || isHoveringTabBar)
    let buttonClearWidth: CGFloat = shouldShowButtons ? 90 : 0

    HStack(spacing: 0) {
      // Left scroll fade
      LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
        .frame(width: canScrollLeft ? fadeWidth : 0)

      // Visible content area
      Rectangle().fill(Color.black)

      // Right: either scroll fade or button area fade
      LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
        .frame(width: canScrollRight || shouldShowButtons ? fadeWidth : 0)

      // Button clear area (content hidden here)
      if shouldShowButtons {
        Color.clear.frame(width: buttonClearWidth)
      }
    }
    .animation(.easeInOut(duration: 0.14), value: shouldShowButtons)
  }

  // MARK: - Fade Overlays

  /// Mask that fades scroll content at the edges instead of overlaying
  /// a colored gradient. The mask uses black (visible) → clear (hidden),
  /// so the tab bar background shows through naturally with no compositing.
  @ViewBuilder
  private var fadeOverlays: some View {
    let fadeWidth: CGFloat = 24
    HStack(spacing: 0) {
      LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
        .frame(width: canScrollLeft ? fadeWidth : 0)

      Rectangle().fill(Color.black)

      LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
        .frame(width: canScrollRight ? fadeWidth : 0)
    }
  }

  // MARK: - Background

  @ViewBuilder
  private var tabBarBackground: some View {
    let barFill =
      isFocused
      ? TabBarColors.barBackground(for: appearance)
      : TabBarColors.barBackground(for: appearance).opacity(0.95)

    Rectangle()
      .fill(barFill)
      .overlay(alignment: .bottom) {
        if !isGrouped {
          GeometryReader { geometry in
            let separator = TabBarColors.separator(for: appearance)
            let gapRange: ClosedRange<CGFloat>? = selectedTabFrameInBar.map { frame in
              frame.minX...frame.maxX
            }
            let segments = TabBarStyling.separatorSegments(
              totalWidth: geometry.size.width,
              gap: gapRange
            )

            HStack(spacing: 0) {
              Rectangle()
                .fill(separator)
                .frame(width: segments.left, height: 1)
              Spacer(minLength: 0)
              Rectangle()
                .fill(separator)
                .frame(width: segments.right, height: 1)
            }
          }
          .frame(height: 1)
        } else if showsBottomLine {
          Rectangle()
            .fill(TabBarColors.separator(for: appearance))
            .frame(height: 1)
        }
      }
  }
}

private struct SplitActionButtonStyle: ButtonStyle {
  let appearance: BonsplitConfiguration.Appearance

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(
        TabBarColors.splitActionIcon(for: appearance, isPressed: configuration.isPressed)
      )
      .background(
        splitButtonBackdrop
      )
  }

  @ViewBuilder
  private var splitButtonBackdrop: some View {
    if appearance.chromeColors.splitButtonBackdropHex != nil {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(TabBarColors.splitButtonBackdrop(for: appearance))
    }
  }
}

/// Background view that provides window-drag-from-empty-space in minimal mode
/// and hover tracking via NSTrackingArea (replacing .contentShape + .onHover).
/// As a .background(), AppKit routes clicks to tabs/buttons in front first;
/// this view only receives hits in truly empty space.
private struct TabBarDragAndHoverView: NSViewRepresentable {
  let isMinimalMode: Bool
  let onHoverChanged: (Bool) -> Void

  func makeNSView(context: Context) -> TabBarBackgroundNSView {
    let view = TabBarBackgroundNSView()
    view.isMinimalMode = isMinimalMode
    view.onHoverChanged = onHoverChanged
    return view
  }

  func updateNSView(_ nsView: TabBarBackgroundNSView, context: Context) {
    nsView.isMinimalMode = isMinimalMode
    nsView.onHoverChanged = onHoverChanged
  }

  final class TabBarBackgroundNSView: NSView {
    var isMinimalMode = false
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let existing = hoverTrackingArea {
        removeTrackingArea(existing)
      }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeInActiveApp],
        owner: self
      )
      addTrackingArea(area)
      hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
      onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
      onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
      guard let window, isMinimalMode || window.isTitlebarRow(event) else {
        super.mouseDown(with: event)
        return
      }
      if event.clickCount >= 2 {
        window.performTitlebarDoubleClickAction()
        return
      }
      let wasMovable = window.isMovable
      window.isMovable = true
      window.performDrag(with: event)
      window.isMovable = wasMovable
    }
  }
}

extension NSWindow {
  /// Whether the event landed in the titlebar row, above the content layout area.
  ///
  /// Tabs own their presses through `TabDragHandle`, so empty tab-bar space in that row has to
  /// start the window drag itself.
  fileprivate func isTitlebarRow(_ event: NSEvent) -> Bool {
    event.locationInWindow.y > contentLayoutRect.maxY
  }

  /// Applies the system "double-click a window's title bar" setting.
  fileprivate func performTitlebarDoubleClickAction() {
    let action =
      UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[
        "AppleActionOnDoubleClick"] as? String
    switch action {
    case "Minimize": miniaturize(nil)
    case "None": break
    default: zoom(nil)
    }
  }
}

private struct TabBarDragZoneView: NSViewRepresentable {
  let onDoubleClick: () -> Bool

  func makeNSView(context: Context) -> DragNSView {
    let view = DragNSView()
    view.onDoubleClick = onDoubleClick
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.clear.cgColor
    return view
  }

  func updateNSView(_ nsView: DragNSView, context: Context) {
    nsView.onDoubleClick = onDoubleClick
  }

  final class DragNSView: NSView {
    var onDoubleClick: (() -> Bool)?

    override var mouseDownCanMoveWindow: Bool {
      return UserDefaults.standard.string(forKey: "workspacePresentationMode") == "minimal"
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      return bounds.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
      guard let window = self.window else {
        super.mouseDown(with: event)
        return
      }

      if event.clickCount >= 2 {
        if UserDefaults.standard.string(forKey: "workspacePresentationMode") == "minimal"
          || window.isTitlebarRow(event)
        {
          window.performTitlebarDoubleClickAction()
          return
        } else {
          if onDoubleClick?() == true {
            return
          }
        }
      }

      if UserDefaults.standard.string(forKey: "workspacePresentationMode") == "minimal"
        || window.isTitlebarRow(event)
      {
        let wasMovable = window.isMovable
        window.isMovable = true
        window.performDrag(with: event)
        window.isMovable = wasMovable
      } else {
        super.mouseDown(with: event)
      }
    }
  }
}

private struct TabControlShortcutStoredShortcut: Decodable {
  let key: String
  let command: Bool
  let shift: Bool
  let option: Bool
  let control: Bool

  init(
    key: String,
    command: Bool,
    shift: Bool,
    option: Bool,
    control: Bool
  ) {
    self.key = key
    self.command = command
    self.shift = shift
    self.option = option
    self.control = control
  }

  var modifierFlags: NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if command { flags.insert(.command) }
    if shift { flags.insert(.shift) }
    if option { flags.insert(.option) }
    if control { flags.insert(.control) }
    return flags
  }

  var modifierSymbol: String {
    var parts: [String] = []
    if control { parts.append("⌃") }
    if option { parts.append("⌥") }
    if shift { parts.append("⇧") }
    if command { parts.append("⌘") }
    return parts.joined()
  }
}

private enum TabControlShortcutSettings {
  static let surfaceByNumberKey = "shortcut.selectSurfaceByNumber"
  static let defaultShortcut = TabControlShortcutStoredShortcut(
    key: "1",
    command: false,
    shift: false,
    option: false,
    control: true
  )

  static func surfaceByNumberShortcut(defaults: UserDefaults = .standard)
    -> TabControlShortcutStoredShortcut
  {
    guard let data = defaults.data(forKey: surfaceByNumberKey),
      let shortcut = try? JSONDecoder().decode(TabControlShortcutStoredShortcut.self, from: data)
    else {
      return defaultShortcut
    }
    return shortcut
  }
}

struct TabControlShortcutModifier: Equatable {
  let modifierFlags: NSEvent.ModifierFlags
  let symbol: String
}

enum TabControlShortcutHintPolicy {
  static let intentionalHoldDelay: TimeInterval = 0.30
  static let showHintsOnCommandHoldKey = "shortcutHintShowOnCommandHold"
  static let defaultShowHintsOnCommandHold = true

  static func showHintsOnCommandHoldEnabled(defaults: UserDefaults = .standard) -> Bool {
    guard defaults.object(forKey: showHintsOnCommandHoldKey) != nil else {
      return defaultShowHintsOnCommandHold
    }
    return defaults.bool(forKey: showHintsOnCommandHoldKey)
  }

  static func hintModifier(
    for modifierFlags: NSEvent.ModifierFlags,
    defaults: UserDefaults = .standard
  ) -> TabControlShortcutModifier? {
    guard showHintsOnCommandHoldEnabled(defaults: defaults) else { return nil }
    let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.numericPad, .function, .capsLock])
    let shortcut = TabControlShortcutSettings.surfaceByNumberShortcut(defaults: defaults)
    guard flags == shortcut.modifierFlags else { return nil }
    return TabControlShortcutModifier(
      modifierFlags: shortcut.modifierFlags,
      symbol: shortcut.modifierSymbol
    )
  }

  static func isCurrentWindow(
    hostWindowNumber: Int?,
    hostWindowIsKey: Bool,
    eventWindowNumber: Int?,
    keyWindowNumber: Int?
  ) -> Bool {
    guard let hostWindowNumber, hostWindowIsKey else { return false }
    if let eventWindowNumber {
      return eventWindowNumber == hostWindowNumber
    }
    return keyWindowNumber == hostWindowNumber
  }

  static func shouldShowHints(
    for modifierFlags: NSEvent.ModifierFlags,
    hostWindowNumber: Int?,
    hostWindowIsKey: Bool,
    eventWindowNumber: Int?,
    keyWindowNumber: Int?,
    defaults: UserDefaults = .standard
  ) -> Bool {
    hintModifier(for: modifierFlags, defaults: defaults) != nil
      && isCurrentWindow(
        hostWindowNumber: hostWindowNumber,
        hostWindowIsKey: hostWindowIsKey,
        eventWindowNumber: eventWindowNumber,
        keyWindowNumber: keyWindowNumber
      )
  }
}

private struct TabBarHostWindowReader: NSViewRepresentable {
  let onResolve: (NSWindow?) -> Void

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async { [weak view] in
      onResolve(view?.window)
    }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async { [weak nsView] in
      onResolve(nsView?.window)
    }
  }
}

@MainActor
private final class TabControlShortcutKeyMonitor: ObservableObject {
  @Published private(set) var isShortcutHintVisible = false
  @Published private(set) var shortcutModifierSymbol = "⌃"

  private weak var hostWindow: NSWindow?
  private var hostWindowDidBecomeKeyObserver: NSObjectProtocol?
  private var hostWindowDidResignKeyObserver: NSObjectProtocol?
  private var flagsMonitor: Any?
  private var keyDownMonitor: Any?
  private var resignObserver: NSObjectProtocol?
  private var pendingShowWorkItem: DispatchWorkItem?
  private var pendingModifier: TabControlShortcutModifier?

  func setHostWindow(_ window: NSWindow?) {
    guard hostWindow !== window else { return }
    removeHostWindowObservers()
    hostWindow = window
    guard let window else {
      cancelPendingHintShow(resetVisible: true)
      return
    }

    hostWindowDidBecomeKeyObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeKeyNotification,
      object: window,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.update(from: NSEvent.modifierFlags, eventWindow: nil)
      }
    }

    hostWindowDidResignKeyObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification,
      object: window,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.cancelPendingHintShow(resetVisible: true)
      }
    }

    update(from: NSEvent.modifierFlags, eventWindow: nil)
  }

  func start() {
    guard flagsMonitor == nil else {
      update(from: NSEvent.modifierFlags, eventWindow: nil)
      return
    }

    flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      self?.update(from: event.modifierFlags, eventWindow: event.window)
      return event
    }

    keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard self?.isCurrentWindow(eventWindow: event.window) == true else { return event }
      self?.cancelPendingHintShow(resetVisible: true)
      return event
    }

    resignObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.cancelPendingHintShow(resetVisible: true)
      }
    }

    update(from: NSEvent.modifierFlags, eventWindow: nil)
  }

  func stop() {
    if let flagsMonitor {
      NSEvent.removeMonitor(flagsMonitor)
      self.flagsMonitor = nil
    }
    if let keyDownMonitor {
      NSEvent.removeMonitor(keyDownMonitor)
      self.keyDownMonitor = nil
    }
    if let resignObserver {
      NotificationCenter.default.removeObserver(resignObserver)
      self.resignObserver = nil
    }
    removeHostWindowObservers()
    cancelPendingHintShow(resetVisible: true)
  }

  private func isCurrentWindow(eventWindow: NSWindow?) -> Bool {
    TabControlShortcutHintPolicy.isCurrentWindow(
      hostWindowNumber: hostWindow?.windowNumber,
      hostWindowIsKey: hostWindow?.isKeyWindow ?? false,
      eventWindowNumber: eventWindow?.windowNumber,
      keyWindowNumber: NSApp.keyWindow?.windowNumber
    )
  }

  private func update(from modifierFlags: NSEvent.ModifierFlags, eventWindow: NSWindow?) {
    guard
      TabControlShortcutHintPolicy.shouldShowHints(
        for: modifierFlags,
        hostWindowNumber: hostWindow?.windowNumber,
        hostWindowIsKey: hostWindow?.isKeyWindow ?? false,
        eventWindowNumber: eventWindow?.windowNumber,
        keyWindowNumber: NSApp.keyWindow?.windowNumber
      )
    else {
      cancelPendingHintShow(resetVisible: true)
      return
    }

    guard let modifier = TabControlShortcutHintPolicy.hintModifier(for: modifierFlags) else {
      cancelPendingHintShow(resetVisible: true)
      return
    }

    if isShortcutHintVisible {
      shortcutModifierSymbol = modifier.symbol
      return
    }

    queueHintShow(for: modifier)
  }

  private func queueHintShow(for modifier: TabControlShortcutModifier) {
    if pendingModifier == modifier, pendingShowWorkItem != nil {
      return
    }

    pendingShowWorkItem?.cancel()

    let workItem = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingShowWorkItem = nil
      self.pendingModifier = nil
      guard
        TabControlShortcutHintPolicy.shouldShowHints(
          for: NSEvent.modifierFlags,
          hostWindowNumber: self.hostWindow?.windowNumber,
          hostWindowIsKey: self.hostWindow?.isKeyWindow ?? false,
          eventWindowNumber: nil,
          keyWindowNumber: NSApp.keyWindow?.windowNumber
        )
      else { return }
      guard
        let currentModifier = TabControlShortcutHintPolicy.hintModifier(for: NSEvent.modifierFlags)
      else { return }
      self.shortcutModifierSymbol = currentModifier.symbol
      withAnimation(.easeInOut(duration: 0.14)) {
        self.isShortcutHintVisible = true
      }
    }

    pendingModifier = modifier
    pendingShowWorkItem = workItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + TabControlShortcutHintPolicy.intentionalHoldDelay, execute: workItem)
  }

  private func cancelPendingHintShow(resetVisible: Bool) {
    pendingShowWorkItem?.cancel()
    pendingShowWorkItem = nil
    pendingModifier = nil
    if resetVisible {
      withAnimation(.easeInOut(duration: 0.14)) {
        isShortcutHintVisible = false
      }
    }
  }

  private func removeHostWindowObservers() {
    if let hostWindowDidBecomeKeyObserver {
      NotificationCenter.default.removeObserver(hostWindowDidBecomeKeyObserver)
      self.hostWindowDidBecomeKeyObserver = nil
    }
    if let hostWindowDidResignKeyObserver {
      NotificationCenter.default.removeObserver(hostWindowDidResignKeyObserver)
      self.hostWindowDidResignKeyObserver = nil
    }
  }
}

/// Drop lifecycle state to prevent dropUpdated from re-setting state after performDrop
enum TabDropLifecycle {
  case idle
  case hovering
}

// MARK: - Tab Drop Delegate

struct TabDropDelegate: DropDelegate {
  let targetIndex: Int
  let pane: PaneState
  let bonsplitController: BonsplitController
  let controller: SplitViewController
  @Binding var dropTargetIndex: Int?
  @Binding var dropLifecycle: TabDropLifecycle

  func performDrop(info: DropInfo) -> Bool {
    #if DEBUG
      NSLog("[Bonsplit Drag] performDrop called, targetIndex: \(targetIndex)")
    #endif
    #if DEBUG
      dlog("tab.drop pane=\(pane.id.id.uuidString.prefix(5)) targetIndex=\(targetIndex)")
    #endif

    // Ensure all drag/drop side-effects run on the main actor. SwiftUI can call these
    // callbacks off-main, and SplitViewController is @MainActor.
    if !Thread.isMainThread {
      return DispatchQueue.main.sync {
        performDrop(info: info)
      }
    }

    // Read from non-observable drag state — @Observable writes from createItemProvider
    // may not have propagated yet when performDrop runs.
    guard let draggedTab = controller.activeDragTab ?? controller.draggingTab,
      let sourcePaneId = controller.activeDragSourcePaneId ?? controller.dragSourcePaneId
    else {
      guard let transfer = decodeTransfer(from: info),
        transfer.isFromCurrentProcess
      else {
        return false
      }
      return performExternalDrop(transfer: transfer)
    }

    return performLocalDrop(draggedTab: draggedTab, sourcePaneId: sourcePaneId)
  }

  func performLocalDrop(draggedTab: TabItem, sourcePaneId: PaneID) -> Bool {
    guard controller.isInteractive else {
      return rejectInactiveDrop()
    }

    let request = BonsplitController.LocalTabDropRequest(
      tabId: TabID(id: draggedTab.id),
      sourcePaneId: sourcePaneId,
      destination: .insert(targetPane: pane.id, targetIndex: targetIndex)
    )
    if bonsplitController.onLocalTabDrop?(request) == true {
      clearLocalDragState()
      return true
    }

    clearLocalDragState()

    if sourcePaneId == pane.id {
      guard bonsplitController.configuration.allowTabReordering else { return false }
    } else {
      guard bonsplitController.configuration.allowCrossPaneTabMove else { return false }
    }

    // Execute synchronously when possible so the dragged tab disappears immediately.
    let applyMove = {
      // Ensure the move itself doesn't animate.
      withTransaction(Transaction(animation: nil)) {
        if sourcePaneId == pane.id {
          guard bonsplitController.configuration.allowTabReordering else { return }
          guard let sourceIndex = pane.tabs.firstIndex(where: { $0.id == draggedTab.id }) else {
            return
          }
          // Same-pane no-op: don't mutate the model (and don't show an indicator).
          if targetIndex == sourceIndex || targetIndex == sourceIndex + 1 {
            return
          }
          pane.moveTab(from: sourceIndex, to: targetIndex)
        } else {
          guard bonsplitController.configuration.allowCrossPaneTabMove else { return }
          _ = bonsplitController.moveTab(
            TabID(id: draggedTab.id),
            toPane: pane.id,
            atIndex: targetIndex
          )
        }
      }
    }

    applyMove()

    // Clear visual state immediately to prevent lingering indicators.
    // Must happen synchronously before returning, not in async callback.
    // Setting dropLifecycle to idle prevents dropUpdated from re-setting dropTargetIndex.
    dropLifecycle = .idle
    dropTargetIndex = nil
    controller.draggingTab = nil
    controller.dragSourcePaneId = nil
    controller.activeDragTab = nil
    controller.activeDragSourcePaneId = nil

    return true
  }

  func performExternalDrop(transfer: TabTransferData) -> Bool {
    guard controller.isInteractive else {
      return rejectInactiveDrop()
    }

    let request = BonsplitController.ExternalTabDropRequest(
      tabId: TabID(id: transfer.tab.id),
      sourcePaneId: PaneID(id: transfer.sourcePaneId),
      destination: .insert(targetPane: pane.id, targetIndex: targetIndex)
    )
    let handled = bonsplitController.onExternalTabDrop?(request) ?? false
    dropLifecycle = .idle
    dropTargetIndex = nil
    return handled
  }

  private func clearLocalDragState() {
    dropLifecycle = .idle
    dropTargetIndex = nil
    controller.draggingTab = nil
    controller.dragSourcePaneId = nil
    controller.activeDragTab = nil
    controller.activeDragSourcePaneId = nil
  }

  func rejectInactiveDrop() -> Bool {
    clearLocalDragState()
    return false
  }

  func dropEntered(info: DropInfo) {
    #if DEBUG
      NSLog("[Bonsplit Drag] dropEntered at index: \(targetIndex)")
      dlog(
        "tab.dropEntered pane=\(pane.id.id.uuidString.prefix(5)) targetIndex=\(targetIndex) "
          + "hasDrag=\(controller.draggingTab != nil ? 1 : 0) "
          + "hasActive=\(controller.activeDragTab != nil ? 1 : 0)"
      )
    #endif
    dropLifecycle = .hovering
    if shouldSuppressIndicatorForNoopSamePaneDrop() {
      dropTargetIndex = nil
    } else {
      dropTargetIndex = targetIndex
    }
  }

  func dropExited(info: DropInfo) {
    #if DEBUG
      NSLog("[Bonsplit Drag] dropExited from index: \(targetIndex)")
      dlog("tab.dropExited pane=\(pane.id.id.uuidString.prefix(5)) targetIndex=\(targetIndex)")
    #endif
    dropLifecycle = .idle
    if dropTargetIndex == targetIndex {
      dropTargetIndex = nil
    }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    // Guard against dropUpdated firing after performDrop/dropExited
    // This is the key fix for the lingering indicator bug
    guard dropLifecycle == .hovering else {
      #if DEBUG
        dlog(
          "tab.dropUpdated.skip pane=\(pane.id.id.uuidString.prefix(5)) targetIndex=\(targetIndex) reason=lifecycle_idle"
        )
      #endif
      return DropProposal(operation: .move)
    }
    // Only update if this is the active target, and suppress same-pane no-op indicators.
    if shouldSuppressIndicatorForNoopSamePaneDrop() {
      if dropTargetIndex == targetIndex {
        dropTargetIndex = nil
      }
    } else if dropTargetIndex != targetIndex {
      dropTargetIndex = targetIndex
    }
    #if DEBUG
      dlog(
        "tab.dropUpdated pane=\(pane.id.id.uuidString.prefix(5)) targetIndex=\(targetIndex) "
          + "dropTarget=\(dropTargetIndex.map(String.init) ?? "nil")"
      )
    #endif
    return DropProposal(operation: .move)
  }

  func validateDrop(info: DropInfo) -> Bool {
    // Reject drops on inactive workspaces whose views are kept alive in a ZStack.
    guard controller.isInteractive else {
      #if DEBUG
        dlog("tab.validateDrop pane=\(pane.id.id.uuidString.prefix(5)) allowed=0 reason=inactive")
      #endif
      return rejectInactiveDrop()
    }
    // The custom UTType alone is sufficient — only Bonsplit tab drags produce it.
    // Do NOT gate on draggingTab != nil: @Observable changes from createItemProvider
    // may not have propagated to the drop delegate yet, causing false rejections.
    let hasType = info.hasItemsConforming(to: [.tabTransfer])
    guard hasType else { return false }

    // Local drags use in-memory state and are always same-process.
    if controller.activeDragTab != nil || controller.draggingTab != nil {
      return true
    }

    // External drags (another Bonsplit controller) must include a payload from this process.
    guard let transfer = decodeTransfer(from: info),
      transfer.isFromCurrentProcess
    else {
      return false
    }
    #if DEBUG
      let hasDrag = controller.draggingTab != nil
      let hasActive = controller.activeDragTab != nil
      dlog(
        "tab.validateDrop pane=\(pane.id.id.uuidString.prefix(5)) "
          + "allowed=\(hasType ? 1 : 0) hasDrag=\(hasDrag ? 1 : 0) hasActive=\(hasActive ? 1 : 0)"
      )
    #endif
    return true
  }

  private func shouldSuppressIndicatorForNoopSamePaneDrop() -> Bool {
    guard let draggedTab = controller.draggingTab,
      controller.dragSourcePaneId == pane.id,
      let sourceIndex = pane.tabs.firstIndex(where: { $0.id == draggedTab.id })
    else {
      return false
    }
    // Insertion indices are expressed in "original array" coordinates; after removal,
    // inserting at `sourceIndex` or `sourceIndex + 1` results in no change.
    return targetIndex == sourceIndex || targetIndex == sourceIndex + 1
  }

  private func decodeTransfer(from string: String) -> TabTransferData? {
    guard let data = string.data(using: .utf8),
      let transfer = try? JSONDecoder().decode(TabTransferData.self, from: data)
    else {
      return nil
    }
    return transfer
  }

  private func decodeTransfer(from info: DropInfo) -> TabTransferData? {
    let pasteboard = NSPasteboard(name: .drag)
    let type = NSPasteboard.PasteboardType(UTType.tabTransfer.identifier)
    if let data = pasteboard.data(forType: type),
      let transfer = try? JSONDecoder().decode(TabTransferData.self, from: data)
    {
      return transfer
    }
    if let raw = pasteboard.string(forType: type) {
      return decodeTransfer(from: raw)
    }
    return nil
  }
}
