import AppKit
import SwiftUI

private enum TabControlShortcutHintDebugSettings {
  static let xKey = "shortcutHintPaneTabXOffset"
  static let yKey = "shortcutHintPaneTabYOffset"
  static let alwaysShowKey = "shortcutHintAlwaysShow"
  static let defaultX = 0.0
  static let defaultY = 0.0
  static let defaultAlwaysShow = false
  static let range: ClosedRange<Double> = -20...20

  static func clamped(_ value: Double) -> Double {
    min(max(value, range.lowerBound), range.upperBound)
  }
}

enum TabItemStyling {
  static func iconSaturation(hasRasterIcon: Bool, tabSaturation: Double) -> Double {
    hasRasterIcon ? 1.0 : tabSaturation
  }

  static func shouldShowHoverBackground(isHovered: Bool, isSelected: Bool) -> Bool {
    isHovered && !isSelected
  }

  static func resolvedFaviconImage(existing: NSImage?, incomingData: Data?) -> NSImage? {
    guard let incomingData else { return nil }
    if let decoded = NSImage(data: incomingData) {
      // Favicon bitmaps must never be treated as template/tintable symbols.
      decoded.isTemplate = false
      return decoded
    }
    return existing
  }
}

/// Individual tab view with icon, title, close button, and dirty indicator
struct TabItemView: View {
  let tab: TabItem
  let isSelected: Bool
  let showsZoomIndicator: Bool
  let appearance: BonsplitConfiguration.Appearance
  let saturation: Double
  let controlShortcutDigit: Int?
  let showsControlShortcutHint: Bool
  let shortcutModifierSymbol: String
  /// Built when the menu opens, not on every render.
  let contextMenuState: () -> TabContextMenuState
  let onSelect: () -> Void
  let onClose: () -> Void
  let onZoomToggle: () -> Void
  let onContextAction: (TabContextAction) -> Void
  let dragTransfer: TabTransferData
  let onDragBegan: () -> Void
  let onDragEnded: () -> Void
  var badgePopover: () -> AnyView? = { nil }
  /// The grouped style's equal share of the row; nil sizes the tab to its title.
  var width: CGFloat? = nil
  var isPaneFocused = true
  /// Set for the grouped bar's only tab, which has no pill and sizes to its title up to this width.
  var flushMaxWidth: CGFloat? = nil
  /// Shared by the tabs of one bar so the selection indicator slides between them.
  var selectionNamespace: Namespace.ID? = nil

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isGrouped: Bool { appearance.tabStyle == .grouped }
  private var isFlush: Bool { flushMaxWidth != nil }

  @State private var isBadgePopoverPresented = false
  @State private var badgeHoverExit: Task<Void, Never>?
  @State private var handlePassthrough: [CGRect] = []
  @State private var isHovered = false
  @State private var isPressed = false
  @State private var isCloseHovered = false
  @State private var isZoomHovered = false
  @State private var showGlobeFallback = true
  @State private var globeFallbackWorkItem: DispatchWorkItem?
  @State private var lastIsLoadingObserved = false
  @State private var lastLoadingStoppedAt: Date?
  @State private var renderedFaviconData: Data?
  @State private var renderedFaviconImage: NSImage?
  @AppStorage(TabControlShortcutHintDebugSettings.xKey) private var controlShortcutHintXOffset =
    TabControlShortcutHintDebugSettings.defaultX
  @AppStorage(TabControlShortcutHintDebugSettings.yKey) private var controlShortcutHintYOffset =
    TabControlShortcutHintDebugSettings.defaultY
  @AppStorage(TabControlShortcutHintDebugSettings.alwaysShowKey) private
    var alwaysShowShortcutHints = TabControlShortcutHintDebugSettings.defaultAlwaysShow

  /// The popover stays open while the pointer is on the dot or on the popover itself.
  private func badgeHover(_ inside: Bool) {
    badgeHoverExit?.cancel()
    if inside {
      isBadgePopoverPresented = true
      return
    }
    badgeHoverExit = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(320))
      if !Task.isCancelled { isBadgePopoverPresented = false }
    }
  }

  /// Only the dot opens the details card and lets the pointer past the drag handle, so a click on
  /// the rest of the badge still selects or drags the tab.
  private func statusDot(_ tone: TabStatusTone) -> some View {
    Circle()
      .fill(TabBarColors.statusTone(tone, for: appearance))
      .frame(width: appearance.scaled(6), height: appearance.scaled(6))
      .frame(width: appearance.scaled(8), height: appearance.scaled(12))
      .contentShape(Rectangle())
      .tabDragHandlePassthrough()
      .onHover(perform: badgeHover)
      .popover(isPresented: $isBadgePopoverPresented, arrowEdge: .bottom) {
        badgePopover()?.onHover(perform: badgeHover)
      }
      .onDisappear { isBadgePopoverPresented = false }
  }

  var body: some View {
    HStack(spacing: 0) {
      // Grouped tabs are centred and keep no side slots; the close button takes the icon's place.
      if isGrouped { Spacer(minLength: 0) }
      HStack(spacing: appearance.scaled(TabBarMetrics.contentSpacing)) {
        let iconSlotSize = TabBarMetrics.iconSize * appearance.iconScale
        let iconTint =
          isSelected
          ? TabBarColors.activeText(for: appearance)
          : TabBarColors.inactiveText(for: appearance)
        let faviconImage = renderedFaviconImage ?? tab.iconImageData.flatMap { NSImage(data: $0) }

        Group {
          // A status glyph can carry a percent, so it wins over the plain loading spinner.
          if let glyph = tab.statusGlyph {
            TabStatusGlyphView(glyph: glyph, size: iconSlotSize * 0.86, appearance: appearance)
          } else if tab.isLoading {
            // Slightly smaller than the icon slot so it reads cleaner at tab scale.
            TabLoadingSpinner(size: iconSlotSize * 0.86, color: iconTint)
          } else if let image = faviconImage {
            FaviconIconView(image: image)
              .frame(width: iconSlotSize, height: iconSlotSize, alignment: .center)
              .clipped()
          } else if let iconName = tab.icon {
            if iconName == "globe", !showGlobeFallback {
              // Avoid a distracting "globe -> favicon" flash: show a neutral placeholder
              // briefly while the favicon fetch finishes. If no favicon arrives, we
              // reveal the globe after a short delay.
              RoundedRectangle(cornerRadius: 3)
                .stroke(iconTint.opacity(0.25), lineWidth: 1)
            } else {
              Image(systemName: iconName)
                .font(.system(size: glyphSize(for: iconName) * appearance.iconScale))
                .foregroundStyle(iconTint)
            }
          }
        }
        // Keep downloaded favicon bitmaps in full color even for inactive tab bars.
        .saturation(
          TabItemStyling.iconSaturation(
            hasRasterIcon: faviconImage != nil, tabSaturation: saturation)
        )
        .transaction { tx in
          // Prevent incidental parent animations from briefly fading icon content.
          tx.animation = nil
        }
        .frame(width: iconSlotSize, height: iconSlotSize, alignment: .center)
        .opacity(groupedAccessoryCoversIcon ? 0 : 1)
        .animation(.easeInOut(duration: TabBarMetrics.hoverDuration), value: groupedAccessoryCoversIcon)
        .overlay {
          if isGrouped { trailingAccessory }
        }
        .onAppear {
          updateRenderedFaviconImage()
          updateGlobeFallback()
        }
        .onDisappear {
          globeFallbackWorkItem?.cancel()
          globeFallbackWorkItem = nil
        }
        .onChange(of: tab.isLoading) { _ in updateGlobeFallback() }
        .onChange(of: tab.iconImageData) { _ in
          updateRenderedFaviconImage()
          updateGlobeFallback()
        }
        .onChange(of: tab.icon) { _ in updateGlobeFallback() }

        Text(tab.title)
          .font(appearance.tabFont(size: appearance.tabTitleFontSize))
          .lineLimit(1)
          .foregroundStyle(
            isSelected
              ? TabBarColors.activeText(for: appearance)
              : TabBarColors.inactiveText(for: appearance)
          )
          .saturation(saturation)

        if let badge = tab.leadingBadge {
          HStack(spacing: appearance.scaled(2)) {
            if let tone = tab.leadingBadgeTone {
              statusDot(tone)
            }
            Text(badge)
              .font(
                appearance.tabFont(
                  size: appearance.tabTitleFontSize * TabBarMetrics.badgeFontRatio,
                  weight: .semibold)
              )
              .lineLimit(1)
              .foregroundStyle(TabBarColors.accent(for: appearance))
          }
          .padding(.leading, appearance.scaled(tab.leadingBadgeTone == nil ? 4 : 2))
          .padding(.trailing, appearance.scaled(4))
          .padding(.vertical, appearance.scaled(2))
          .background(
            TabBarColors.activeText(for: appearance).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 4)
          )
          .modifier(TabBadgeFrame(appearance: appearance))
          .safeHelp(tab.tooltip == nil ? badge : nil)
        }

        if showsZoomIndicator {
          Button {
            onZoomToggle()
          } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
              .font(.system(size: accessoryFontSize, weight: .semibold))
              .foregroundStyle(
                isZoomHovered
                  ? TabBarColors.activeText(for: appearance)
                  : TabBarColors.inactiveText(for: appearance)
              )
              .frame(width: accessorySlotSize, height: accessorySlotSize)
              .background(
                Circle()
                  .fill(
                    isZoomHovered
                      ? TabBarColors.hoveredTabBackground(for: appearance)
                      : .clear
                  )
              )
          }
          .buttonStyle(.plain)
          .tabDragHandlePassthrough()
          .onHover { hovering in
            isZoomHovered = hovering
          }
          .saturation(saturation)
          .accessibilityLabel("Restore pane")
        }
      }

      Spacer(minLength: 0)
      if !isGrouped { trailingAccessory }
    }
    .padding(
      .horizontal,
      appearance.scaled(
        isGrouped
          ? TabBarMetrics.groupedTabHorizontalPadding : TabBarMetrics.tabHorizontalPadding)
    )
    .modifier(
      TabItemFrame(appearance: appearance, width: width, isSelected: isSelected, flushMaxWidth: flushMaxWidth)
    )
    .background(
      tabBackground.saturation(saturation)
        .animation(
          reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: isSelected
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isPaneFocused)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isFlush)
    )
    .animation(.easeInOut(duration: 0.14), value: showsShortcutHint)
    .contentShape(Rectangle())
    // Middle click to close (macOS convention).
    // Uses an AppKit event monitor so it doesn't interfere with left click selection or drag/reorder.
    .background(
      MiddleClickMonitorView(onMiddleClick: {
        guard !tab.isPinned else { return }
        onClose()
      })
    )
    // The AppKit handle owns click-to-select and dragging; see `TabDragHandle`.
    .coordinateSpace(name: TabDragHandleSpace.name)
    .onPreferenceChange(TabDragHandlePassthroughKey.self) { handlePassthrough = $0 }
    .overlay {
      TabDragHandle(
        tab: tab,
        transfer: dragTransfer,
        appearance: appearance,
        passthroughRects: handlePassthrough,
        onSelect: onSelect,
        onDragBegan: onDragBegan,
        onDragEnded: onDragEnded,
        onPressChanged: { pressed in
          guard isGrouped || !pressed else { return }
          withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { isPressed = pressed }
        }
      )
    }
    .onHover { hovering in
      // Keep icon rendering stable while hovering; only accessory/background elements animate.
      isHovered = hovering
    }
    .bonsplitTabContextMenu(isEnabled: appearance.showContextMenus) {
      buildContextMenu()
    }
    .accessibilityElement(children: .combine)
    .safeHelp(tab.tooltip)
    .accessibilityLabel([tab.title, tab.leadingBadge].compactMap { $0 }.joined(separator: ", "))
    .accessibilityValue(accessibilityValue)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default) {
      onSelect()
    }
  }

  private func glyphSize(for iconName: String) -> CGFloat {
    // These read heavier or wider than most symbols at the same point size; at full size
    // `desktopcomputer` spills out of its slot. Hardcode sizes to avoid cross-glyph layout shifts.
    if ["terminal.fill", "terminal", "globe", "desktopcomputer"].contains(iconName) {
      return max(10, TabBarMetrics.iconSize - 2.5)
    }
    return TabBarMetrics.iconSize
  }

  private var shortcutHintLabel: String? {
    guard let controlShortcutDigit else { return nil }
    return "\(shortcutModifierSymbol)\(controlShortcutDigit)"
  }

  /// Mirrors when `trailingAccessory` draws anything: the hint, the close button, the pin or the dirty dot.
  private var groupedAccessoryCoversIcon: Bool {
    guard isGrouped else { return false }
    return showsShortcutHint || isHovered || isCloseHovered || tab.isPinned
      || (tab.isDirty && !isSelected)
  }

  private var showsShortcutHint: Bool {
    (showsControlShortcutHint || alwaysShowShortcutHints) && shortcutHintLabel != nil
  }

  private var shortcutHintSlotWidth: CGFloat {
    guard let label = shortcutHintLabel else {
      return accessorySlotSize
    }
    let positiveDebugInset =
      max(0, CGFloat(TabControlShortcutHintDebugSettings.clamped(controlShortcutHintXOffset))) + 2
    return max(accessorySlotSize, shortcutHintWidth(for: label) + positiveDebugInset)
  }

  private var accessoryFontSize: CGFloat {
    max(8, appearance.tabTitleFontSize - 2)
  }

  private var accessorySlotSize: CGFloat {
    // Keep accessory affordances readable when the tab title font is increased.
    min(
      appearance.scaled(TabBarMetrics.tabHeight),
      max(appearance.scaled(TabBarMetrics.closeButtonSize), ceil(accessoryFontSize + 4)))
  }

  private func shortcutHintWidth(for label: String) -> CGFloat {
    let font = appearance.tabNSFont(size: accessoryFontSize, weight: .semibold)
    let textWidth = (label as NSString).size(withAttributes: [.font: font]).width
    return ceil(textWidth) + 8
  }

  @ViewBuilder
  private var trailingAccessory: some View {
    ZStack(alignment: .center) {
      if let shortcutHintLabel {
        Text(shortcutHintLabel)
          .font(
            appearance.tabFont(
              size: accessoryFontSize, weight: .semibold, fallbackDesign: .rounded)
          )
          .monospacedDigit()
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .foregroundStyle(
            isSelected
              ? TabBarColors.activeText(for: appearance)
              : TabBarColors.inactiveText(for: appearance)
          )
          .padding(.horizontal, 4)
          .padding(.vertical, 1)
          .background(
            Capsule(style: .continuous)
              .fill(.regularMaterial)
              .overlay(
                Capsule(style: .continuous)
                  .stroke(TabBarColors.separator(for: appearance), lineWidth: 0.8)
              )
              .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
          )
          .offset(
            x: TabControlShortcutHintDebugSettings.clamped(controlShortcutHintXOffset),
            y: TabControlShortcutHintDebugSettings.clamped(controlShortcutHintYOffset)
          )
          .opacity(showsShortcutHint ? 1 : 0)
          .allowsHitTesting(false)
      }

      closeOrDirtyIndicator
        .opacity(showsShortcutHint ? 0 : 1)
        .allowsHitTesting(!showsShortcutHint)
    }
    .frame(width: shortcutHintSlotWidth, height: accessorySlotSize, alignment: .center)
    .animation(.easeInOut(duration: 0.14), value: showsShortcutHint)
  }

  private func updateGlobeFallback() {
    // Track load transitions so we can avoid an "empty placeholder -> globe" flash on brand-new tabs.
    if lastIsLoadingObserved && !tab.isLoading {
      lastLoadingStoppedAt = Date()
    }
    lastIsLoadingObserved = tab.isLoading

    globeFallbackWorkItem?.cancel()
    globeFallbackWorkItem = nil

    // Only delay the globe fallback right after a navigation completes, when a favicon is likely to
    // arrive soon. Otherwise (e.g. a brand-new tab), show the globe immediately.
    let recentlyStoppedLoading: Bool = {
      guard let t = lastLoadingStoppedAt else { return false }
      return Date().timeIntervalSince(t) < 1.5
    }()
    let shouldDelayGlobe =
      (tab.icon == "globe") && (tab.iconImageData == nil) && !tab.isLoading
      && recentlyStoppedLoading
    if !shouldDelayGlobe {
      showGlobeFallback = true
      return
    }

    showGlobeFallback = false
    let work = DispatchWorkItem {
      showGlobeFallback = true
    }
    globeFallbackWorkItem = work
    // Give favicon fetches a little longer before showing the globe fallback to reduce brief flashes.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.90, execute: work)
  }

  private func updateRenderedFaviconImage() {
    guard
      renderedFaviconData != tab.iconImageData
        || (renderedFaviconImage == nil && tab.iconImageData != nil)
    else { return }
    renderedFaviconData = tab.iconImageData
    renderedFaviconImage = TabItemStyling.resolvedFaviconImage(
      existing: renderedFaviconImage,
      incomingData: tab.iconImageData
    )
  }

  private var accessibilityValue: String {
    var parts: [String] = []
    if tab.isLoading { parts.append("Loading") }
    switch tab.statusGlyph {
    case .spinner: parts.append("Working")
    case .ring(let percent, _): parts.append("\(percent) percent")
    case .failed: parts.append("Failed")
    case .done: parts.append("Done")
    case .needsYou: parts.append("Needs you")
    case nil: break
    }
    if tab.isPinned { parts.append("Pinned") }
    if tab.isDirty { parts.append("Modified") }
    if showsZoomIndicator { parts.append("Maximized") }
    return parts.joined(separator: ", ")
  }

  @MainActor
  private func buildContextMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.font = appearance.tabNSFont(size: 13 * appearance.iconScale)
    let contextMenuState = self.contextMenuState()
    let target = BonsplitMenuActionTarget(onAction: onContextAction)
    objc_setAssociatedObject(
      menu, &BonsplitMenuActionTarget.associatedKey, target, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    func addItem(_ title: String, action: TabContextAction, enabled: Bool = true) {
      let item = NSMenuItem(
        title: title, action: #selector(BonsplitMenuActionTarget.invoke(_:)), keyEquivalent: "")
      item.target = target
      item.representedObject = action
      item.isEnabled = enabled
      if let shortcut = contextMenuState.shortcuts[action] {
        item.keyEquivalent = String(shortcut.key.character)
        var mask: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.command) { mask.insert(.command) }
        if shortcut.modifiers.contains(.shift) { mask.insert(.shift) }
        if shortcut.modifiers.contains(.option) { mask.insert(.option) }
        if shortcut.modifiers.contains(.control) { mask.insert(.control) }
        item.keyEquivalentModifierMask = mask
      }
      menu.addItem(item)
    }

    // Ibudo shows only the items its pane actions back.
    addItem("Copy Pane ID", action: .copyID)
    menu.addItem(.separator())
    addItem("Rename Pane…", action: .rename)
    if contextMenuState.hasCustomTitle {
      addItem("Remove Custom Pane Name", action: .clearName)
    }
    menu.addItem(.separator())
    addItem(
      Bundle.module.localizedString(
        forKey: "command.moveTabToLeftPane.title", value: "Move Pane to Slot on the Left", table: nil),
      action: .moveToLeftPane,
      enabled: contextMenuState.canMoveToLeftPane)
    addItem(
      Bundle.module.localizedString(
        forKey: "command.moveTabToRightPane.title", value: "Move Pane to Slot on the Right", table: nil),
      action: .moveToRightPane,
      enabled: contextMenuState.canMoveToRightPane)
    if contextMenuState.hasSplits {
      addItem(contextMenuState.isZoomed ? "Restore Pane" : "Maximize Pane", action: .toggleZoom)
    }
    if contextMenuState.isTerminal {
      addItem("Open in Popup", action: .openInPopup)
    }
    return menu
  }

  // MARK: - Tab Background

  /// A flush tab draws nothing, so its icon and title sit straight on the content's backdrop.
  @ViewBuilder
  private var tabBackground: some View {
    if isFlush {
      Color.clear
    } else if isGrouped {
      groupedBackground
    } else {
      classicBackground
    }
  }

  /// The selected tab is a glass pill in the focused pane; every other tab is a faint pill, so a
  /// tab cut off at a scroll edge still shows its shape under the edge fade. Pressing swells the
  /// pill like interactive glass, which the drag handle's click capture would block. The inset
  /// leaves a gap between neighbouring pills without changing the tabs' widths.
  private var groupedBackground: some View {
    Group {
      if isSelected && isPaneFocused {
        Capsule().fill(Color.white.opacity(isPressed ? 0.1 : 0.04)).modifier(TabPillGlass())
          .matchedSelection("pill", in: selectionNamespace)
      } else {
        Capsule().fill(
          TabBarColors.activeText(for: appearance).opacity(isPressed ? 0.15 : isHovered ? 0.09 : 0.05))
      }
    }
    .padding(.horizontal, appearance.scaled(1.5))
    .scaleEffect(isPressed ? 1.04 : 1)
  }

  private var classicBackground: some View {
    ZStack(alignment: .top) {
      if TabItemStyling.shouldShowHoverBackground(isHovered: isHovered, isSelected: isSelected) {
        Rectangle()
          .fill(TabBarColors.hoveredTabBackground(for: appearance))
      } else {
        Color.clear
      }

      // Top accent indicator for selected tab
      if isSelected {
        Rectangle()
          .fill(TabBarColors.accent(for: appearance))
          .frame(height: TabBarMetrics.activeIndicatorHeight)
          .matchedSelection("accent", in: selectionNamespace)
      }

      // Right border separator
      HStack {
        Spacer()
        Rectangle()
          .fill(TabBarColors.separator(for: appearance))
          .frame(width: 1)
      }
    }
  }

  // MARK: - Close Button / Dirty Indicator

  @ViewBuilder
  private var closeOrDirtyIndicator: some View {
    ZStack {
      if !isSelected && !isHovered && !isCloseHovered && tab.isDirty {
        Circle()
          .fill(TabBarColors.dirtyIndicator(for: appearance))
          .frame(
            width: appearance.scaled(TabBarMetrics.dirtyIndicatorSize),
            height: appearance.scaled(TabBarMetrics.dirtyIndicatorSize)
          )
          .saturation(saturation)
      }

      if tab.isPinned {
        if isSelected || isHovered || isCloseHovered || !tab.isDirty {
          Image(systemName: "pin.fill")
            .font(
              .system(size: TabBarMetrics.closeIconSize * appearance.iconScale, weight: .semibold)
            )
            .foregroundStyle(TabBarColors.inactiveText(for: appearance))
            .frame(width: accessorySlotSize, height: accessorySlotSize)
            .saturation(saturation)
        }
      } else if isHovered || isCloseHovered || (isSelected && !isGrouped) {
        // Close button: on hover, and always on a classic selected tab
        Button {
          onClose()
        } label: {
          Image(systemName: "xmark")
            .font(
              .system(size: TabBarMetrics.closeIconSize * appearance.iconScale, weight: .semibold)
            )
            .foregroundStyle(
              isCloseHovered
                ? TabBarColors.activeText(for: appearance)
                : TabBarColors.inactiveText(for: appearance)
            )
            .frame(width: accessorySlotSize, height: accessorySlotSize)
            .background(
              Circle()
                .fill(
                  isCloseHovered
                    ? TabBarColors.hoveredTabBackground(for: appearance)
                    : .clear
                )
            )
        }
        .buttonStyle(.plain)
        // While the shortcut hint covers the slot the button isn't clickable, so the tab is.
        .tabDragHandlePassthrough(!showsShortcutHint)
        .accessibilityLabel("Close Tab")
        .onHover { hovering in
          isCloseHovered = hovering
        }
        .saturation(saturation)
      }
    }
    .frame(width: accessorySlotSize, height: accessorySlotSize)
    .animation(.easeInOut(duration: TabBarMetrics.hoverDuration), value: isHovered)
    .animation(.easeInOut(duration: TabBarMetrics.hoverDuration), value: isCloseHovered)
  }
}

@MainActor
private final class BonsplitMenuActionTarget: NSObject {
  static var associatedKey: UInt8 = 0
  let onAction: (TabContextAction) -> Void

  init(onAction: @escaping (TabContextAction) -> Void) {
    self.onAction = onAction
  }

  @objc func invoke(_ sender: NSMenuItem) {
    guard let action = sender.representedObject as? TabContextAction else { return }
    onAction(action)
  }
}

extension View {
  fileprivate func bonsplitTabContextMenu(
    isEnabled: Bool,
    makeMenu: @escaping @MainActor () -> NSMenu
  ) -> some View {
    overlay {
      if isEnabled {
        BonsplitContextMenuOverlay(makeMenu: makeMenu)
      }
    }
  }
}

private struct BonsplitContextMenuOverlay: NSViewRepresentable {
  let makeMenu: @MainActor () -> NSMenu

  func makeNSView(context: Context) -> HitView {
    let view = HitView()
    view.makeMenu = makeMenu
    return view
  }

  func updateNSView(_ nsView: HitView, context: Context) {
    nsView.makeMenu = makeMenu
  }

  final class HitView: NSView {
    var makeMenu: (@MainActor () -> NSMenu)?

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard !isHidden, alphaValue > 0 else { return nil }
      let local = convert(point, from: superview)
      guard bounds.contains(local), let event = NSApp.currentEvent else { return nil }
      let isContextClick =
        event.type == .rightMouseDown
        || (event.type == .leftMouseDown
          && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control)
      return isContextClick ? self : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      makeMenu?()
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
  }
}

struct TabLoadingSpinner: View {
  let size: CGFloat
  let color: Color
  var isAnimated = true

  /// Core Animation turns the arc in the window server. A SwiftUI animation redraws the tab bar
  /// every frame, and an agent's spinner can run for hours: that cost about a third of a core.
  var body: some View {
    SpinnerLayerView(
      color: NSColor(color), lineWidth: TabLoadingSpinner.ringWidth(size), isAnimated: isAnimated
    )
    .frame(width: size, height: size)
  }

  static func ringWidth(_ size: CGFloat) -> CGFloat {
    max(1.6, size * 0.14)
  }
}

private struct SpinnerLayerView: NSViewRepresentable {
  let color: NSColor
  let lineWidth: CGFloat
  let isAnimated: Bool

  final class LayerView: NSView {
    let track = CAShapeLayer()
    let arc = CAShapeLayer()

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      for shape in [track, arc] {
        shape.fillColor = nil
        layer?.addSublayer(shape)
      }
      arc.lineCap = .round
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
      super.layout()
      let inset = arc.lineWidth / 2
      let path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
      for shape in [track, arc] {
        shape.frame = bounds
        shape.path = path
      }
    }
  }

  func makeNSView(context: Context) -> LayerView { LayerView(frame: .zero) }

  func updateNSView(_ view: LayerView, context: Context) {
    view.track.strokeColor = color.withAlphaComponent(0.20).cgColor
    view.arc.strokeColor = color.cgColor
    view.track.lineWidth = lineWidth
    view.arc.lineWidth = lineWidth
    view.arc.strokeEnd = 0.28
    view.needsLayout = true
    let key = "spin"
    if isAnimated, view.arc.animation(forKey: key) == nil {
      let spin = CABasicAnimation(keyPath: "transform.rotation.z")
      spin.fromValue = 0
      // Clockwise, one turn per 0.9s, which feels a bit snappier at tab-icon scale.
      spin.toValue = -2 * Double.pi
      spin.duration = 0.9
      spin.repeatCount = .infinity
      spin.isRemovedOnCompletion = false
      view.arc.add(spin, forKey: key)
    } else if !isAnimated {
      view.arc.removeAnimation(forKey: key)
    }
  }
}

private struct FaviconIconView: NSViewRepresentable {
  let image: NSImage

  final class ContainerView: NSView {
    let imageView = NSImageView(frame: .zero)

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.masksToBounds = true
      imageView.imageScaling = .scaleProportionallyDown
      imageView.imageAlignment = .alignCenter
      imageView.animates = false
      imageView.contentTintColor = nil
      imageView.autoresizingMask = [.width, .height]
      addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
      .zero
    }

    override func layout() {
      super.layout()
      imageView.frame = bounds.integral
    }
  }

  func makeNSView(context: Context) -> ContainerView {
    ContainerView(frame: .zero)
  }

  func updateNSView(_ nsView: ContainerView, context: Context) {
    image.isTemplate = false
    if nsView.imageView.image !== image {
      nsView.imageView.image = image
    }
    nsView.imageView.contentTintColor = nil
  }
}

/// One event monitor for every tab's middle click, instead of one monitor per tab.
/// It watches only middle clicks so it doesn't break drag/reorder or normal selection.
@MainActor
private final class MiddleClickRouter {
  static let shared = MiddleClickRouter()

  private let targets = NSHashTable<MiddleClickMonitorView.Coordinator>.weakObjects()
  private var monitor: Any?

  func register(_ target: MiddleClickMonitorView.Coordinator) {
    targets.add(target)
    guard monitor == nil else { return }
    // Local monitors run on the main thread.
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp]) { event in
      nonisolated(unsafe) let unsafeEvent = event
      let handled = MainActor.assumeIsolated { MiddleClickRouter.shared.route(unsafeEvent) }
      return handled ? nil : event
    }
  }

  /// Whether a tab took the click.
  private func route(_ event: NSEvent) -> Bool {
    guard event.buttonNumber == 2 else { return false }
    for target in targets.allObjects {
      guard let view = target.view, let window = view.window, event.window === window else { continue }
      guard view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { continue }
      target.onMiddleClick?()
      return true
    }
    if targets.allObjects.isEmpty, let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    return false
  }
}

private struct MiddleClickMonitorView: NSViewRepresentable {
  let onMiddleClick: () -> Void

  final class Coordinator {
    var onMiddleClick: (() -> Void)?
    weak var view: NSView?
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSView {
    let view = NSView(frame: .zero)
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.clear.cgColor

    context.coordinator.view = view
    context.coordinator.onMiddleClick = onMiddleClick
    MiddleClickRouter.shared.register(context.coordinator)
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    context.coordinator.view = nsView
    context.coordinator.onMiddleClick = onMiddleClick
  }
}

/// Grouped tabs take their share of the row, or their title's width when flush; classic tabs size
/// to their titles and sit the selected one half a point low to meet the bar's hairline gap.
private struct TabItemFrame: ViewModifier {
  let appearance: BonsplitConfiguration.Appearance
  let width: CGFloat?
  let isSelected: Bool
  let flushMaxWidth: CGFloat?

  func body(content: Content) -> some View {
    if let flushMaxWidth {
      // Its centring spacers would otherwise share the row with the drag zones beside it.
      let height = appearance.scaled(TabBarMetrics.groupedTabHeight)
      content
        .frame(
          minWidth: appearance.scaled(TabBarMetrics.tabMinWidth),
          maxWidth: max(appearance.scaled(TabBarMetrics.tabMinWidth), flushMaxWidth),
          minHeight: height,
          maxHeight: height
        )
        .fixedSize(horizontal: true, vertical: false)
    } else if appearance.tabStyle == .grouped {
      content.frame(width: width, height: appearance.scaled(TabBarMetrics.groupedTabHeight))
        .clipped()
    } else {
      content
        .offset(y: isSelected ? 0.5 : 0)
        .frame(
          minWidth: appearance.scaled(TabBarMetrics.tabMinWidth),
          maxWidth: appearance.scaled(TabBarMetrics.tabMaxWidth),
          minHeight: appearance.scaled(TabBarMetrics.tabHeight),
          maxHeight: appearance.scaled(TabBarMetrics.tabHeight)
        )
        .padding(.bottom, isSelected ? 1 : 0)
    }
  }
}

/// A classic tab grows to fit its badge. A grouped tab's width is set by the row, so its badge
/// truncates, keeping its dot and a few characters.
private struct TabBadgeFrame: ViewModifier {
  let appearance: BonsplitConfiguration.Appearance

  func body(content: Content) -> some View {
    if appearance.tabStyle == .grouped {
      WidthCap(maxWidth: appearance.scaled(TabBarMetrics.groupedBadgeMaxWidth)) { content }
        .frame(minWidth: appearance.scaled(TabBarMetrics.groupedBadgeMinWidth), alignment: .leading)
    } else {
      content
        .frame(maxWidth: appearance.scaled(96)).fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }
  }
}

/// Caps the width offered to its view but, unlike `.frame(maxWidth:)`, which takes all it is
/// offered up to the cap, sizes to the view.
private struct WidthCap: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width.map { min($0, maxWidth) } ?? maxWidth
    return subviews[0].sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

private struct TabPillGlass: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      content.glassEffect(.regular, in: Capsule())
    } else {
      content.background(.thickMaterial, in: Capsule())
    }
  }
}

extension View {
  @ViewBuilder
  fileprivate func matchedSelection(_ id: String, in namespace: Namespace.ID?) -> some View {
    if let namespace { matchedGeometryEffect(id: id, in: namespace) } else { self }
  }
}
